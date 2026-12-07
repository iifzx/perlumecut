use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;

use i_slint_core::api::LogicalPosition;
use i_slint_core::input::key_codes::Key;
pub use i_slint_core::input::PointerEventButton;
pub use i_slint_core::input::TouchPhase;
use i_slint_core::platform::WindowEvent;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CoordinateUnit {
    Physical,
    Logical,
}

#[derive(Clone, Copy, Debug)]
pub enum PointerAction {
    Pressed(PointerEventButton),
    Moved,
    Released(PointerEventButton),
    Cancelled,
    Scrolled { delta_x: f32, delta_y: f32 },
    /// A finger went down, moved or lifted, by `id`. Sent as the runtime's
    /// own touch point rather than as a mouse: the runtime turns the first
    /// finger into the pointer a mouse would be and the second into the
    /// start of a pinch, which is how the timeline zooms with two fingers
    /// (docs/80). Sending these as `PointerPressed` instead lost the
    /// second finger altogether.
    Touch { id: i32, phase: TouchPhase },
}

#[derive(Clone, Copy, Debug)]
pub struct InputEvent {
    pub x: f32,
    pub y: f32,
    pub timestamp_ns: i64,
    pub unit: CoordinateUnit,
    pub action: PointerAction,
}

#[derive(Clone, Debug)]
pub struct ImeRequest {
    pub enabled: bool,
    pub text: String,
    pub cursor_position: usize,
    pub anchor_position: Option<usize>,
    pub preedit_text: String,
    pub cursor_left: f32,
    pub cursor_top: f32,
    pub cursor_width: f32,
    pub cursor_height: f32,
    pub input_type: i32,
}

pub type ImeRequestHandler = Arc<Mutex<Option<Box<dyn FnMut(ImeRequest) + Send>>>>;

#[derive(Clone, Debug)]
pub enum ImeAction {
    Commit(String),
    Preedit {
        text: String,
        selection: Option<std::ops::Range<i32>>,
    },
    DeleteLeft(i32),
    DeleteRight(i32),
    MoveCursor(i32),
    Enter,
    Select {
        start: i32,
        end: i32,
    },
}

/// 队列里的输入事件：附带入队时刻，用来把「ArkUI 到回调」与「回调到分发」拆开。
#[derive(Clone, Debug)]
pub(crate) struct QueuedInput {
    pub(crate) event: InputEvent,
    pub(crate) queued_ns: i64,
}

#[derive(Clone, Copy, Debug)]
pub struct KeyInput {
    pub text: char,
    pub pressed: bool,
    pub repeat: bool,
    pub timestamp_ns: i64,
}

#[derive(Clone, Debug)]
pub(crate) struct QueuedKey {
    pub(crate) event: KeyInput,
    pub(crate) synthetic: bool,
}

#[derive(Clone, Debug)]
pub(crate) struct QueuedImeAction {
    pub(crate) action: ImeAction,
    pub(crate) timestamp_ns: i64,
}

static QUEUE: Mutex<VecDeque<QueuedInput>> = Mutex::new(VecDeque::new());
static KEY_QUEUE: Mutex<VecDeque<QueuedKey>> = Mutex::new(VecDeque::new());
static IME_QUEUE: Mutex<VecDeque<QueuedImeAction>> = Mutex::new(VecDeque::new());
static WAKE: Condvar = Condvar::new();
static RECEIVED: AtomicU64 = AtomicU64::new(0);
static DISPATCHED: AtomicU64 = AtomicU64::new(0);
static PRESSED: AtomicU64 = AtomicU64::new(0);
static MOVED: AtomicU64 = AtomicU64::new(0);
static RELEASED: AtomicU64 = AtomicU64::new(0);
static CANCELLED: AtomicU64 = AtomicU64::new(0);
static SCROLLED: AtomicU64 = AtomicU64::new(0);
static KEY_RECEIVED: AtomicU64 = AtomicU64::new(0);
static KEY_DISPATCHED: AtomicU64 = AtomicU64::new(0);
static KEY_PRESSED: AtomicU64 = AtomicU64::new(0);
static KEY_RELEASED: AtomicU64 = AtomicU64::new(0);
static KEY_REPEATED: AtomicU64 = AtomicU64::new(0);
static CAPS_LOCK: AtomicBool = AtomicBool::new(false);
static IME_REQUESTS: AtomicU64 = AtomicU64::new(0);
static IME_ENABLED: AtomicU64 = AtomicU64::new(0);
static IME_DISABLED: AtomicU64 = AtomicU64::new(0);
static IME_RECEIVED: AtomicU64 = AtomicU64::new(0);
static IME_DISPATCHED: AtomicU64 = AtomicU64::new(0);
static IME_COMMITS: AtomicU64 = AtomicU64::new(0);
static IME_COMMITTED_CHARS: AtomicU64 = AtomicU64::new(0);
static IME_PREEDITS: AtomicU64 = AtomicU64::new(0);
static IME_DELETES: AtomicU64 = AtomicU64::new(0);
static IME_KEYS: AtomicU64 = AtomicU64::new(0);
static IME_LAST_LATENCY_US: AtomicU64 = AtomicU64::new(0);
static IME_MAX_LATENCY_US: AtomicU64 = AtomicU64::new(0);
static ERRORS: AtomicU64 = AtomicU64::new(0);
static LAST_LATENCY_US: AtomicU64 = AtomicU64::new(0);
static MAX_LATENCY_US: AtomicU64 = AtomicU64::new(0);
static ACTIVE_TOUCH_ID: AtomicI32 = AtomicI32::new(-1);
static DROPPED_DOWN: AtomicU64 = AtomicU64::new(0);

