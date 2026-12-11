use std::collections::HashSet;
use std::ffi::{CString, c_char, c_int, c_void};
use std::ptr::null_mut;
use std::sync::atomic::{AtomicPtr, Ordering};
use std::sync::{LazyLock, Mutex, OnceLock};

use i_slint_backend_ohos::input::{
    CoordinateUnit, ImeAction, ImeRequest, InputEvent, KeyInput, PointerAction, PointerEventButton,
    TouchPhase, caps_lock, clear_active_touch_id, enqueue, enqueue_ime, enqueue_key,
    key_code_from_arkts, key_from_ohos, record_error, set_active_touch_id, set_caps_lock,
};
use napi_ohos::bindgen_prelude::{FnArgs, Function, JsObjectValue, Object, Unknown};
use napi_ohos::threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode};
use napi_ohos::{Env, JsValue, Result, Status};

const MAX_TOUCH_POINTS: usize = 10;
const TOUCH_DOWN: i32 = 0;
const TOUCH_UP: i32 = 1;
const TOUCH_MOVE: i32 = 2;
const TOUCH_CANCEL: i32 = 3;
const MOUSE_PRESS: i32 = 1;
const MOUSE_RELEASE: i32 = 2;
const MOUSE_MOVE: i32 = 3;
const MOUSE_CANCEL: i32 = 4;
const AXIS_BEGIN: i32 = 1;
const AXIS_UPDATE: i32 = 2;
const AXIS_EVENT_TYPE: i32 = 2;
const TOOL_MOUSE: i32 = 3;
const KEY_DOWN: i32 = 0;
const KEY_UP: i32 = 1;
const KEY_LONG_PRESS: i32 = 2;
const KEY_SHIFT_LEFT: i32 = 2047;
const KEY_SHIFT_RIGHT: i32 = 2048;
const KEY_CAPS_LOCK: i32 = 2074;
const RTLD_NOW: c_int = 2;

#[repr(C)]
struct TouchPoint {
    id: i32,
    screen_x: f32,
    screen_y: f32,
    x: f32,
    y: f32,
    touch_type: i32,
    size: f64,
    force: f32,
    timestamp: i64,
    is_pressed: bool,
}

#[repr(C)]
struct TouchEvent {
    id: i32,
    screen_x: f32,
    screen_y: f32,
    x: f32,
    y: f32,
    touch_type: i32,
    size: f64,
    force: f32,
    device_id: i64,
    timestamp: i64,
    touch_points: [TouchPoint; MAX_TOUCH_POINTS],
    num_points: u32,
}

#[repr(C)]
struct MouseEvent {
    x: f32,
    y: f32,
    screen_x: f32,
    screen_y: f32,
    timestamp: i64,
    action: i32,
    button: i32,
}

type SurfaceCallback = unsafe extern "C" fn(*mut c_void, *mut c_void);
type AxisCallback = unsafe extern "C" fn(*mut c_void, *mut c_void, i32);

#[repr(C)]
struct Callback {
    surface_created: Option<SurfaceCallback>,
    surface_changed: Option<SurfaceCallback>,
    surface_destroyed: Option<SurfaceCallback>,
    dispatch_touch: Option<SurfaceCallback>,
}

#[repr(C)]
struct MouseCallback {
    dispatch_mouse: Option<SurfaceCallback>,
    dispatch_hover: Option<unsafe extern "C" fn(*mut c_void, *mut c_void, bool)>,
}

type RegisterCallback = unsafe extern "C" fn(*mut c_void, *mut Callback) -> i32;
type RegisterMouseCallback = unsafe extern "C" fn(*mut c_void, *mut MouseCallback) -> i32;
type RegisterAxisCallback = unsafe extern "C" fn(*mut c_void, AxisCallback, i32) -> i32;
type RegisterKeyCallback = unsafe extern "C" fn(*mut c_void, SurfaceCallback) -> i32;
type GetTouchEvent = unsafe extern "C" fn(*mut c_void, *const c_void, *mut TouchEvent) -> i32;
type GetMouseEvent = unsafe extern "C" fn(*mut c_void, *const c_void, *mut MouseEvent) -> i32;
type GetKeyType = unsafe extern "C" fn(*const c_void) -> i32;
type GetKeyCode = unsafe extern "C" fn(*const c_void) -> i32;
type GetFloat = unsafe extern "C" fn(*const c_void) -> f32;
type GetDouble = unsafe extern "C" fn(*const c_void) -> f64;
type GetInt = unsafe extern "C" fn(*const c_void) -> i32;
type GetTime = unsafe extern "C" fn(*const c_void) -> i64;

