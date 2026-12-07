//! 旁白录制的 ArkTS 桥（麦克风）。
//!
//! 官方 `concat-host::record` 把麦克风抽象成 [`SystemMicrophone`]：面板打开
//! 时开设备、按 `begin/pause/resume/end` 写一条 take。鸿蒙的录音只能在
//! ArkTS 侧用 `AudioCapturer` 拿，所以这里用 Threadsafe Function 把控制
//! 命令投过去，ArkTS 直接写 WAV、按 100 ms 回一次电平和时长；Rust 只等
//! 开始/结束两个回信（与 tts.rs、picker.rs 同一条路）。
//!
//! 采集在 `open` 时就启动，面板没按 Record 也有电平；`begin` 只新建文件，
//! 暂停时不写样本（暂停段从文件里剪掉，和官方 cpal 路径一致）。

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use concat_host::record::{Level, SystemMicrophone, SystemMicrophoneHost, Take};
use napi_ohos::bindgen_prelude::{FnArgs, Function, Unknown};
use napi_ohos::threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode};
use napi_ohos::{Result, Status};

// Callee-handled 模式在参数前加一个 null error，ArkTS 侧仍是
// (id, op, path, value)。
type AudioJsArgs = FnArgs<(u32, String, String, f64)>;
type AudioCallback = ThreadsafeFunction<AudioJsArgs, Unknown<'static>, AudioJsArgs, Status, false>;

static AUDIO_CALLBACK: Mutex<Option<AudioCallback>> = Mutex::new(None);
static ACTIVE: Mutex<Option<Arc<State>>> = Mutex::new(None);
static NEXT_ID: AtomicU32 = AtomicU32::new(1);

/// 打开麦克风最多等多久：首次会弹系统授权框。
const OPEN_WAIT: Duration = Duration::from_secs(60);
const BEGIN_WAIT: Duration = Duration::from_secs(15);
const END_WAIT: Duration = Duration::from_secs(15);

/// 一次录音会话的状态：ArkTS 回的电平、时长、完成都落在这里。
struct State {
    id: u32,
    rate: AtomicU32,
    opened: Mutex<Option<Sender<std::result::Result<u32, String>>>>,
    begun: Mutex<Option<Sender<std::result::Result<(), String>>>>,
    ended: Mutex<Option<Sender<std::result::Result<(f64, PathBuf), String>>>>,
    path: Mutex<Option<PathBuf>>,
    first: Mutex<Option<Instant>>,
    seconds: Mutex<f64>,
    meter: Mutex<Meter>,
    heard: AtomicBool,
    failed: Mutex<Option<String>>,
    gain: AtomicU32,
}

#[derive(Default)]
struct Meter {
    peak: f32,
    rms: f32,
    clipped: bool,
}

impl Meter {
    fn add(&mut self, peak: f32, rms: f32, clipped: bool) {
        self.peak = self.peak.max(peak);
        self.rms = self.rms.max(rms);
        self.clipped |= clipped;
    }

    fn take(&mut self) -> Level {
        Level {
            peak: self.peak.min(1.0),
            rms: self.rms.min(1.0),
            clipped: self.clipped,
        }
    }
}

impl State {
    fn new(id: u32) -> Self {
        State {
            id,
            rate: AtomicU32::new(16_000),
            opened: Mutex::new(None),
            begun: Mutex::new(None),
            ended: Mutex::new(None),
            path: Mutex::new(None),
            first: Mutex::new(None),
            seconds: Mutex::new(0.0),
            meter: Mutex::new(Meter::default()),
            heard: AtomicBool::new(false),
            failed: Mutex::new(None),
            gain: AtomicU32::new(1.0f32.to_bits()),
        }
    }
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn post(state: &State, op: &str, path: &str, value: f64) -> std::result::Result<(), String> {
    let args = FnArgs::from((state.id, op.to_owned(), path.to_owned(), value));
    let posted = AUDIO_CALLBACK.lock().ok().and_then(|callback| {
        callback.as_ref().map(|callback| {
            callback.call(args, ThreadsafeFunctionCallMode::NonBlocking)
        })
    });
    match posted {
        Some(Status::Ok) => Ok(()),
        _ => Err("the microphone bridge is not attached".to_owned()),
    }
}

pub fn attach(callback: Function<'static>) -> Result<String> {
    let callback: AudioCallback = callback
        .build_threadsafe_function::<AudioJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = AUDIO_CALLBACK.lock() {
        *slot = Some(callback);
    }
    log::info!("concat-ohos audio: ArkTS microphone callback registered");
    Ok("ArkTS microphone callback registered".to_string())
}

/// 把系统麦克风装进官方 record。第一次调用生效；重复调用无害。
pub fn install() {
    concat_host::record::install_system_microphone(SystemMicrophoneHost {
        names: vec!["Default microphone".to_owned()],
        open: Box::new(open),
    });
}

fn open(_name: Option<&str>) -> std::result::Result<Box<dyn SystemMicrophone>, String> {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let state = Arc::new(State::new(id));
    let (sender, receiver) = mpsc::channel();
    *lock(&state.opened) = Some(sender);
    if let Ok(mut slot) = ACTIVE.lock() {
        *slot = Some(Arc::clone(&state));
    }
    post(&state, "open", "", 0.0)?;
    match receiver.recv_timeout(OPEN_WAIT) {
        Ok(Ok(rate)) => {
            state.rate.store(rate.max(8_000), Ordering::Relaxed);
            log::info!("concat-ohos audio: microphone open at {rate} Hz");
            Ok(Box::new(OhosMicrophone { state }))
        }
        Ok(Err(error)) => {
            *lock(&state.failed) = Some(error.clone());
            Err(error)
        }
        Err(_) => Err("the microphone did not open in time".to_owned()),
    }
}

struct OhosMicrophone {
    state: Arc<State>,
}

impl SystemMicrophone for OhosMicrophone {
    fn name(&self) -> &str {
        "Default microphone"
    }

