//! Slint 的鸿蒙后端（M0 阶段）。
//!
//! 只做平台腿：一个软件渲染窗口（`MinimalSoftwareWindow`）、尺寸/密度、重绘请求与
//! 事件循环。官方 `concat` 前端在 M1 起原样挂上来，这里不改它一行。
//!
//! 渲染走 Slint 自带 `SoftwareRenderer`（R1 保底路径）：UI 光栅化在 CPU，像素由
//! 呈现层送上屏。Skia / 共享 wgpu 设备是 M2 的 R0 冲刺，本 crate 不涉及。

#![allow(dead_code)]

pub mod input;
pub mod metrics;

#[cfg(all(target_os = "linux", target_env = "ohos"))]
pub mod egl;
#[cfg(all(target_os = "linux", target_env = "ohos"))]
pub mod gl;

use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::rc::{Rc, Weak};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use i_slint_core::InternalToken;
use i_slint_core::api::{PhysicalSize, Window};
use i_slint_core::input::{InternalKeyEvent, KeyEvent, KeyEventType, key_codes::Key};
use i_slint_core::item_tree::ItemRc;
use i_slint_core::items::InputType;
use i_slint_core::lengths::PhysicalEdges;
use i_slint_core::platform::{Platform, PlatformError, WindowEvent};
use i_slint_core::window::{
    InputMethodProperties, InputMethodRequest, WindowAdapter, WindowAdapterInternal, WindowInner,
};
use i_slint_renderer_software::{
    LineBufferProvider, PhysicalRegion, PremultipliedRgbaColor, RepaintBufferType, SoftwareRenderer,
};

#[cfg(all(target_os = "linux", target_env = "ohos"))]
pub mod native_window;

/// 事件循环退出标志（XComponent 销毁或 ArkTS 主动关闭时置位）。
static QUIT: AtomicBool = AtomicBool::new(false);

/// 系统避让区（刘海/挖孔、状态栏）的物理像素内边距，由 ArkTS 在开窗前送入。
/// Slint 会把 `WindowItem.safe_area_insets` 交给根组件，`app.slint` 已经用它给
/// 标题栏和内容让位（`root.safe-area-insets`）。
static SAFE_TOP_PX: AtomicU32 = AtomicU32::new(0);
static SAFE_RIGHT_PX: AtomicU32 = AtomicU32::new(0);
static SAFE_BOTTOM_PX: AtomicU32 = AtomicU32::new(0);
static SAFE_LEFT_PX: AtomicU32 = AtomicU32::new(0);

/// 避让区变过：事件循环下一轮把它写回 Slint 根组件并重绘。
static SAFE_INSETS_DIRTY: AtomicBool = AtomicBool::new(false);

fn px_to_u32(value: f32) -> u32 {
    if value.is_finite() && value > 0.0 {
        value.min(8192.0).round() as u32
    } else {
        0
    }
}

/// 设置窗口避让区，单位是物理像素（ArkTS `window.AvoidArea` 就是 px）。
pub fn set_safe_insets(top: f32, right: f32, bottom: f32, left: f32) {
    SAFE_TOP_PX.store(px_to_u32(top), Ordering::Relaxed);
    SAFE_RIGHT_PX.store(px_to_u32(right), Ordering::Relaxed);
    SAFE_BOTTOM_PX.store(px_to_u32(bottom), Ordering::Relaxed);
    SAFE_LEFT_PX.store(px_to_u32(left), Ordering::Relaxed);
    SAFE_INSETS_DIRTY.store(true, Ordering::Relaxed);
    input::wake();
}

pub(crate) fn safe_area_insets() -> PhysicalEdges {
    PhysicalEdges {
        top: SAFE_TOP_PX.load(Ordering::Relaxed) as i32,
        bottom: SAFE_BOTTOM_PX.load(Ordering::Relaxed) as i32,
        left: SAFE_LEFT_PX.load(Ordering::Relaxed) as i32,
        right: SAFE_RIGHT_PX.load(Ordering::Relaxed) as i32,
    }
}

pub(crate) fn take_safe_area_dirty() -> bool {
    SAFE_INSETS_DIRTY.swap(false, Ordering::Relaxed)
}