struct Api {
    register_callback: RegisterCallback,
    register_mouse_callback: RegisterMouseCallback,
    register_axis_callback: RegisterAxisCallback,
    register_key_callback: RegisterKeyCallback,
    get_touch_event: GetTouchEvent,
    get_mouse_event: GetMouseEvent,
    get_key_type: GetKeyType,
    get_key_code: GetKeyCode,
    get_x: GetFloat,
    get_y: GetFloat,
    get_vertical_axis: GetDouble,
    get_horizontal_axis: GetDouble,
    get_axis_action: GetInt,
    get_tool_type: GetInt,
    get_event_time: GetTime,
    _library: *mut c_void,
}

// The library and function pointers are immutable and intentionally live for the process lifetime.
unsafe impl Send for Api {}
unsafe impl Sync for Api {}

static API: OnceLock<std::result::Result<Api, String>> = OnceLock::new();
static COMPONENT: AtomicPtr<c_void> = AtomicPtr::new(null_mut());
static PRESSED_KEYS: LazyLock<Mutex<HashSet<i32>>> = LazyLock::new(|| Mutex::new(HashSet::new()));
static LAST_KEY: LazyLock<Mutex<Option<(i32, i32, i64)>>> = LazyLock::new(|| Mutex::new(None));
static CAPTURE_ERROR: Mutex<Option<String>> = Mutex::new(None);
type ImeJsArgs = FnArgs<(bool, String, i32, i32, String, f32, f32, f32, f32, i32)>;
// Callee-handled mode prepends a null error argument and shifts the ArkTS tuple.
type ImeCallback = ThreadsafeFunction<ImeJsArgs, Unknown<'static>, ImeJsArgs, Status, false>;
static IME_CALLBACK: Mutex<Option<ImeCallback>> = Mutex::new(None);
static CALLBACK: Callback = Callback {
    surface_created: None,
    surface_changed: None,
    surface_destroyed: None,
    dispatch_touch: Some(on_touch),
};
static MOUSE_CALLBACK: MouseCallback = MouseCallback {
    dispatch_mouse: Some(on_mouse),
    dispatch_hover: None,
};

unsafe extern "C" {
    fn dlopen(filename: *const c_char, flag: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
}

fn load_api() -> std::result::Result<Api, String> {
    let mut errors = String::new();
    for name in ["libace_ndk.z.so", "libace_ndk.so"] {
        let Ok(library_name) = CString::new(name) else {
            continue;
        };
        let library = unsafe { dlopen(library_name.as_ptr(), RTLD_NOW) };
        if library.is_null() {
            errors.push_str(&format!("{name}: open failed; "));
            continue;
        }
        macro_rules! symbol {
            ($ty:ty, $name:literal) => {
                'symbol: {
                    let symbol_name = CString::new($name).expect("static symbol");
                    let pointer = unsafe { dlsym(library, symbol_name.as_ptr()) };
                    if pointer.is_null() {
                        errors.push_str(&format!("{name}: missing {}; ", $name));
                        break 'symbol None;
                    }
                    Some(unsafe { std::mem::transmute::<*mut c_void, $ty>(pointer) })
                }
            };
        }
        let Some(register_callback) =
            symbol!(RegisterCallback, "OH_NativeXComponent_RegisterCallback")
        else {
            continue;
        };
        let Some(register_mouse_callback) = symbol!(
            RegisterMouseCallback,
            "OH_NativeXComponent_RegisterMouseEventCallback"
        ) else {
            continue;
        };
        let Some(register_axis_callback) = symbol!(
            RegisterAxisCallback,
            "OH_NativeXComponent_RegisterUIInputEventCallback"
        ) else {
            continue;
        };
        let Some(register_key_callback) = symbol!(
            RegisterKeyCallback,
            "OH_NativeXComponent_RegisterKeyEventCallback"
        ) else {
            continue;
        };
        let Some(get_key_type) = symbol!(GetKeyType, "OH_ArkUI_KeyEvent_GetType") else {
            continue;
        };
        let Some(get_key_code) = symbol!(GetKeyCode, "OH_ArkUI_KeyEvent_GetKeyCode") else {
            continue;
        };
        let Some(get_touch_event) = symbol!(GetTouchEvent, "OH_NativeXComponent_GetTouchEvent")
        else {
            continue;
        };
        let Some(get_mouse_event) = symbol!(GetMouseEvent, "OH_NativeXComponent_GetMouseEvent")
        else {
            continue;
        };
        let Some(get_x) = symbol!(GetFloat, "OH_ArkUI_PointerEvent_GetX") else {
            continue;
        };
        let Some(get_y) = symbol!(GetFloat, "OH_ArkUI_PointerEvent_GetY") else {
            continue;
        };
        let Some(get_vertical_axis) = symbol!(GetDouble, "OH_ArkUI_AxisEvent_GetVerticalAxisValue")
        else {
            continue;
        };
        let Some(get_horizontal_axis) =
            symbol!(GetDouble, "OH_ArkUI_AxisEvent_GetHorizontalAxisValue")
        else {
            continue;
        };
        let Some(get_axis_action) = symbol!(GetInt, "OH_ArkUI_AxisEvent_GetAxisAction") else {
            continue;
        };
        let Some(get_tool_type) = symbol!(GetInt, "OH_ArkUI_UIInputEvent_GetToolType") else {
            continue;
        };
        let Some(get_event_time) = symbol!(GetTime, "OH_ArkUI_UIInputEvent_GetEventTime") else {
            continue;
        };
        return Ok(Api {
            register_callback,
            register_mouse_callback,
            register_axis_callback,
            register_key_callback,
            get_touch_event,
            get_mouse_event,
            get_key_type,
            get_key_code,
            get_x,
            get_y,
            get_vertical_axis,
            get_horizontal_axis,
            get_axis_action,
            get_tool_type,
            get_event_time,
            _library: library,
        });
    }
    Err(format!("ArkUI input library unavailable: {errors}"))
}