#[repr(C)]
struct Timespec {
    tv_sec: i64,
    tv_nsec: i64,
}

unsafe extern "C" {
    fn clock_gettime(clock_id: i32, value: *mut Timespec) -> i32;
}

fn monotonic_ns() -> i64 {
    let mut value = Timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    if unsafe { clock_gettime(1, &mut value) } != 0 {
        return 0;
    }
    value.tv_sec * 1_000_000_000 + value.tv_nsec
}

pub fn active_touch_id() -> i32 {
    ACTIVE_TOUCH_ID.load(Ordering::Relaxed)
}

pub fn set_active_touch_id(id: i32) -> bool {
    ACTIVE_TOUCH_ID
        .compare_exchange(-1, id, Ordering::SeqCst, Ordering::SeqCst)
        .is_ok()
}

pub fn clear_active_touch_id(id: i32) -> bool {
    if id < 0 {
        ACTIVE_TOUCH_ID.store(-1, Ordering::SeqCst);
        true
    } else {
        ACTIVE_TOUCH_ID
            .compare_exchange(id, -1, Ordering::SeqCst, Ordering::SeqCst)
            .is_ok()
    }
}

pub fn record_dropped_down() {
    DROPPED_DOWN.fetch_add(1, Ordering::Relaxed);
}

pub fn reset_touch_state() {
    ACTIVE_TOUCH_ID.store(-1, Ordering::SeqCst);
    if let Ok(mut queue) = QUEUE.lock() {
        queue.clear();
    }
}

pub fn enqueue(event: InputEvent) {
    RECEIVED.fetch_add(1, Ordering::Relaxed);
    match event.action {
        PointerAction::Pressed(_) => {
            PRESSED.fetch_add(1, Ordering::Relaxed);
        }
        PointerAction::Moved => {
            MOVED.fetch_add(1, Ordering::Relaxed);
        }
        PointerAction::Released(_) => {
            RELEASED.fetch_add(1, Ordering::Relaxed);
        }
        PointerAction::Cancelled => {
            CANCELLED.fetch_add(1, Ordering::Relaxed);
        }
        PointerAction::Scrolled { .. } => {
            SCROLLED.fetch_add(1, Ordering::Relaxed);
        }
        // A finger counts where a mouse's button would: down, move, up.
        PointerAction::Touch { phase, .. } => match phase {
            TouchPhase::Started => {
                PRESSED.fetch_add(1, Ordering::Relaxed);
            }
            TouchPhase::Moved => {
                MOVED.fetch_add(1, Ordering::Relaxed);
            }
            TouchPhase::Ended => {
                RELEASED.fetch_add(1, Ordering::Relaxed);
            }
            TouchPhase::Cancelled => {
                CANCELLED.fetch_add(1, Ordering::Relaxed);
            }
        },
    }
    let queued = QueuedInput {
        event,
        queued_ns: monotonic_ns(),
    };
    if let Ok(mut queue) = QUEUE.lock() {
        queue.push_back(queued);
    }
    WAKE.notify_one();
}

pub fn caps_lock() -> bool {
    CAPS_LOCK.load(Ordering::Relaxed)
}

pub fn set_caps_lock(on: bool) {
    CAPS_LOCK.store(on, Ordering::Relaxed);
}