/// 把当前避让区写进 Slint 根组件（布局会立刻按新内边距重排）。
pub(crate) fn apply_safe_area_insets(window: &Window) {
    let inset = safe_area_insets().to_logical(window.scale_factor());
    WindowInner::from_pub(window).set_window_item_safe_area(inset);
    window.request_redraw();
}

/// surface 的物理/逻辑比例（触摸坐标换算与 IME 光标矩形）。
/// 内部光栅化降分辨率时它会与 Slint 的 `scale_factor` 不同，必须分开。
static SURFACE_SCALE_BITS: AtomicU32 = AtomicU32::new(0);

/// 设置 surface 比例（ArkTS 侧传入真实 density，例如 1.816）。
pub fn set_surface_scale(scale: f32) {
    if scale > 0.0 {
        SURFACE_SCALE_BITS.store(scale.to_bits(), Ordering::Relaxed);
    }
}

fn surface_scale(fallback: f32) -> f32 {
    let bits = SURFACE_SCALE_BITS.load(Ordering::Relaxed);
    if bits == 0 {
        fallback
    } else {
        f32::from_bits(bits).max(0.001)
    }
}

/// The scale factor the window was created with (`uiScale × renderScale`).
/// `surface_scale` holds the display's own density; a Settings or system
/// interface scale changes the window's factor on top of it, and input must
/// be divided by that product, not by the display's alone (docs/135).
static INITIAL_SCALE_BITS: AtomicU32 = AtomicU32::new(0);

pub(crate) fn note_initial_scale(scale: f32) {
    if scale.is_finite() && scale > 0.0 {
        INITIAL_SCALE_BITS.store(scale.to_bits(), Ordering::Relaxed);
    }
}

/// The physical-per-logical factor touch and IME coordinates must use now:
/// the display's density times however much the window's scale factor has
/// grown since it was created (Slint's own scale events carry that growth).
pub(crate) fn window_input_scale(window_scale: f32) -> f32 {
    let bits = INITIAL_SCALE_BITS.load(Ordering::Relaxed);
    if bits == 0 {
        return surface_scale(window_scale);
    }
    let initial = f32::from_bits(bits);
    if !(initial > 0.0) {
        return surface_scale(window_scale);
    }
    let own = SURFACE_SCALE_BITS.load(Ordering::Relaxed);
    let base = if own == 0 {
        initial
    } else {
        f32::from_bits(own).max(0.001)
    };
    (base * (window_scale / initial)).max(0.001)
}

/// 前后台暂停标志：后台不再渲染/上屏，只维持定时器与唤醒。
static PAUSED: AtomicBool = AtomicBool::new(false);

/// 前后台切换：`true` 进入后台（停止出帧），`false` 回前台。
pub fn set_paused(paused: bool) {
    PAUSED.store(paused, Ordering::Relaxed);
    input::wake();
}

pub fn is_paused() -> bool {
    PAUSED.load(Ordering::Relaxed)
}

/// 主动请求退出事件循环。
pub fn request_quit() {
    QUIT.store(true, Ordering::Relaxed);
}

/// 事件循环是否已经因退出请求而结束；ArkTS 侧轮询到后结束 Ability。
pub fn quit_requested() -> bool {
    QUIT.load(Ordering::Relaxed)
}

/// 一个软件渲染窗口，外加它的逻辑/物理尺寸。
type Presenter = Rc<RefCell<Option<Box<dyn FnMut(&SoftwareRenderer) + 'static>>>>;
type Pending = Arc<Mutex<VecDeque<Box<dyn FnOnce() + Send>>>>;

/// 待应用的窗口尺寸（XComponent surface 尺寸变化时由 ArkTS 侧请求）。
static RESIZE_REQUEST: Mutex<Option<(u32, u32)>> = Mutex::new(None);

/// 请求把 Slint 窗口改成新的物理像素尺寸；下一次事件循环生效。
pub fn request_resize(width: u32, height: u32) {
    if let Ok(mut slot) = RESIZE_REQUEST.lock() {
        *slot = Some((width.max(1), height.max(1)));
    }
    input::wake();
}