fn api() -> Result<&'static Api> {
    match API.get_or_init(load_api) {
        Ok(api) => Ok(api),
        Err(error) => Err(napi_ohos::Error::new(Status::GenericFailure, error.clone())),
    }
}

pub fn attach_ime(callback: Function<'static>) -> Result<String> {
    let callback: ImeCallback = callback
        .build_threadsafe_function::<ImeJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = IME_CALLBACK.lock() {
        *slot = Some(callback);
    }
    log::info!("concat-ohos input: ArkTS IME callback registered");
    Ok("ArkTS IME callback registered".to_string())
}

pub fn detach_ime() {
    if let Ok(mut slot) = IME_CALLBACK.lock() {
        *slot = None;
    }
}

pub fn reset_key_state() {
    i_slint_backend_ohos::input::reset_key_state();
    if let Ok(mut keys) = PRESSED_KEYS.lock() {
        keys.clear();
    }
    if let Ok(mut last) = LAST_KEY.lock() {
        *last = None;
    }
}

pub fn emit_ime(request: ImeRequest) {
    let args = FnArgs::from((
        request.enabled,
        request.text,
        request.cursor_position as i32,
        request
            .anchor_position
            .map_or(-1, |position| position as i32),
        request.preedit_text,
        request.cursor_left,
        request.cursor_top,
        request.cursor_width,
        request.cursor_height,
        request.input_type,
    ));
    let status = IME_CALLBACK.lock().ok().and_then(|callback| {
        callback
            .as_ref()
            .map(|callback| callback.call(args, ThreadsafeFunctionCallMode::NonBlocking))
    });
    if status != Some(Status::Ok) {
        record_error();
    }
}

pub fn ime_event(action: i32, text: String, start: i32, end: i32) -> Result<()> {
    let action = match action {
        0 => ImeAction::Commit(text),
        1 => ImeAction::Preedit {
            text,
            selection: None,
        },
        2 => ImeAction::DeleteLeft(start),
        3 => ImeAction::DeleteRight(start),
        4 => ImeAction::MoveCursor(start),
        5 => ImeAction::Enter,
        6 => ImeAction::Select { start, end },
        _ => {
            return Err(napi_ohos::Error::new(
                Status::InvalidArg,
                format!("unknown IME action: {action}"),
            ));
        }
    };
    enqueue_ime(action);
    Ok(())
}

pub fn capture(env: Env, exports: Object) {
    match unwrap_native_component(env.raw(), &exports, "exports") {
        Ok(component) => COMPONENT.store(component, Ordering::Release),
        Err(error) => {
            if let Ok(mut slot) = CAPTURE_ERROR.lock() {
                *slot = Some(error.to_string());
            }
        }
    }
}