pub fn key_from_ohos(code: i32, shift: bool, caps_lock: bool) -> Option<char> {
    if shift && (2000..=2009).contains(&code) {
        return Some(match code {
            2000 => ')',
            2001 => '!',
            2002 => '@',
            2003 => '#',
            2004 => '$',
            2005 => '%',
            2006 => '^',
            2007 => '&',
            2008 => '*',
            2009 => '(',
            _ => unreachable!(),
        });
    }
    Some(match code {
        2 => Key::Back.into(),
        2000..=2009 => char::from(b'0' + (code - 2000) as u8),
        2010 => '*',
        2011 => '#',
        2012 => Key::UpArrow.into(),
        2013 => Key::DownArrow.into(),
        2014 => Key::LeftArrow.into(),
        2015 => Key::RightArrow.into(),
        2017..=2042 => {
            let letter = char::from(b'a' + (code - 2017) as u8);
            // Shift 与 Caps Lock 同时生效时互相抵消，与桌面平台一致。
            if shift ^ caps_lock {
                letter.to_ascii_uppercase()
            } else {
                letter
            }
        }
        2043 => {
            if shift {
                '<'
            } else {
                ','
            }
        }
        2044 => {
            if shift {
                '>'
            } else {
                '.'
            }
        }
        2045 | 2046 => Key::Alt.into(),
        2047 => Key::Shift.into(),
        2048 => Key::ShiftR.into(),
        2049 => Key::Tab.into(),
        2050 => Key::Space.into(),
        2054 | 2119 => Key::Return.into(),
        2055 => Key::Backspace.into(),
        2056 => {
            if shift {
                '~'
            } else {
                '`'
            }
        }
        2057 => {
            if shift {
                '_'
            } else {
                '-'
            }
        }
        2058 => {
            if shift {
                '+'
            } else {
                '='
            }
        }
        2059 => {
            if shift {
                '{'
            } else {
                '['
            }
        }
        2060 => {
            if shift {
                '}'
            } else {
                ']'
            }
        }
        2061 => {
            if shift {
                '|'
            } else {
                '\\'
            }
        }
        2062 => {
            if shift {
                ':'
            } else {
                ';'
            }
        }
        2063 => {
            if shift {
                '"'
            } else {
                '\''
            }
        }
        2064 => {
            if shift {
                '?'
            } else {
                '/'
            }
        }
        2066 => '+',
        2068 => Key::PageUp.into(),
        2069 => Key::PageDown.into(),
        2070 => Key::Escape.into(),
        2071 => Key::Delete.into(),
        2072 => Key::Control.into(),
        2073 => Key::ControlR.into(),
        2074 => Key::CapsLock.into(),
        2075 => Key::ScrollLock.into(),
        2076 => Key::Meta.into(),
        2077 => Key::MetaR.into(),
        2081 => Key::Home.into(),
        2082 => Key::End.into(),
        2083 => Key::Insert.into(),
        2090 => Key::F1.into(),
        2091 => Key::F2.into(),
        2092 => Key::F3.into(),
        2093 => Key::F4.into(),
        2094 => Key::F5.into(),
        2095 => Key::F6.into(),
        2096 => Key::F7.into(),
        2097 => Key::F8.into(),
        2098 => Key::F9.into(),
        2099 => Key::F10.into(),
        2100 => Key::F11.into(),
        2101 => Key::F12.into(),
        2103..=2112 => char::from(b'0' + (code - 2103) as u8),
        2113 => '/',
        2114 => '*',
        2115 => '-',
        2116 => '+',
        2117 => '.',
        _ => return None,
    })
}

pub fn key_code_from_arkts(code: i32) -> Option<i32> {
    Some(match code {
        1 => 2070,
        2..=11 => code + 1998,
        12 => 2057,
        13 => 2058,
        14 => 2055,
        15 => 2049,
        16 => 2033,
        17 => 2039,
        18 => 2021,
        19 => 2034,
        20 => 2036,
        21 => 2041,
        22 => 2037,
        23 => 2025,
        24 => 2031,
        25 => 2032,
        26 => 2059,
        27 => 2060,
        28 => 2054,
        29 => 2072,
        30 => 2017,
        31 => 2035,
        32 => 2020,
        33 => 2022,
        34 => 2023,
        35 => 2024,
        36 => 2026,
        37 => 2027,
        38 => 2028,
        39 => 2062,
        40 => 2063,
        41 => 2056,
        42 => 2047,
        43 => 2061,
        44 => 2042,
        45 => 2040,
        46 => 2019,
        47 => 2038,
        48 => 2018,
        49 => 2030,
        50 => 2029,
        51 => 2043,
        52 => 2044,
        53 => 2064,
        54 => 2048,
        55 => 2114,
        56 => 2045,
        57 => 2050,
        58 => 2074,
        59..=68 => code + 2031,
        69 => 2102,
        70 => 2075,
        71 => 2110,
        72 => 2111,
        73 => 2112,
        74 => 2115,
        75 => 2107,
        76 => 2108,
        77 => 2109,
        78 => 2116,
        79 => 2104,
        80 => 2105,
        81 => 2106,
        82 => 2103,
        83 => 2117,
        87 => 2100,
        88 => 2101,
        96 => 2119,
        97 => 2073,
        98 => 2113,
        100 => 2046,
        102 => 2081,
        103 => 2012,
        104 => 2068,
        105 => 2014,
        106 => 2015,
        107 => 2082,
        108 => 2013,
        109 => 2069,
        110 => 2083,
        111 => 2071,
        125 => 2076,
        126 => 2077,
        _ => return None,
    })
}