/// GL 路径的尺寸请求：只更新 Slint 窗口，EGL surface 跟随 native window。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
pub(crate) fn apply_pending_resize_gl(window: &Rc<gl::GlWindow>) {
    let request = RESIZE_REQUEST.lock().ok().and_then(|mut slot| slot.take());
    let Some((width, height)) = request else {
        return;
    };
    let size = PhysicalSize::new(width, height);
    if window.size.get() == size {
        return;
    }
    window.size.set(size);
    window.window.set_size(size);
    window.window.request_redraw();
}

fn apply_pending_resize(window: &Rc<OhosWindow>) {
    let request = RESIZE_REQUEST.lock().ok().and_then(|mut slot| slot.take());
    let Some((width, height)) = request else {
        return;
    };
    let size = PhysicalSize::new(width, height);
    if window.size.get() == size {
        return;
    }
    window.apply_resize(size);
}

pub struct OhosWindow {
    window: Window,
    renderer: SoftwareRenderer,
    needs_redraw: Cell<bool>,
    size: Cell<PhysicalSize>,
    ime_handler: input::ImeRequestHandler,
    active_ime: RefCell<Option<InputMethodProperties>>,
}

impl OhosWindow {
    fn new(
        repaint_buffer_type: RepaintBufferType,
        ime_handler: input::ImeRequestHandler,
    ) -> Rc<Self> {
        Rc::new_cyclic(|window: &Weak<Self>| Self {
            window: Window::new(window.clone()),
            renderer: SoftwareRenderer::new_with_repaint_buffer_type(repaint_buffer_type),
            needs_redraw: Cell::new(false),
            size: Cell::new(PhysicalSize::default()),
            ime_handler,
            active_ime: RefCell::new(None),
        })
    }

    fn draw_if_needed(&self, render_callback: impl FnOnce(&SoftwareRenderer)) -> bool {
        if self.needs_redraw.replace(false) {
            render_callback(&self.renderer);
            true
        } else {
            false
        }
    }

    fn set_size(&self, size: PhysicalSize) {
        self.size.set(size);
        self.window.set_size(size);
    }

    /// surface 尺寸变化时的窗口调整：同步内部记录，交给 Slint 重新布局并重绘。
    pub fn apply_resize(&self, size: PhysicalSize) {
        self.size.set(size);
        self.window.set_size(size);
        self.window.request_redraw();
    }

    pub fn current_size(&self) -> PhysicalSize {
        self.size.get()
    }

    fn emit_ime_request(&self, enabled: bool, properties: Option<&InputMethodProperties>) {
        emit_ime_request(
            &self.ime_handler,
            window_input_scale(self.window.scale_factor()),
            enabled,
            properties,
        );
    }
}

/// 组装并投递一条 IME 请求（软件路径与 GL 路径共用）。
pub(crate) fn emit_ime_request(
    handler: &input::ImeRequestHandler,
    scale: f32,
    enabled: bool,
    properties: Option<&InputMethodProperties>,
) {
    let request = if let Some(properties) = properties {
        let Some(cursor_position) = input::utf16_index(&properties.text, properties.cursor_position)
        else {
            input::record_error();
            return;
        };
        input::ImeRequest {
            enabled,
            text: properties.text.to_string(),
            cursor_position,
            anchor_position: properties
                .anchor_position
                .and_then(|offset| input::utf16_index(&properties.text, offset)),
            preedit_text: properties.preedit_text.to_string(),
            cursor_left: properties.cursor_rect_origin.x * scale,
            cursor_top: properties.cursor_rect_origin.y * scale,
            cursor_width: properties.cursor_rect_size.width * scale,
            cursor_height: properties.cursor_rect_size.height * scale,
            input_type: match properties.input_type {
                InputType::Number | InputType::Decimal => 2,
                InputType::Password => 8,
                _ => 0,
            },
        }
    } else {
        input::ImeRequest {
            enabled,
            text: String::new(),
            cursor_position: 0,
            anchor_position: None,
            preedit_text: String::new(),
            cursor_left: 0.0,
            cursor_top: 0.0,
            cursor_width: 0.0,
            cursor_height: 0.0,
            input_type: 0,
        }
    };
    if let Ok(mut slot) = handler.lock() {
        if let Some(handler) = slot.as_mut() {
            handler(request.clone());
        }
    }
    input::ime_request(request);
}