fn unwrap_native_component(
    env: napi_ohos::sys::napi_env,
    module: &Object,
    source: &str,
) -> Result<*mut c_void> {
    let native_value = module
        .get_named_property_unchecked::<napi_ohos::Unknown>("__NATIVE_XCOMPONENT_OBJ__")
        .map_err(|error| napi_ohos::Error::new(Status::InvalidArg, format!("{source}: {error}")))?;
    let mut component: *mut c_void = null_mut();
    let status = unsafe { napi_ohos::sys::napi_unwrap(env, native_value.raw(), &mut component) };
    if status != 0 || component.is_null() {
        return Err(napi_ohos::Error::new(
            Status::InvalidArg,
            format!("{source}: napi_unwrap status {status}"),
        ));
    }
    Ok(component)
}

pub fn attach() -> Result<String> {
    reset_all_touch();
    reset_key_state();
    let component = COMPONENT.load(Ordering::Acquire);
    if component.is_null() {
        let detail = CAPTURE_ERROR
            .lock()
            .ok()
            .and_then(|slot| slot.clone())
            .unwrap_or_else(|| "XComponent native object is unavailable".to_string());
        return Err(napi_ohos::Error::new(Status::InvalidArg, detail));
    }
    let api = api()?;
    let registered =
        unsafe { (api.register_callback)(component, (&CALLBACK as *const Callback).cast_mut()) };
    if registered != 0 {
        record_error();
        return Err(napi_ohos::Error::new(
            Status::GenericFailure,
            format!("RegisterCallback failed: {registered}"),
        ));
    }
    let mouse_registered = unsafe {
        (api.register_mouse_callback)(
            component,
            (&MOUSE_CALLBACK as *const MouseCallback).cast_mut(),
        )
    };
    if mouse_registered != 0 {
        record_error();
        return Err(napi_ohos::Error::new(
            Status::GenericFailure,
            format!("RegisterMouseEventCallback failed: {mouse_registered}"),
        ));
    }
    let axis_registered =
        unsafe { (api.register_axis_callback)(component, on_axis, AXIS_EVENT_TYPE) };
    if axis_registered != 0 {
        record_error();
        return Err(napi_ohos::Error::new(
            Status::GenericFailure,
            format!("RegisterUIInputEventCallback failed: {axis_registered}"),
        ));
    }
    let key_registered = unsafe { (api.register_key_callback)(component, on_key) };
    if key_registered != 0 {
        record_error();
        return Err(napi_ohos::Error::new(
            Status::GenericFailure,
            format!("RegisterKeyEventCallback failed: {key_registered}"),
        ));
    }
    log::info!("concat-ohos input: native XComponent callbacks registered");
    Ok("native input callbacks registered".to_string())
}

/// The fingers on the screen, and the id each is known by to Slint: the
/// lowest free slot, so the first finger is 0 - which the runtime treats as
/// the pointer a mouse would be - and the second is 1, where a pinch begins.
/// Slint asks for ids distinct among the fingers down and lets them be
/// reused once one lifts, which is what the slots do (docs/80).
struct Fingers {
    /// The ArkUI id in each slot, or -1 for a free one.
    platform: [i32; MAX_TOUCH_POINTS],
    /// Where each slot was last reported, in the event's own coordinates,
    /// so a move that reports one changed finger still passes on the other
    /// fingers' travel: a pinch needs both of them to move.
    x: [f32; MAX_TOUCH_POINTS],
    y: [f32; MAX_TOUCH_POINTS],
    /// The slot a long press already turned into a right click: its lift is
    /// not reported, or the runtime would take it for a second click on the
    /// menu it just opened.
    consumed: [bool; MAX_TOUCH_POINTS],
}

static FINGERS: Mutex<Fingers> = Mutex::new(Fingers {
    platform: [-1; MAX_TOUCH_POINTS],
    x: [0.0; MAX_TOUCH_POINTS],
    y: [0.0; MAX_TOUCH_POINTS],
    consumed: [false; MAX_TOUCH_POINTS],
});

/// The finger a long press is being watched on, where it landed, and when:
/// a desk opens a clip's menu with a right click, and a tablet has no right
/// button, so a finger held still for [`HOLD_MS`] is one (docs/81).
struct Hold {
    platform: i32,
    slot: usize,
    x: f32,
    y: f32,
}

