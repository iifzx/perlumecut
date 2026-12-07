//! 系统 TTS 的 ArkTS 桥。
//!
//! 官方 `concat-speech` 把「手机自己的声音」抽象成同步钩子
//! [`concat_speech::tts::set_system_voice`]：给一段文字、一个 WAV 路径和
//! 语速，写完才返回。鸿蒙的 Core Speech Kit 是 ArkTS 的异步引擎，只能在
//! ArkTS 主线程上创建和收听；所以这里用 Threadsafe Function 把请求投到
//! ArkTS，合成线程阻塞等回信，ArkTS 写完 WAV 再调 `ui_tts_result`
//! （与 picker.rs 同一条路）。
//!
//! 合成的 PCM 分片、WAV 头都由 ArkTS 侧写；Rust 只认最后那个文件路径，
//! 与 Android 的 `set_system_voice` 完全一致。

use std::path::Path;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::mpsc::{self, Sender};
use std::time::Duration;

use napi_ohos::bindgen_prelude::{FnArgs, Function, Unknown};
use napi_ohos::threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode};
use napi_ohos::{Result, Status};

// Callee-handled 模式在参数前加一个 null error，ArkTS 侧仍是
// (requestId, text, path, speed)。
type TtsJsArgs = FnArgs<(u32, String, String, f32)>;
type TtsCallback = ThreadsafeFunction<TtsJsArgs, Unknown<'static>, TtsJsArgs, Status, false>;

static TTS_CALLBACK: Mutex<Option<TtsCallback>> = Mutex::new(None);
static PENDING: Mutex<Option<(u32, Sender<std::result::Result<(), String>>)>> = Mutex::new(None);
static NEXT_REQUEST: AtomicU32 = AtomicU32::new(1);

/// 一段文字最长等多久。合成是离线的，几千字也在一分钟内；留足余量，
/// 但绝不让识别线程永久卡死。
const WAIT: Duration = Duration::from_secs(600);

pub fn attach(callback: Function<'static>) -> Result<String> {
    let callback: TtsCallback = callback
        .build_threadsafe_function::<TtsJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = TTS_CALLBACK.lock() {
        *slot = Some(callback);
    }
    log::info!("concat-ohos tts: ArkTS system voice callback registered");
    Ok("ArkTS system voice callback registered".to_string())
}

/// 把系统声音装进官方 speech 引擎。第一次调用生效；重复调用无害。
pub fn install() {
    concat_speech::tts::set_system_voice(Box::new(
        |text: &str, path: &Path, speed: f32| speak(text, path, speed),
    ));
}

/// 同步入口：投给 ArkTS，等它把 WAV 写完。
fn speak(text: &str, path: &Path, speed: f32) -> std::result::Result<(), String> {
    let id = NEXT_REQUEST.fetch_add(1, Ordering::Relaxed);
    let (sender, receiver) = mpsc::channel();
    match PENDING.lock() {
        Ok(mut slot) => {
            if slot.is_some() {
                log::warn!("concat-ohos tts: a synthesis is already waiting; the new one replaces it");
            }
            *slot = Some((id, sender));
        }
        Err(_) => return Err("system voice state poisoned".to_string()),
    }
    let args = FnArgs::from((
        id,
        text.to_owned(),
        path.to_string_lossy().into_owned(),
        speed,
    ));
    let posted = TTS_CALLBACK
        .lock()
        .ok()
        .and_then(|callback| {
            callback
                .as_ref()
                .map(|callback| callback.call(args, ThreadsafeFunctionCallMode::NonBlocking))
        });
    if posted != Some(Status::Ok) {
        log::warn!("concat-ohos tts: no ArkTS callback, synthesis dropped");
        if let Ok(mut slot) = PENDING.lock() {
            *slot = None;
        }
        return Err("system text-to-speech is not attached".to_string());
    }
    match receiver.recv_timeout(WAIT) {
        Ok(result) => result,
        Err(error) => {
            log::warn!("concat-ohos tts: no answer in {}s ({error})", WAIT.as_secs());
            if let Ok(mut slot) = PENDING.lock() {
                if slot.as_ref().map(|(pending, _)| *pending) == Some(id) {
                    *slot = None;
                }
            }
            Err(format!(
                "system text-to-speech did not answer in {}s",
                WAIT.as_secs()
            ))
        }
    }
}

/// ArkTS 写完 WAV（或失败）后回信。
pub fn result(request_id: u32, ok: bool, message: String) {
    let pending = PENDING.lock().ok().and_then(|mut slot| {
        let matches = slot
            .as_ref()
            .map(|(pending, _)| *pending == request_id)
            .unwrap_or(false);
        if matches { slot.take() } else { None }
    });
    match pending {
        Some((_, sender)) => {
            let _ = sender.send(if ok { Ok(()) } else { Err(message) });
        }
        None => log::warn!(
            "concat-ohos tts: a result arrived with no synthesis waiting (id={request_id})"
        ),
    }
}