/// 处理 Slint 的输入法请求（两条窗口路径共用）。
pub(crate) fn refresh_ime(
    active: &RefCell<Option<InputMethodProperties>>,
    handler: &input::ImeRequestHandler,
    scale: f32,
    request: InputMethodRequest,
) {
    match request {
        InputMethodRequest::Enable(properties) => {
            active.replace(Some(properties.clone()));
            emit_ime_request(handler, scale, true, Some(&properties));
        }
        InputMethodRequest::Update(properties) => {
            active.replace(Some(properties.clone()));
            emit_ime_request(handler, scale, true, Some(&properties));
        }
        InputMethodRequest::Disable => {
            active.take();
            emit_ime_request(handler, scale, false, None);
        }
        _ => {}
    }
}

/// 焦点丢失时收起输入法。
pub(crate) fn clear_ime_on_blur(
    active: &RefCell<Option<InputMethodProperties>>,
    handler: &input::ImeRequestHandler,
    has_new_focus: bool,
) {
    if !has_new_focus && active.borrow().is_some() {
        active.take();
        emit_ime_request(handler, 1.0, false, None);
    }
}

pub struct Backend {
    window: Rc<OhosWindow>,
    physical: PhysicalSize,
    presenter: Presenter,
    ime_handler: input::ImeRequestHandler,
}

impl WindowAdapter for OhosWindow {
    fn window(&self) -> &Window {
        &self.window
    }

    fn renderer(&self) -> &dyn i_slint_core::platform::Renderer {
        &self.renderer
    }

    fn size(&self) -> PhysicalSize {
        self.size.get()
    }

    fn set_size(&self, size: i_slint_core::api::WindowSize) {
        let scale_factor = self.window.scale_factor();
        self.size.set(size.to_physical(scale_factor));
        self.window.dispatch_event(WindowEvent::Resized {
            size: size.to_logical(scale_factor),
        });
    }

    fn request_redraw(&self) {
        self.needs_redraw.set(true);
    }

    fn internal(&self, _: InternalToken) -> Option<&dyn WindowAdapterInternal> {
        Some(self)
    }
}

impl WindowAdapterInternal for OhosWindow {
    fn input_method_request(&self, request: InputMethodRequest) {
        refresh_ime(
            &self.active_ime,
            &self.ime_handler,
            window_input_scale(self.window.scale_factor()),
            request,
        );
    }

    fn handle_focus_change(&self, _old: Option<ItemRc>, new: Option<ItemRc>) {
        clear_ime_on_blur(&self.active_ime, &self.ime_handler, new.is_some());
    }

    fn safe_area_inset(&self) -> PhysicalEdges {
        safe_area_insets()
    }
}

impl Backend {
    /// 取 Slint 窗口（组件 `show()` 前需要它时用）。
    pub fn window(&self) -> &Rc<OhosWindow> {
        &self.window
    }

    pub fn set_ime_handler(&self, handler: impl FnMut(input::ImeRequest) + Send + 'static) {
        if let Ok(mut slot) = self.ime_handler.lock() {
            *slot = Some(Box::new(handler));
        }
    }

    /// 物理尺寸。
    pub fn physical_size(&self) -> PhysicalSize {
        self.physical
    }

    pub fn set_presenter(&self, present: impl FnMut(&SoftwareRenderer) + 'static) {
        *self.presenter.borrow_mut() = Some(Box::new(present));
    }

    /// 全量渲染一帧到 RGBA8（每像素 4 字节，R,G,B,A），用于离屏探针。
    pub fn render_rgba(&self) -> Option<Vec<u8>> {
        let mut out = None;
        self.window.draw_if_needed(|renderer| {
            let width = self.physical.width as usize;
            let height = self.physical.height as usize;
            let mut buffer = vec![PremultipliedRgbaColor::default(); width * height];
            renderer.render(&mut buffer[..], width);
            out = Some(bytemuck::cast_slice(&buffer).to_vec());
        });
        out
    }