static HOLD: Mutex<Option<Hold>> = Mutex::new(None);

/// How long a finger must stay still before it is a right click: long
/// enough not to be a tap, short enough not to feel stuck.
const HOLD_MS: u64 = 480;
/// How far it may wander first, in physical pixels: a finger is never
/// perfectly still, and a wobble is not a drag *or* a hold. Six, the touch
/// slop a drag already uses: at twenty a deliberate 15px volume or fade
/// drag still counted as a hold and opened the clip's menu instead (r95).
const HOLD_SLOP: f32 = 6.0;

impl Fingers {
    /// The slot of `platform`, taking a free one the first time it is seen.
    fn slot(&mut self, platform: i32) -> Option<usize> {
        if let Some(slot) = self.platform.iter().position(|&id| id == platform) {
            return Some(slot);
        }
        let slot = self.platform.iter().position(|&id| id < 0)?;
        self.platform[slot] = platform;
        self.x[slot] = 0.0;
        self.y[slot] = 0.0;
        self.consumed[slot] = false;
        Some(slot)
    }

    /// Frees the slot `platform` held; the next finger takes it.
    fn lift(&mut self, platform: i32) -> Option<usize> {
        let slot = self.platform.iter().position(|&id| id == platform)?;
        self.platform[slot] = -1;
        Some(slot)
    }

    fn down(&self) -> usize {
        self.platform.iter().filter(|&&id| id >= 0).count()
    }
}

fn fingers() -> std::sync::MutexGuard<'static, Fingers> {
    FINGERS.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// The fingers down, as the probes report them.
pub fn fingers_down() -> usize {
    fingers().down()
}

/// Every finger lifted at once, as when the window goes away.
fn reset_fingers() {
    let mut fingers = fingers();
    for slot in 0..MAX_TOUCH_POINTS {
        fingers.platform[slot] = -1;
    }
}

/// The touch state forgotten: the queue the backend holds and the fingers
/// this layer numbers. A surface that went away while a finger was down
/// would otherwise leave its slot taken, and the next finger would start
/// at 1 rather than 0 - the pointer the runtime expects the first to be.
pub fn reset_all_touch() {
    i_slint_backend_ohos::input::reset_touch_state();
    reset_fingers();
}