pub fn enqueue_key(event: KeyInput) {
    KEY_RECEIVED.fetch_add(1, Ordering::Relaxed);
    if event.repeat {
        KEY_REPEATED.fetch_add(1, Ordering::Relaxed);
    } else if event.pressed {
        KEY_PRESSED.fetch_add(1, Ordering::Relaxed);
    } else {
        KEY_RELEASED.fetch_add(1, Ordering::Relaxed);
    }
    if let Ok(mut queue) = KEY_QUEUE.lock() {
        queue.push_back(QueuedKey {
            event,
            synthetic: false,
        });
    }
    WAKE.notify_one();
}

pub fn reset_key_state() {
    if let Ok(mut queue) = KEY_QUEUE.lock() {
        queue.clear();
        for text in [
            Key::Control,
            Key::ControlR,
            Key::Shift,
            Key::ShiftR,
            Key::Alt,
            Key::AltGr,
            Key::Meta,
            Key::MetaR,
        ] {
            queue.push_back(QueuedKey {
                event: KeyInput {
                    text: text.into(),
                    pressed: false,
                    repeat: false,
                    timestamp_ns: 0,
                },
                synthetic: true,
            });
        }
    }
    WAKE.notify_one();
}

pub fn ime_request(request: ImeRequest) {
    IME_REQUESTS.fetch_add(1, Ordering::Relaxed);
    if request.enabled {
        IME_ENABLED.fetch_add(1, Ordering::Relaxed);
    } else {
        IME_DISABLED.fetch_add(1, Ordering::Relaxed);
    }
}

pub fn enqueue_ime(action: ImeAction) {
    IME_RECEIVED.fetch_add(1, Ordering::Relaxed);
    match &action {
        ImeAction::Commit(text) => {
            IME_COMMITS.fetch_add(1, Ordering::Relaxed);
            IME_COMMITTED_CHARS.fetch_add(text.chars().count() as u64, Ordering::Relaxed);
        }
        ImeAction::Preedit { .. } => {
            IME_PREEDITS.fetch_add(1, Ordering::Relaxed);
        }
        ImeAction::DeleteLeft(_) | ImeAction::DeleteRight(_) => {
            IME_DELETES.fetch_add(1, Ordering::Relaxed);
        }
        ImeAction::MoveCursor(_) | ImeAction::Enter | ImeAction::Select { .. } => {
            IME_KEYS.fetch_add(1, Ordering::Relaxed);
        }
    }
    if let Ok(mut queue) = IME_QUEUE.lock() {
        queue.push_back(QueuedImeAction {
            action,
            timestamp_ns: monotonic_ns(),
        });
    }
    WAKE.notify_one();
}

pub fn record_error() {
    ERRORS.fetch_add(1, Ordering::Relaxed);
}

pub(crate) fn drain() -> Vec<QueuedInput> {
    QUEUE
        .lock()
        .map(|mut queue| queue.drain(..).collect())
        .unwrap_or_default()
}

pub(crate) fn drain_ime() -> Vec<QueuedImeAction> {
    IME_QUEUE
        .lock()
        .map(|mut queue| queue.drain(..).collect())
        .unwrap_or_default()
}

pub(crate) fn drain_keys() -> Vec<QueuedKey> {
    KEY_QUEUE
        .lock()
        .map(|mut queue| queue.drain(..).collect())
        .unwrap_or_default()
}

pub(crate) fn wait_for_work(timeout: Duration) {
    let keys_empty = KEY_QUEUE
        .lock()
        .map(|queue| queue.is_empty())
        .unwrap_or(true);
    let Ok(guard) = QUEUE.lock() else {
        std::thread::sleep(timeout);
        return;
    };
    if !keys_empty || !guard.is_empty() {
        return;
    }
    let _ = WAKE.wait_timeout(guard, timeout);
}

pub fn wake() {
    WAKE.notify_one();
}