    /// 事件循环：按需重绘，把每次重绘交给 `present`。`present` 返回 false 表示上屏失败，
    /// 循环继续（下一帧再试）。
    pub fn run<F>(&self, mut present: F) -> Result<(), PlatformError>
    where
        F: FnMut(&SoftwareRenderer) + 'static,
    {
        QUIT.store(false, Ordering::Relaxed);
        let present = Rc::new(RefCell::new(Some(
            Box::new(move |renderer: &SoftwareRenderer| present(renderer))
                as Box<dyn FnMut(&SoftwareRenderer)>,
        )));
        loop {
            apply_pending_resize(&self.window);
            dispatch_input(&self.window);
            i_slint_core::platform::update_timers_and_animations();
            if QUIT.load(Ordering::Relaxed) {
                break;
            }
            if PAUSED.load(Ordering::Relaxed) {
                input::wait_for_work(Duration::from_millis(50));
                continue;
            }
            {
                let mut slot = present.borrow_mut();
                let callback = slot.as_mut();
                self.window.draw_if_needed(|renderer| {
                    if let Some(callback) = callback {
                        callback(renderer);
                    }
                });
            }
            let timeout = i_slint_core::platform::duration_until_next_timer_update()
                .unwrap_or(Duration::from_millis(16))
                .min(Duration::from_millis(16))
                .max(Duration::from_millis(4));
            input::wait_for_work(timeout);
        }
        Ok(())
    }
}

fn dispatch_input(window: &OhosWindow) {
    dispatch_events(
        &window.window,
        window_input_scale(window.window.scale_factor()),
        &window.active_ime,
    );
}

/// 把输入队列与 IME 队列派发到指定 Slint 窗口（软件路径与 GL 路径共用）。
pub(crate) fn dispatch_events(
    target: &Window,
    input_scale: f32,
    active_ime: &RefCell<Option<InputMethodProperties>>,
) {
    for queued in input::drain() {
        // A finger is the runtime's own touch point; everything else is a
        // window event. See `InputEvent::to_internal_event`.
        match queued.event.to_internal_event(input_scale) {
            Some(event) => target.dispatch_event(event),
            None => target.dispatch_event(queued.event.to_window_event(input_scale)),
        }
        input::dispatched(&queued);
    }
    for queued in input::drain_keys() {
        let mut key_event = KeyEvent::default();
        key_event.text = queued.event.text.into();
        key_event.repeat = queued.event.repeat;
        target.dispatch_event(WindowEvent::internal(InternalKeyEvent {
            event_type: if queued.event.pressed {
                KeyEventType::KeyPressed
            } else {
                KeyEventType::KeyReleased
            },
            key_event,
            ..Default::default()
        }));
        input::key_dispatched(&queued);
    }
    for event in input::drain_ime() {
        if let Some(event) = ime_event(active_ime, event.action.clone()) {
            target.dispatch_event(WindowEvent::internal(event));
        } else {
            input::record_error();
        }
        input::ime_dispatched(&event);
    }
}