    fn rate(&self) -> u32 {
        self.state.rate.load(Ordering::Relaxed)
    }

    fn begin(&self, path: PathBuf) -> std::result::Result<(), String> {
        let (sender, receiver) = mpsc::channel();
        *lock(&self.state.begun) = Some(sender);
        *lock(&self.state.path) = Some(path.clone());
        *lock(&self.state.first) = None;
        *lock(&self.state.seconds) = 0.0;
        self.state.heard.store(false, Ordering::Relaxed);
        *lock(&self.state.meter) = Meter::default();
        post(&self.state, "begin", &path.to_string_lossy(), 0.0)?;
        let result = match receiver.recv_timeout(BEGIN_WAIT) {
            Ok(result) => result,
            Err(_) => Err("the microphone did not start the take in time".to_owned()),
        };
        if result.is_ok() {
            *lock(&self.state.first) = Some(Instant::now());
        }
        result
    }

    fn pause(&self) {
        let _ = post(&self.state, "pause", "", 0.0);
    }

    fn resume(&self) {
        let _ = post(&self.state, "resume", "", 0.0);
    }

    fn set_gain(&self, gain: f32) {
        let gain = gain.clamp(0.0, 16.0);
        self.state
            .gain
            .store(gain.to_bits(), Ordering::Relaxed);
        let _ = post(&self.state, "gain", "", f64::from(gain));
    }

    fn end(&self) -> std::result::Result<Take, String> {
        let (sender, receiver) = mpsc::channel();
        *lock(&self.state.ended) = Some(sender);
        post(&self.state, "end", "", 0.0)?;
        let result = match receiver.recv_timeout(END_WAIT) {
            Ok(result) => result,
            Err(_) => Err("the microphone did not finish the take in time".to_owned()),
        };
        match result {
            Ok((seconds, path)) => {
                let first = *lock(&self.state.first);
                Ok(Take {
                    path,
                    seconds,
                    first,
                })
            }
            Err(error) => {
                if let Some(path) = lock(&self.state.path).take() {
                    let _ = std::fs::remove_file(&path);
                }
                Err(error)
            }
        }
    }

    fn level(&self) -> Level {
        lock(&self.state.meter).take()
    }

    fn seconds(&self) -> f64 {
        *lock(&self.state.seconds)
    }

    fn heard(&self) -> bool {
        self.state.heard.load(Ordering::Relaxed)
    }

    fn failed(&self) -> Option<String> {
        lock(&self.state.failed).clone()
    }
}

impl Drop for OhosMicrophone {
    fn drop(&mut self) {
        let _ = post(&self.state, "close", "", 0.0);
        if let Ok(mut slot) = ACTIVE.lock() {
            if slot.as_ref().map(|active| active.id) == Some(self.state.id) {
                *slot = None;
            }
        }
    }
}

fn with_state(id: u32) -> Option<Arc<State>> {
    ACTIVE
        .lock()
        .ok()
        .and_then(|slot| slot.as_ref().filter(|state| state.id == id).cloned())
}

/// ArkTS 开好麦克风（或失败）后回信。
pub fn opened(id: u32, ok: bool, message: String, rate: u32) {
    let Some(state) = with_state(id) else {
        log::warn!("concat-ohos audio: opened for an unknown session {id}");
        return;
    };
    if let Some(sender) = lock(&state.opened).take() {
        let _ = sender.send(if ok { Ok(rate) } else { Err(message) });
    }
}

/// ArkTS 建好 take 文件后回信。
pub fn begun(id: u32, ok: bool, message: String) {
    let Some(state) = with_state(id) else {
        return;
    };
    if let Some(sender) = lock(&state.begun).take() {
        let _ = sender.send(if ok { Ok(()) } else { Err(message) });
    }
}

/// ArkTS 写完 WAV 后回信：秒数与文件路径。
pub fn finished(id: u32, ok: bool, message: String, seconds: f64) {
    let Some(state) = with_state(id) else {
        return;
    };
    let path = lock(&state.path).take();
    if let Some(sender) = lock(&state.ended).take() {
        let result = match (ok, path) {
            (true, Some(path)) => Ok((seconds.max(0.0), path)),
            (true, None) => Err("no take was being recorded".to_owned()),
            (false, _) => Err(message),
        };
        let _ = sender.send(result);
    }
}

/// ArkTS 每个 100 ms 采样块回一次：电平、已写秒数、是否听到声音。
pub fn level(id: u32, peak: f32, rms: f32, clipped: bool, seconds: f64, heard: bool) {
    let Some(state) = with_state(id) else {
        return;
    };
    lock(&state.meter).add(peak, rms, clipped);
    *lock(&state.seconds) = seconds.max(0.0);
    if heard {
        state.heard.store(true, Ordering::Relaxed);
    }
}

/// 采集中途出错：面板会把它当设备丢失。
pub fn error(id: u32, message: String) {
    let Some(state) = with_state(id) else {
        return;
    };
    log::warn!("concat-ohos audio: {message}");
    *lock(&state.failed) = Some(message.clone());
    // 正在等的回信立即失败，不让面板卡在等待里。
    if let Some(sender) = lock(&state.opened).take() {
        let _ = sender.send(Err(message.clone()));
    }
    if let Some(sender) = lock(&state.begun).take() {
        let _ = sender.send(Err(message.clone()));
    }
    if let Some(sender) = lock(&state.ended).take() {
        let _ = sender.send(Err(message));
    }
}