pub fn dispatched(queued: &QueuedInput) {
    DISPATCHED.fetch_add(1, Ordering::Relaxed);
    let now = monotonic_ns();
    if now == 0 {
        return;
    }
    // 回调到分发：我们自己的队列与事件循环开销。
    if queued.queued_ns > 0 && now >= queued.queued_ns {
        crate::metrics::INPUT_QUEUE.record((now - queued.queued_ns) as u64 / 1000);
    }
    // 系统事件到分发：ArkUI 投递 + 我们的开销。
    if queued.event.timestamp_ns > 0 && now >= queued.event.timestamp_ns {
        let latency = (now - queued.event.timestamp_ns) as u64 / 1000;
        LAST_LATENCY_US.store(latency, Ordering::Relaxed);
        MAX_LATENCY_US.fetch_max(latency, Ordering::Relaxed);
        crate::metrics::INPUT_LATENCY.record(latency);
    }
}

pub(crate) fn key_dispatched(event: &QueuedKey) {
    if !event.synthetic {
        KEY_DISPATCHED.fetch_add(1, Ordering::Relaxed);
    }
}

pub(crate) fn ime_dispatched(event: &QueuedImeAction) {
    IME_DISPATCHED.fetch_add(1, Ordering::Relaxed);
    let now = monotonic_ns();
    if now != 0 && event.timestamp_ns > 0 {
        let latency = now.saturating_sub(event.timestamp_ns).max(0) as u64 / 1000;
        IME_LAST_LATENCY_US.store(latency, Ordering::Relaxed);
        IME_MAX_LATENCY_US.fetch_max(latency, Ordering::Relaxed);
        crate::metrics::IME_LATENCY.record(latency);
    }
}

pub fn utf16_index(text: &str, byte_offset: usize) -> Option<usize> {
    if byte_offset > text.len() || !text.is_char_boundary(byte_offset) {
        return None;
    }
    Some(text[..byte_offset].encode_utf16().count())
}

pub fn byte_offset_from_utf16(text: &str, utf16_offset: usize) -> Option<usize> {
    let mut units = 0usize;
    for (offset, ch) in text.char_indices() {
        if units == utf16_offset {
            return Some(offset);
        }
        units += ch.len_utf16();
        if units > utf16_offset {
            return None;
        }
    }
    (units == utf16_offset).then_some(text.len())
}

pub fn delete_left_byte_offset(text: &str, cursor: usize, utf16_length: i32) -> Option<usize> {
    let prefix = text.get(..cursor)?;
    let mut remaining = utf16_length.max(0) as usize;
    let mut start = cursor;
    for (offset, ch) in prefix.char_indices().rev() {
        if remaining == 0 {
            break;
        }
        start = offset;
        remaining = remaining.saturating_sub(ch.len_utf16());
    }
    Some(start)
}

pub fn delete_right_byte_offset(text: &str, cursor: usize, utf16_length: i32) -> Option<usize> {
    let suffix = text.get(cursor..)?;
    let mut remaining = utf16_length.max(0) as usize;
    let mut end = cursor;
    for (offset, ch) in suffix.char_indices() {
        if remaining == 0 {
            break;
        }
        end = cursor + offset + ch.len_utf8();
        remaining = remaining.saturating_sub(ch.len_utf16());
    }
    Some(end)
}

pub fn ime_delete_backward_range(
    text: &str,
    cursor: usize,
    utf16_length: i32,
) -> Option<std::ops::Range<i32>> {
    if utf16_length <= 0 {
        return None;
    }
    let start = delete_left_byte_offset(text, cursor, utf16_length)?;
    // Slint 的 replacement_range 以「当前光标」为原点，不是绝对字节偏移。
    Some((start as i32 - cursor as i32)..0)
}

pub fn ime_delete_forward_range(
    text: &str,
    cursor: usize,
    utf16_length: i32,
) -> Option<std::ops::Range<i32>> {
    if utf16_length <= 0 {
        return None;
    }
    let end = delete_right_byte_offset(text, cursor, utf16_length)?;
    Some(0..(end as i32 - cursor as i32))
}

pub fn selection_byte_to_utf16(
    text: &str,
    selection: Option<std::ops::Range<i32>>,
) -> Option<std::ops::Range<i32>> {
    let selection = selection?;
    let start = usize::try_from(selection.start).ok()?;
    let end = usize::try_from(selection.end).ok()?;
    Some(utf16_index(text, start)? as i32..utf16_index(text, end)? as i32)
}