fn ime_event(
    active_ime: &RefCell<Option<InputMethodProperties>>,
    action: input::ImeAction,
) -> Option<InternalKeyEvent> {
    match action {
        input::ImeAction::Commit(text) => {
            let mut key_event = KeyEvent::default();
            key_event.text = text.as_str().into();
            Some(InternalKeyEvent {
                event_type: KeyEventType::CommitComposition,
                key_event,
                ..Default::default()
            })
        }
        input::ImeAction::Preedit { text, selection } => Some(InternalKeyEvent {
            event_type: KeyEventType::UpdateComposition,
            preedit_text: text.as_str().into(),
            preedit_selection: input::selection_byte_to_utf16(&text, selection),
            ..Default::default()
        }),
        input::ImeAction::DeleteLeft(length) => {
            if length <= 0 {
                return None;
            }
            let properties = active_ime.borrow().clone()?;
            let range = input::ime_delete_backward_range(
                &properties.text,
                properties.cursor_position,
                length,
            )?;
            Some(InternalKeyEvent {
                event_type: KeyEventType::CommitComposition,
                replacement_range: Some(range),
                ..Default::default()
            })
        }
        input::ImeAction::DeleteRight(length) => {
            if length <= 0 {
                return None;
            }
            let properties = active_ime.borrow().clone()?;
            let range =
                input::ime_delete_forward_range(&properties.text, properties.cursor_position, length)?;
            Some(InternalKeyEvent {
                event_type: KeyEventType::CommitComposition,
                replacement_range: Some(range),
                ..Default::default()
            })
        }
        input::ImeAction::MoveCursor(direction) => {
            let key = match direction {
                1 => Key::UpArrow,
                2 => Key::DownArrow,
                3 => Key::LeftArrow,
                4 => Key::RightArrow,
                _ => return None,
            };
            let mut key_event = KeyEvent::default();
            key_event.text = key.into();
            Some(InternalKeyEvent {
                key_event,
                ..Default::default()
            })
        }
        input::ImeAction::Enter => {
            let mut key_event = KeyEvent::default();
            key_event.text = Key::Return.into();
            Some(InternalKeyEvent {
                key_event,
                ..Default::default()
            })
        }
        input::ImeAction::Select { start, end } => {
            let properties = active_ime.borrow().clone()?;
            let start_utf16 = usize::try_from(start).ok()?;
            let end_utf16 = usize::try_from(end).ok()?;
            let (start_utf16, end_utf16) = if start_utf16 <= end_utf16 {
                (start_utf16, end_utf16)
            } else {
                (end_utf16, start_utf16)
            };
            let start = input::byte_offset_from_utf16(&properties.text, start_utf16)?;
            let end = input::byte_offset_from_utf16(&properties.text, end_utf16)?;
            Some(InternalKeyEvent {
                event_type: KeyEventType::CommitComposition,
                replacement_range: Some(start as i32..start as i32),
                cursor_position: Some(end as i32),
                anchor_position: Some(start as i32),
                ..Default::default()
            })
        }
    }
}

struct OhosPlatform {
    window: Rc<OhosWindow>,
    presenter: Presenter,
    pending: Pending,
}

impl Platform for OhosPlatform {
    fn create_window_adapter(&self) -> Result<Rc<dyn WindowAdapter>, PlatformError> {
        Ok(self.window.clone())
    }

    fn run_event_loop(&self) -> Result<(), PlatformError> {
        QUIT.store(false, Ordering::Relaxed);
        loop {
            apply_pending_resize(&self.window);
            if take_safe_area_dirty() {
                apply_safe_area_insets(&self.window.window);
            }
            dispatch_input(&self.window);
            i_slint_core::platform::update_timers_and_animations();
            let callbacks: Vec<_> = self
                .pending
                .lock()
                .ok()
                .map(|mut queue| queue.drain(..).collect())
                .unwrap_or_default();
            for callback in callbacks {
                callback();
            }
            if QUIT.load(Ordering::Relaxed) {
                break;
            }
            if PAUSED.load(Ordering::Relaxed) {
                input::wait_for_work(Duration::from_millis(50));
                continue;
            }
            let mut presenter = self.presenter.borrow_mut();
            self.window.draw_if_needed(|renderer| {
                if let Some(present) = presenter.as_mut() {
                    present(renderer);
                }
            });
            drop(presenter);
            let timeout = i_slint_core::platform::duration_until_next_timer_update()
                .unwrap_or(Duration::from_millis(16))
                .min(Duration::from_millis(16))
                .max(Duration::from_millis(4));
            input::wait_for_work(timeout);
        }
        Ok(())
    }

    fn new_event_loop_proxy(&self) -> Option<Box<dyn i_slint_core::platform::EventLoopProxy>> {
        Some(Box::new(OhosEventLoopProxy {
            pending: self.pending.clone(),
        }))
    }
}

struct OhosEventLoopProxy {
    pending: Pending,
}

impl i_slint_core::platform::EventLoopProxy for OhosEventLoopProxy {
    fn quit_event_loop(&self) -> Result<(), i_slint_core::api::EventLoopError> {
        QUIT.store(true, Ordering::Relaxed);
        Ok(())
    }