unsafe extern "C" fn on_touch(component: *mut c_void, window: *mut c_void) {
    let Some(Ok(api)) = API.get() else {
        record_error();
        return;
    };
    let mut event = unsafe { std::mem::zeroed::<TouchEvent>() };
    if unsafe { (api.get_touch_event)(component, window, &mut event) } != 0 {
        record_error();
        return;
    }
    let count = event.num_points.min(MAX_TOUCH_POINTS as u32) as usize;
    if count == 0 {
        return;
    }
    let phase = match event.touch_type {
        TOUCH_DOWN => TouchPhase::Started,
        TOUCH_MOVE => TouchPhase::Moved,
        TOUCH_UP => TouchPhase::Ended,
        TOUCH_CANCEL => TouchPhase::Cancelled,
        _ => return,
    };
    let points = &event.touch_points[..count];
    // A finger was let go of: it keeps the id it was pressed with for this
    // last report, and frees its slot for the next one. A finger a long
    // press already spent says nothing on the way up: the runtime has had
    // its cancel and the right click, and a lift after them is a click on
    // the menu they opened.
    if matches!(phase, TouchPhase::Ended | TouchPhase::Cancelled) {
        if let Some(hold) = HOLD.lock().ok().and_then(|mut hold| hold.take()) {
            if hold.platform == event.id {
                log::info!("concat-ohos input long press: a tap, not a hold (moved or lifted early)");
            }
        }
        let mut fingers = fingers();
        let Some(slot) = fingers.lift(event.id) else {
            return;
        };
        let spent = std::mem::replace(&mut fingers.consumed[slot], false);
        let point = points.iter().find(|point| point.id == event.id);
        let (x, y, timestamp) = match point {
            Some(point) => (point.x, point.y, point.timestamp),
            // A lifted finger is not always among the points reported.
            None => (
                fingers.x[slot],
                fingers.y[slot],
                event.timestamp,
            ),
        };
        drop(fingers);
        if !spent {
            report_touch(slot, x, y, timestamp, phase);
        }
        if fingers_down() == 0 {
            clear_active_touch_id(-1);
        }
        return;
    }
    // Down or moving: the finger this event is about, and - on a move -
    // any other finger that has travelled since it was last reported.
    let mut reports: Vec<(usize, f32, f32, i64)> = Vec::with_capacity(count);
    {
        let mut fingers = fingers();
        for point in points {
            if point.id != event.id {
                continue;
            }
            match fingers.slot(point.id) {
                Some(slot) => {
                    fingers.x[slot] = point.x;
                    fingers.y[slot] = point.y;
                    reports.push((slot, point.x, point.y, point.timestamp));
                }
                None => {
                    log::warn!(
                        "concat-ohos input: a {}th finger has no slot; it is ignored",
                        count
                    );
                }
            }
        }
        if phase == TouchPhase::Moved {
            for slot in 0..MAX_TOUCH_POINTS {
                let platform = fingers.platform[slot];
                if platform < 0 || platform == event.id {
                    continue;
                }
                let Some(point) = points.iter().find(|point| point.id == platform) else {
                    continue;
                };
                if point.x == fingers.x[slot] && point.y == fingers.y[slot] {
                    continue;
                }
                fingers.x[slot] = point.x;
                fingers.y[slot] = point.y;
                reports.push((slot, point.x, point.y, point.timestamp));
            }
        }
        let first = fingers.down() == 1 && phase == TouchPhase::Started;
        if first {
            let _ = set_active_touch_id(event.id);
        }
    }
    // The hold a desk's right click would have been: armed on the first
    // finger, dropped by any travel of it (or by a second finger, which is
    // a pinch, not a hold).
    match phase {
        TouchPhase::Started => {
            let reports_first = reports.first().copied();
            if let Some((slot, x, y, _)) = reports_first {
                if fingers_down() == 1 {
                    arm_hold(event.id, slot, x, y);
                } else {
                    drop_hold();
                }
            }
        }
        TouchPhase::Moved => {
            let moved = HOLD.lock().ok().and_then(|hold| {
                hold.as_ref().and_then(|hold| {
                    let (x, y) = point_position(points, event.id)?;
                    let far = (x - hold.x).abs() > HOLD_SLOP || (y - hold.y).abs() > HOLD_SLOP;
                    far.then_some(())
                })
            });
            if moved.is_some() {
                drop_hold();
            }
        }
        _ => {}
    }
    for (slot, x, y, timestamp) in reports {
        report_touch(slot, x, y, timestamp, phase);
    }
}

/// Where a finger is in this event, if the event names it.
fn point_position(points: &[TouchPoint], platform: i32) -> Option<(f32, f32)> {
    points
        .iter()
        .find(|point| point.id == platform)
        .map(|point| (point.x, point.y))
}

/// Starts watching the one finger down: if it is still there and still
/// still after [`HOLD_MS`], it becomes a right click.
fn arm_hold(platform: i32, slot: usize, x: f32, y: f32) {
    if let Ok(mut hold) = HOLD.lock() {
        *hold = Some(Hold {
            platform,
            slot,
            x,
            y,
        });
    }
    let spawned = std::thread::Builder::new()
        .name("concat hold".to_owned())
        .spawn(move || {
            std::thread::sleep(std::time::Duration::from_millis(HOLD_MS));
            let Some(hold) = HOLD.lock().ok().and_then(|mut hold| hold.take()) else {
                return;
            };
            if hold.platform != platform || hold.slot != slot {
                return;
            }
            // A finger still on the screen, still where it landed: the
            // menu a right click opens, opened as one.
            let mut fingers = fingers();
            if fingers.platform[slot] != platform {
                return;
            }
            fingers.consumed[slot] = true;
            drop(fingers);
            report_touch(slot, hold.x, hold.y, 0, TouchPhase::Cancelled);
            enqueue(InputEvent {
                x: hold.x,
                y: hold.y,
                timestamp_ns: 0,
                unit: CoordinateUnit::Physical,
                action: PointerAction::Pressed(PointerEventButton::Right),
            });
            enqueue(InputEvent {
                x: hold.x,
                y: hold.y,
                timestamp_ns: 0,
                unit: CoordinateUnit::Physical,
                action: PointerAction::Released(PointerEventButton::Right),
            });
            log::info!(
                "concat-ohos input long press: a right click at ({:.0},{:.0}) after {HOLD_MS} ms",
                hold.x,
                hold.y
            );
        });
    if let Err(error) = spawned {
        log::warn!("concat-ohos input: no thread to watch a long press: {error}");
    }
}