pub fn reset_stats() {
    RECEIVED.store(0, Ordering::Relaxed);
    DISPATCHED.store(0, Ordering::Relaxed);
    PRESSED.store(0, Ordering::Relaxed);
    MOVED.store(0, Ordering::Relaxed);
    RELEASED.store(0, Ordering::Relaxed);
    CANCELLED.store(0, Ordering::Relaxed);
    SCROLLED.store(0, Ordering::Relaxed);
    KEY_RECEIVED.store(0, Ordering::Relaxed);
    KEY_DISPATCHED.store(0, Ordering::Relaxed);
    KEY_PRESSED.store(0, Ordering::Relaxed);
    KEY_RELEASED.store(0, Ordering::Relaxed);
    KEY_REPEATED.store(0, Ordering::Relaxed);
    IME_REQUESTS.store(0, Ordering::Relaxed);
    IME_ENABLED.store(0, Ordering::Relaxed);
    IME_DISABLED.store(0, Ordering::Relaxed);
    IME_RECEIVED.store(0, Ordering::Relaxed);
    IME_DISPATCHED.store(0, Ordering::Relaxed);
    IME_COMMITS.store(0, Ordering::Relaxed);
    IME_COMMITTED_CHARS.store(0, Ordering::Relaxed);
    IME_PREEDITS.store(0, Ordering::Relaxed);
    IME_DELETES.store(0, Ordering::Relaxed);
    IME_KEYS.store(0, Ordering::Relaxed);
    IME_LAST_LATENCY_US.store(0, Ordering::Relaxed);
    IME_MAX_LATENCY_US.store(0, Ordering::Relaxed);
    ERRORS.store(0, Ordering::Relaxed);
    DROPPED_DOWN.store(0, Ordering::Relaxed);
    LAST_LATENCY_US.store(0, Ordering::Relaxed);
    MAX_LATENCY_US.store(0, Ordering::Relaxed);
    crate::metrics::INPUT_LATENCY.reset();
    crate::metrics::INPUT_QUEUE.reset();
    crate::metrics::IME_LATENCY.reset();
    ACTIVE_TOUCH_ID.store(-1, Ordering::SeqCst);
    CAPS_LOCK.store(false, Ordering::Relaxed);
    if let Ok(mut queue) = QUEUE.lock() {
        queue.clear();
    }
    if let Ok(mut queue) = IME_QUEUE.lock() {
        queue.clear();
    }
    reset_key_state();
}

pub fn stats() -> String {
    format!(
        "input_received={} input_dispatched={} input_down={} input_move={} input_up={} input_cancel={} input_wheel={} input_dropped_down={} active_touch_id={} input_errors={} input_latency_us={} input_max_latency_us={} key_received={} key_dispatched={} key_down={} key_up={} key_repeat={} key_caps_lock={} ime_requests={} ime_enabled={} ime_disabled={} ime_received={} ime_dispatched={} ime_commits={} ime_chars={} ime_preedits={} ime_deletes={} ime_keys={} ime_errors={} ime_latency_us={} ime_max_latency_us={}",
        RECEIVED.load(Ordering::Relaxed),
        DISPATCHED.load(Ordering::Relaxed),
        PRESSED.load(Ordering::Relaxed),
        MOVED.load(Ordering::Relaxed),
        RELEASED.load(Ordering::Relaxed),
        CANCELLED.load(Ordering::Relaxed),
        SCROLLED.load(Ordering::Relaxed),
        DROPPED_DOWN.load(Ordering::Relaxed),
        ACTIVE_TOUCH_ID.load(Ordering::Relaxed),
        ERRORS.load(Ordering::Relaxed),
        LAST_LATENCY_US.load(Ordering::Relaxed),
        MAX_LATENCY_US.load(Ordering::Relaxed),
        KEY_RECEIVED.load(Ordering::Relaxed),
        KEY_DISPATCHED.load(Ordering::Relaxed),
        KEY_PRESSED.load(Ordering::Relaxed),
        KEY_RELEASED.load(Ordering::Relaxed),
        KEY_REPEATED.load(Ordering::Relaxed),
        CAPS_LOCK.load(Ordering::Relaxed),
        IME_REQUESTS.load(Ordering::Relaxed),
        IME_ENABLED.load(Ordering::Relaxed),
        IME_DISABLED.load(Ordering::Relaxed),
        IME_RECEIVED.load(Ordering::Relaxed),
        IME_DISPATCHED.load(Ordering::Relaxed),
        IME_COMMITS.load(Ordering::Relaxed),
        IME_COMMITTED_CHARS.load(Ordering::Relaxed),
        IME_PREEDITS.load(Ordering::Relaxed),
        IME_DELETES.load(Ordering::Relaxed),
        IME_KEYS.load(Ordering::Relaxed),
        ERRORS.load(Ordering::Relaxed),
        IME_LAST_LATENCY_US.load(Ordering::Relaxed),
        IME_MAX_LATENCY_US.load(Ordering::Relaxed),
    )
}