    fn invoke_from_event_loop(
        &self,
        event: Box<dyn FnOnce() + Send>,
    ) -> Result<(), i_slint_core::api::EventLoopError> {
        self.pending
            .lock()
            .map_err(|_| i_slint_core::api::EventLoopError::NoEventLoopProvider)?
            .push_back(event);
        input::wake();
        Ok(())
    }
}

/// 安装 Slint 平台并建一个 `width`×`height` 物理像素、`scale_factor` 密度的窗口。
///
/// 必须在 UI 线程（即将创建组件、跑事件循环的那条线程）调用；Slint 的平台是
/// 线程局部的，`set_platform` 第二次调用会失败。
pub fn init(width: u32, height: u32, scale_factor: f32) -> Result<Backend, String> {
    PAUSED.store(false, Ordering::Relaxed);
    note_initial_scale(scale_factor);
    let ime_handler = Arc::new(Mutex::new(None));
    // 后备缓冲常驻（见 native_window.rs），Slint 只重绘脏矩形。
    let window = OhosWindow::new(RepaintBufferType::ReusedBuffer, ime_handler.clone());
    let presenter = Rc::new(RefCell::new(None));
    let pending = Arc::new(Mutex::new(VecDeque::new()));
    slint::platform::set_platform(Box::new(OhosPlatform {
        window: window.clone(),
        presenter: presenter.clone(),
        pending,
    }))
    .map_err(|e| format!("set_platform: {e}"))?;
    window
        .window()
        .dispatch_event(WindowEvent::ScaleFactorChanged { scale_factor });
    window.set_size(PhysicalSize::new(width, height));
    Ok(Backend {
        window,
        physical: PhysicalSize::new(width, height),
        presenter,
        ime_handler,
    })
}

/// 把一帧 RGBA8 逐行写进一个可能带行距的 CPU 缓冲（原生窗口的 graphic buffer）。
///
/// `base` 是映射首地址，`stride` 是行距（字节），`width`/`height` 是像素尺寸。
pub struct StridedRgba<'a> {
    pub base: &'a mut [u8],
    pub stride: usize,
    pub width: usize,
    pub line: Vec<PremultipliedRgbaColor>,
}

impl LineBufferProvider for StridedRgba<'_> {
    type TargetPixel = PremultipliedRgbaColor;

    fn process_line(
        &mut self,
        line: usize,
        range: core::ops::Range<usize>,
        render_fn: impl FnOnce(&mut [Self::TargetPixel]),
    ) {
        let slice = &mut self.line[..range.len()];
        render_fn(slice);
        let dst_start = line * self.stride + range.start * 4;
        let dst = &mut self.base[dst_start..dst_start + range.len() * 4];
        dst.copy_from_slice(bytemuck::cast_slice(slice));
    }
}

/// 用行渲染器把当前窗口画进原生缓冲（带行距）。
pub fn render_to_strided(
    renderer: &SoftwareRenderer,
    base: &mut [u8],
    stride: usize,
    width: usize,
) -> PhysicalRegion {
    renderer.render_by_line(StridedRgba {
        base,
        stride,
        width,
        line: vec![PremultipliedRgbaColor::default(); width],
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn custom_window_forwards_ime_enable() {
        let received = Arc::new(Mutex::new(Vec::new()));
        let sink = received.clone();
        let handler: input::ImeRequestHandler =
            Arc::new(Mutex::new(Some(Box::new(move |request| {
                sink.lock().unwrap().push(request)
            }))));
        let window = OhosWindow::new(RepaintBufferType::NewBuffer, handler);
        WindowAdapterInternal::input_method_request(
            window.as_ref(),
            InputMethodRequest::Enable(InputMethodProperties::default()),
        );
        let requests = received.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert!(requests[0].enabled);
        assert_eq!(requests[0].cursor_position, 0);
    }

    #[test]
    fn custom_window_honors_redraw_requests() {
        let handler = Arc::new(Mutex::new(None));
        let window = OhosWindow::new(RepaintBufferType::NewBuffer, handler);
        window.set_size(PhysicalSize::new(320, 240));
        window.window().request_redraw();
        let mut rendered = false;
        assert!(window.draw_if_needed(|_| rendered = true));
        assert!(rendered);
        assert!(!window.draw_if_needed(|_| panic!("unexpected redraw")));
    }
}