fn drop_hold() {
    if let Ok(mut hold) = HOLD.lock() {
        *hold = None;
    }
}

/// Hands one finger's point to the window: the slot is the id Slint knows
/// it by, and the coordinates are physical, as ArkUI reports them.
fn report_touch(slot: usize, x: f32, y: f32, timestamp_ns: i64, phase: TouchPhase) {
    log::info!(
        "concat-ohos input touch: phase={:?} id={} x={x:.2} y={y:.2} fingers={}",
        phase,
        slot,
        fingers_down()
    );
    enqueue(InputEvent {
        x,
        y,
        timestamp_ns,
        unit: CoordinateUnit::Physical,
        action: PointerAction::Touch {
            id: slot as i32,
            phase,
        },
    });
}

/// A two-finger pinch, fed straight into the queue: neither `uitest
/// uiInput` nor `uinput` can inject two points at once, so the one gesture
/// the timeline needs for zoom is checked by putting the fingers in
/// ourselves (docs/80). Coordinates are physical; both fingers spread to
/// twice their distance, which is a 2x zoom in, about their middle.
pub fn test_pinch(x1: f64, y1: f64, x2: f64, y2: f64, steps: u32) -> String {
    let steps = steps.clamp(2, 64);
    let (fx1, fy1, fx2, fy2) = (x1 as f32, y1 as f32, x2 as f32, y2 as f32);
    test_point(0, fx1, fy1, TouchPhase::Started);
    test_point(1, fx2, fy2, TouchPhase::Started);
    for step in 1..=steps {
        let t = step as f32 / steps as f32;
        test_point(0, fx1 + (fx1 - fx2) * t, fy1 + (fy1 - fy2) * t, TouchPhase::Moved);
        test_point(1, fx2 + (fx2 - fx1) * t, fy2 + (fy2 - fy1) * t, TouchPhase::Moved);
        std::thread::sleep(std::time::Duration::from_millis(8));
    }
    test_point(0, fx1 * 2.0 - fx2, fy1 * 2.0 - fy2, TouchPhase::Ended);
    test_point(1, fx2 * 2.0 - fx1, fy2 * 2.0 - fy1, TouchPhase::Ended);
    log::info!(
        "concat-ohos input pinch fixture: ({fx1:.0},{fy1:.0})+({fx2:.0},{fy2:.0}) steps={steps}"
    );
    format!("pinch from ({fx1:.0},{fy1:.0})+({fx2:.0},{fy2:.0}) steps={steps}")
}

fn test_point(id: i32, x: f32, y: f32, phase: TouchPhase) {
    enqueue(InputEvent {
        x,
        y,
        timestamp_ns: 0,
        unit: CoordinateUnit::Physical,
        action: PointerAction::Touch { id, phase },
    });
}

pub fn native_key_event(event_type: i32, code: i32, timestamp_ns: i64) {
    key_event("native", event_type, code, timestamp_ns);
}

pub fn arkts_key_event(event_type: i32, code: i32, timestamp_ns: i64) {
    // ArkUI on API 26 hands the page OHOS key codes (A=2017, Delete=2071,
    // Control=2072). Older callers still pass the logical 1..=100 codes;
    // both are accepted now, otherwise the pre-IME path dropped every
    // physical shortcut as `unmapped` (r160).
    let code = if (2000..=2999).contains(&code) {
        code
    } else {
        let Some(mapped) = key_code_from_arkts(code) else {
            log::info!("concat-ohos input arkts unmapped: code={code}");
            return;
        };
        mapped
    };
    key_event("arkts", event_type, code, timestamp_ns);
}

fn key_event(src: &str, event_type: i32, code: i32, timestamp_ns: i64) {
    log::info!("concat-ohos input raw: src={src} type={event_type} code={code}");
    if let Ok(mut last) = LAST_KEY.lock() {
        let event = (event_type, code, timestamp_ns);
        if *last == Some(event) {
            return;
        }
        *last = Some(event);
    }
    let pressed = match event_type {
        KEY_DOWN | KEY_LONG_PRESS => true,
        KEY_UP => false,
        _ => return,
    };
    let (repeat, shift) = {
        let Ok(mut keys) = PRESSED_KEYS.lock() else {
            record_error();
            return;
        };
        let repeat = if pressed {
            event_type == KEY_LONG_PRESS || !keys.insert(code)
        } else {
            keys.remove(&code);
            false
        };
        let shift = keys.contains(&KEY_SHIFT_LEFT) || keys.contains(&KEY_SHIFT_RIGHT);
        (repeat, shift)
    };
    if pressed && code == KEY_CAPS_LOCK && !repeat {
        set_caps_lock(!caps_lock());
    }
    let Some(text) = key_from_ohos(code, shift, caps_lock()) else {
        log::info!("concat-ohos input unmapped: code={code}");
        return;
    };
    log::info!("concat-ohos input key: type={event_type} code={code} key={text:?} repeat={repeat}");
    enqueue_key(KeyInput {
        text,
        pressed,
        repeat,
        timestamp_ns,
    });
}