impl InputEvent {
    pub fn to_window_event(self, scale_factor: f32) -> WindowEvent {
        let scale = if self.unit == CoordinateUnit::Physical {
            scale_factor.max(0.001)
        } else {
            1.0
        };
        let position = LogicalPosition::new(self.x / scale, self.y / scale);
        match self.action {
            PointerAction::Pressed(button) => WindowEvent::PointerPressed { position, button },
            PointerAction::Moved => WindowEvent::PointerMoved { position },
            PointerAction::Released(button) => WindowEvent::PointerReleased { position, button },
            PointerAction::Cancelled => WindowEvent::PointerReleased {
                position,
                button: PointerEventButton::Left,
            },
            PointerAction::Scrolled { delta_x, delta_y } => WindowEvent::PointerScrolled {
                position,
                delta_x,
                delta_y,
            },
            // A finger never becomes a mouse event: the runtime is handed
            // the point itself, so it decides what one finger means (the
            // pointer) and what two do (a pinch about their middle).
            PointerAction::Touch { .. } => WindowEvent::PointerMoved { position },
        }
    }

    /// The runtime's own touch point for a finger, or `None` for anything a
    /// mouse did. Dispatched through [`WindowEvent::internal`], which is
    /// where the multi-finger gestures are recognised - a `PointerPressed`
    /// carries no finger id, so a second finger would be a second click.
    pub fn to_internal_event(self, scale_factor: f32) -> Option<WindowEvent> {
        let PointerAction::Touch { id, phase } = self.action else {
            return None;
        };
        let scale = if self.unit == CoordinateUnit::Physical {
            scale_factor.max(0.001)
        } else {
            1.0
        };
        let position = LogicalPosition::new(self.x / scale, self.y / scale);
        Some(WindowEvent::internal(
            i_slint_core::platform::InternalEvent::Touch {
                id,
                position: i_slint_core::lengths::logical_point_from_api(position),
                phase,
            },
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lifecycle_reset_releases_stale_touch_and_queue() {
        reset_touch_state();
        reset_key_state();
        assert!(set_active_touch_id(7));
        assert!(!set_active_touch_id(9));
        assert_eq!(active_touch_id(), 7);
        assert!(clear_active_touch_id(-1));
        assert!(set_active_touch_id(9));
        clear_active_touch_id(9);
        assert!(set_active_touch_id(7));
        enqueue(InputEvent {
            x: 0.0,
            y: 0.0,
            timestamp_ns: 0,
            unit: CoordinateUnit::Physical,
            action: PointerAction::Moved,
        });
        reset_touch_state();
        assert_eq!(active_touch_id(), -1);
        assert!(set_active_touch_id(8));
        assert!(QUEUE.lock().unwrap().is_empty());
        clear_active_touch_id(8);
        enqueue_key(KeyInput {
            text: Key::Control.into(),
            pressed: true,
            repeat: false,
            timestamp_ns: 0,
        });
        reset_key_state();
        let releases = drain_keys();
        assert_eq!(releases.len(), 8);
        assert!(releases
            .iter()
            .all(|key| key.synthetic && !key.event.pressed));
    }

    #[test]
    fn ohos_keycodes_map_to_slint_keys() {
        assert_eq!(key_from_ohos(2017, false, false), Some('a'));
        assert_eq!(key_from_ohos(2042, false, false), Some('z'));
        assert_eq!(key_from_ohos(2000, false, false), Some('0'));
        assert_eq!(key_from_ohos(2001, true, false), Some('!'));
        assert_eq!(key_from_ohos(2058, true, false), Some('+'));
        assert_eq!(key_from_ohos(2072, false, false), Some(Key::Control.into()));
        assert_eq!(
            key_from_ohos(2073, false, false),
            Some(Key::ControlR.into())
        );
        assert_eq!(key_from_ohos(2047, false, false), Some(Key::Shift.into()));
        assert_eq!(key_from_ohos(2050, false, false), Some(Key::Space.into()));
        assert_eq!(key_from_ohos(2054, false, false), Some(Key::Return.into()));
        assert_eq!(key_from_ohos(2071, false, false), Some(Key::Delete.into()));
        assert_eq!(key_from_ohos(2012, false, false), Some(Key::UpArrow.into()));
        assert_eq!(key_from_ohos(2090, false, false), Some(Key::F1.into()));
        assert_eq!(key_from_ohos(-1, false, false), None);
        assert_eq!(key_code_from_arkts(29), Some(2072));
        assert_eq!(key_code_from_arkts(31), Some(2035));
        assert_eq!(key_code_from_arkts(42), Some(2047));
        assert_eq!(key_code_from_arkts(57), Some(2050));
        assert_eq!(key_code_from_arkts(103), Some(2012));
        assert_eq!(key_code_from_arkts(-1), None);
    }

    #[test]
    fn shift_and_caps_lock_produce_the_same_letter_case() {
        assert_eq!(key_from_ohos(2017, true, false), Some('A'));
        assert_eq!(key_from_ohos(2017, false, true), Some('A'));
        assert_eq!(key_from_ohos(2017, true, true), Some('a'));
        assert_eq!(key_from_ohos(2035, false, true), Some('S'));
        // Caps Lock 不影响数字与符号的 Shift 结果。
        assert_eq!(key_from_ohos(2001, true, true), Some('!'));
        assert_eq!(key_from_ohos(2001, false, true), Some('1'));
    }

    #[test]
    fn physical_coordinates_use_scale_factor() {
        let event = InputEvent {
            x: 363.2,
            y: 181.6,
            timestamp_ns: 0,
            unit: CoordinateUnit::Physical,
            action: PointerAction::Pressed(PointerEventButton::Left),
        };
        let WindowEvent::PointerPressed { position, button } = event.to_window_event(1.816) else {
            panic!("wrong event");
        };
        assert!((position.x - 200.0).abs() < 0.01);
        assert!((position.y - 100.0).abs() < 0.01);
        assert_eq!(button, PointerEventButton::Left);
    }

    #[test]
    fn logical_mouse_and_wheel_coordinates_are_not_scaled() {
        let event = InputEvent {
            x: 200.0,
            y: 100.0,
            timestamp_ns: 0,
            unit: CoordinateUnit::Logical,
            action: PointerAction::Scrolled {
                delta_x: 0.0,
                delta_y: 60.0,
            },
        };
        let WindowEvent::PointerScrolled {
            position,
            delta_x,
            delta_y,
        } = event.to_window_event(1.816)
        else {
            panic!("wrong event");
        };
        assert_eq!(position.x, 200.0);
        assert_eq!(position.y, 100.0);
        assert_eq!(delta_x, 0.0);
        assert_eq!(delta_y, 60.0);
    }

    #[test]
    fn utf16_offsets_handle_chinese_and_surrogate_pairs() {
        let text = "a鸿🙂b";
        assert_eq!(utf16_index(text, 0), Some(0));
        assert_eq!(utf16_index(text, 1), Some(1));
        assert_eq!(utf16_index(text, 4), Some(2));
        assert_eq!(utf16_index(text, 8), Some(4));
        assert_eq!(utf16_index(text, 9), Some(5));
        assert_eq!(utf16_index(text, 2), None);
        assert_eq!(byte_offset_from_utf16(text, 4), Some(8));
        assert_eq!(byte_offset_from_utf16(text, 3), None);
        assert_eq!(selection_byte_to_utf16(text, Some(1..8)), Some(1..4));
    }

    #[test]
    fn ime_deletion_never_splits_a_unicode_scalar() {
        let text = "a鸿🙂b";
        assert_eq!(delete_left_byte_offset(text, 9, 1), Some(8));
        assert_eq!(delete_left_byte_offset(text, 9, 2), Some(4));
        assert_eq!(delete_left_byte_offset(text, 9, 3), Some(4));
        assert_eq!(delete_left_byte_offset(text, 9, 4), Some(1));
        assert_eq!(delete_right_byte_offset(text, 1, 1), Some(4));
        assert_eq!(delete_right_byte_offset(text, 1, 2), Some(8));
        assert_eq!(delete_left_byte_offset(text, 2, 1), None);
        assert_eq!(delete_right_byte_offset(text, 7, 1), None);
    }

    #[test]
    fn ime_delete_replacement_range_is_relative_to_the_cursor() {
        let text = "a鸿🙂b";
        assert_eq!(ime_delete_backward_range(text, 9, 1), Some(-1..0));
        assert_eq!(ime_delete_backward_range(text, 9, 2), Some(-5..0));
        assert_eq!(ime_delete_forward_range(text, 1, 1), Some(0..3));
        assert_eq!(ime_delete_forward_range(text, 1, 2), Some(0..7));
        assert_eq!(ime_delete_backward_range(text, 9, 0), None);
        assert_eq!(ime_delete_backward_range(text, 2, 1), None);
    }
}