unsafe extern "C" fn on_key(_component: *mut c_void, window: *mut c_void) {
    let Some(Ok(api)) = API.get() else {
        record_error();
        return;
    };
    let event_type = unsafe { (api.get_key_type)(window.cast_const()) };
    let code = unsafe { (api.get_key_code)(window.cast_const()) };
    let timestamp_ns = unsafe { (api.get_event_time)(window.cast_const()) };
    native_key_event(event_type, code, timestamp_ns);
}

unsafe extern "C" fn on_mouse(component: *mut c_void, window: *mut c_void) {
    let Some(Ok(api)) = API.get() else {
        record_error();
        return;
    };
    let mut event = unsafe { std::mem::zeroed::<MouseEvent>() };
    if unsafe { (api.get_mouse_event)(component, window, &mut event) } != 0 {
        record_error();
        return;
    }
    let button = match event.button {
        0x02 => PointerEventButton::Right,
        0x04 => PointerEventButton::Middle,
        0x08 => PointerEventButton::Back,
        0x10 => PointerEventButton::Forward,
        _ => PointerEventButton::Left,
    };
    let action = match event.action {
        MOUSE_PRESS => PointerAction::Pressed(button),
        MOUSE_RELEASE => PointerAction::Released(button),
        MOUSE_MOVE => PointerAction::Moved,
        MOUSE_CANCEL => PointerAction::Cancelled,
        _ => return,
    };
    enqueue(InputEvent {
        x: event.x,
        y: event.y,
        timestamp_ns: event.timestamp,
        unit: CoordinateUnit::Logical,
        action,
    });
}

unsafe extern "C" fn on_axis(_component: *mut c_void, event: *mut c_void, _event_type: i32) {
    let Some(Ok(api)) = API.get() else {
        record_error();
        return;
    };
    let action = unsafe { (api.get_axis_action)(event) };
    if action != AXIS_BEGIN && action != AXIS_UPDATE {
        return;
    }
    let mut delta_x = unsafe { (api.get_horizontal_axis)(event) } as f32;
    let mut delta_y = unsafe { (api.get_vertical_axis)(event) } as f32;
    if unsafe { (api.get_tool_type)(event) } == TOOL_MOUSE {
        delta_x /= 2.0;
        delta_y /= 2.0;
    }
    if delta_x == 0.0 && delta_y == 0.0 {
        return;
    }
    log::info!(
        "concat-ohos input wheel: x={:.2} y={:.2} dx={delta_x:.2} dy={delta_y:.2}",
        unsafe { (api.get_x)(event) },
        unsafe { (api.get_y)(event) }
    );
    enqueue(InputEvent {
        x: unsafe { (api.get_x)(event) },
        y: unsafe { (api.get_y)(event) },
        timestamp_ns: unsafe { (api.get_event_time)(event) },
        unit: CoordinateUnit::Logical,
        action: PointerAction::Scrolled { delta_x, delta_y },
    });
}

const _: [(); std::mem::size_of::<TouchPoint>()] = [(); 56];
const _: [(); std::mem::size_of::<TouchEvent>()] = [(); 624];
const _: [(); std::mem::size_of::<MouseEvent>()] = [(); 32];
const _: [(); std::mem::size_of::<Callback>()] = [(); 32];
const _: [(); std::mem::size_of::<MouseCallback>()] = [(); 16];

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_callback_layouts_match_c() {
        assert_eq!(std::mem::size_of::<TouchPoint>(), 56);
        assert_eq!(std::mem::size_of::<TouchEvent>(), 624);
        assert_eq!(std::mem::size_of::<MouseEvent>(), 32);
        assert_eq!(std::mem::size_of::<Callback>(), 32);
        assert_eq!(std::mem::size_of::<MouseCallback>(), 16);
    }
}
