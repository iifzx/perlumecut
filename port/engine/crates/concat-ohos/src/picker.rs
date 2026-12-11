//! ArkTS 平台选择器桥。
//!
//! 官方 `platform_ohos::pick_folder` 是同步钩子：`host::after_dialog` 在
//! Slint 事件循环里直接调用它。鸿蒙的选择器是 ArkTS 的系统 sheet，
//! 只能在 ArkTS 主线程上开；所以这里用 Threadsafe Function 把请求投到
//! ArkTS，事件循环线程阻塞等回信，ArkTS 选完再调 `ui_picker_result`。
//! Slint 线程阻塞期间 ArkUI 主线程仍在跑，sheet 与窗口合成不受影响。

use std::path::PathBuf;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::mpsc::{self, Sender};
use std::time::Duration;

use napi_ohos::bindgen_prelude::{FnArgs, Function, Unknown};
use napi_ohos::threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode};
use napi_ohos::{Result, Status};

type PickJsArgs = FnArgs<(String, String)>;
// Callee-handled 模式会在参数前加一个 null error，ArkTS 侧仍是 (title, start)。
type PickCallback = ThreadsafeFunction<PickJsArgs, Unknown<'static>, PickJsArgs, Status, false>;

type FileJsArgs = FnArgs<(u32, String, String)>;
type FilePickCallback = ThreadsafeFunction<FileJsArgs, Unknown<'static>, FileJsArgs, Status, false>;

type ExportJsArgs = FnArgs<(String,)>;
type ExportCallback = ThreadsafeFunction<ExportJsArgs, Unknown<'static>, ExportJsArgs, Status, false>;

static PICK_CALLBACK: Mutex<Option<PickCallback>> = Mutex::new(None);
static PENDING: Mutex<Option<Sender<Option<String>>>> = Mutex::new(None);
static FILES_CALLBACK: Mutex<Option<FilePickCallback>> = Mutex::new(None);
static FILES_PENDING: Mutex<Option<(u32, Box<dyn FnOnce(Vec<PathBuf>) + Send>)>> = Mutex::new(None);
static NEXT_FILE_ID: AtomicU32 = AtomicU32::new(1);
static EXPORT_CALLBACK: Mutex<Option<ExportCallback>> = Mutex::new(None);
static EXPORT_PENDING: Mutex<Option<Box<dyn FnOnce(std::result::Result<String, String>) + Send>>> = Mutex::new(None);

/// 选择器最长等多久。用户可能在系统 sheet 里翻很久；超时只影响这一次
/// 打开，事件循环不会永久卡死。
const WAIT: Duration = Duration::from_secs(600);

pub fn attach(callback: Function<'static>) -> Result<String> {
    let callback: PickCallback = callback
        .build_threadsafe_function::<PickJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = PICK_CALLBACK.lock() {
        *slot = Some(callback);
    }
    log::info!("concat-ohos picker: ArkTS picker callback registered");
    Ok("ArkTS picker callback registered".to_string())
}

/// 同步入口，由 `platform_ohos::install_folder_picker` 装进官方钩子。
pub fn pick_folder(title: &str, start: &str) -> Option<PathBuf> {
    let (sender, receiver) = mpsc::channel();
    match PENDING.lock() {
        Ok(mut slot) => *slot = Some(sender),
        Err(_) => return None,
    }
    let args = FnArgs::from((title.to_owned(), start.to_owned()));
    let posted = PICK_CALLBACK
        .lock()
        .ok()
        .and_then(|callback| {
            callback
                .as_ref()
                .map(|callback| callback.call(args, ThreadsafeFunctionCallMode::NonBlocking))
        });
    if posted != Some(Status::Ok) {
        log::warn!("concat-ohos picker: no ArkTS callback, folder pick dropped");
        if let Ok(mut slot) = PENDING.lock() {
            *slot = None;
        }
        return None;
    }
    match receiver.recv_timeout(WAIT) {
        Ok(Some(path)) if !path.is_empty() => Some(PathBuf::from(path)),
        Ok(_) => None,
        Err(error) => {
            log::warn!("concat-ohos picker: no answer in {}s ({error})", WAIT.as_secs());
            if let Ok(mut slot) = PENDING.lock() {
                *slot = None;
            }
            None
        }
    }
}

/// ArkTS 侧选完（或取消）后回信；空串表示取消。
pub fn result(path: String) {
    let sender = PENDING.lock().ok().and_then(|mut slot| slot.take());
    match sender {
        Some(sender) => {
            let _ = sender.send(Some(path));
        }
        None => log::warn!("concat-ohos picker: a result arrived with no pick waiting"),
    }
}

/// 注册 ArkTS 侧的文件选择器（媒体库 Import 用）。
pub fn attach_files(callback: Function<'static>) -> Result<String> {    let callback: FilePickCallback = callback
        .build_threadsafe_function::<FileJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = FILES_CALLBACK.lock() {
        *slot = Some(callback);
    }
    log::info!("concat-ohos picker: ArkTS files callback registered");
    Ok("ArkTS files callback registered".to_string())
}

/// 官方 `platform::pick_files_async` 的实现：把请求投到 ArkTS，立刻返回；
/// ArkTS 选完并把素材拷进沙箱后，再按请求 id 回信（docs/70）。
pub fn pick_files(title: &str, suffixes: Vec<String>, done: Box<dyn FnOnce(Vec<PathBuf>) + Send>) {
    let id = NEXT_FILE_ID.fetch_add(1, Ordering::Relaxed);
    if let Ok(mut slot) = FILES_PENDING.lock() {
        if slot.is_some() {
            log::warn!("concat-ohos picker: a files pick is already waiting; the new one replaces it");
        }
        *slot = Some((id, done));
    }
    let args = FnArgs::from((id, title.to_owned(), suffixes.join(",")));
    let posted = FILES_CALLBACK
        .lock()
        .ok()
        .and_then(|callback| {
            callback
                .as_ref()
                .map(|callback| callback.call(args, ThreadsafeFunctionCallMode::NonBlocking))
        });
    if posted != Some(Status::Ok) {
        log::warn!("concat-ohos picker: no ArkTS files callback, import dropped");
        if let Ok(mut slot) = FILES_PENDING.lock() {
            if let Some((pending_id, done)) = slot.take() {
                if pending_id == id {
                    done(Vec::new());
                }
            }
        }
    }
}

/// ArkTS 选完（或取消）后回信：`paths` 是沙箱里的副本，空数组表示取消。
pub fn files_result(id: u32, paths: Vec<String>) {
    let pending = FILES_PENDING
        .lock()
        .ok()
        .and_then(|mut slot| {
            let matches = slot.as_ref().map(|(pending_id, _)| *pending_id == id).unwrap_or(false);
            if matches { slot.take() } else { None }
        });
    match pending {
        Some((_, done)) => {
            let paths: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
            concat::probe::note_files_result(paths.len());
            done(paths);
        }
        None => log::warn!("concat-ohos picker: a files result arrived with no import waiting (id={id})"),
    }
}

/// 注册 ArkTS 侧的导出落盘器：成片写完交给它拷到导出页选的目录。
pub fn attach_export(callback: Function<'static>) -> Result<String> {
    let callback: ExportCallback = callback
        .build_threadsafe_function::<ExportJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = EXPORT_CALLBACK.lock() {
        *slot = Some(callback);
    }
    log::info!("concat-ohos picker: ArkTS export callback registered");
    Ok("ArkTS export callback registered".to_string())
}

/// 官方 `platform::publish_export` 的实现：成片写完后把路径投给 ArkTS，
/// ArkTS 拷进导出页选的目录后再回信（docs/70）。
pub fn publish_export(
    path: String,
    done: Box<dyn FnOnce(std::result::Result<String, String>) + Send>,
) {
    if let Ok(mut slot) = EXPORT_PENDING.lock() {
        if slot.is_some() {
            log::warn!("concat-ohos picker: an export is already waiting; the new one replaces it");
        }
        *slot = Some(done);
    }
    let args = FnArgs::from((path.clone(),));
    let posted = EXPORT_CALLBACK
        .lock()
        .ok()
        .and_then(|callback| {
            callback
                .as_ref()
                .map(|callback| callback.call(args, ThreadsafeFunctionCallMode::NonBlocking))
        });
    if posted != Some(Status::Ok) {
        log::warn!("concat-ohos picker: no ArkTS export callback, the file stays in the sandbox");
        if let Ok(mut slot) = EXPORT_PENDING.lock() {
            if let Some(done) = slot.take() {
                done(Err(format!("导出已写入沙盒：{path}")));
            }
        }
    }
}

/// ArkTS 把成片拷到目标目录后回信：`ok` 与最终位置/原因。
pub fn publish_result(ok: bool, message: String) {
    let pending = EXPORT_PENDING.lock().ok().and_then(|mut slot| slot.take());
    match pending {
        Some(done) => done(if ok { Ok(message) } else { Err(message) }),
        None => log::warn!("concat-ohos picker: an export result arrived with no export waiting"),
    }
}

// ── 浏览器 ──
//
// GitHub 卡片、报告页的「在浏览器打开」都走 `platform::open_link`。鸿蒙
// 上调起浏览器要起一个 want，只能在 ArkTS 主线程做；这里同样用
// Threadsafe Function 把地址投过去，不等回信。

type LinkJsArgs = FnArgs<(String,)>;
type LinkCallback = ThreadsafeFunction<LinkJsArgs, Unknown<'static>, LinkJsArgs, Status, false>;

static LINK_CALLBACK: Mutex<Option<LinkCallback>> = Mutex::new(None);

/// 注册 ArkTS 侧的浏览器桥：收到地址就 startAbility。
pub fn attach_link(callback: Function<'static>) -> Result<String> {
    let callback: LinkCallback = callback
        .build_threadsafe_function::<LinkJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = LINK_CALLBACK.lock() {
        *slot = Some(callback);
    }
    log::info!("concat-ohos link: ArkTS browser callback registered");
    Ok("ArkTS browser callback registered".to_string())
}

/// `platform::open_link` 的实现：地址交给 ArkTS，由它起浏览器。
pub fn open_link(url: &str) -> std::result::Result<(), String> {
    let args = FnArgs::from((url.to_owned(),));
    let posted = LINK_CALLBACK.lock().ok().and_then(|callback| {
        callback
            .as_ref()
            .map(|callback| callback.call(args, ThreadsafeFunctionCallMode::NonBlocking))
    });
    match posted {
        Some(Status::Ok) => Ok(()),
        _ => {
            log::warn!("concat-ohos link: no ArkTS browser callback, {url} not opened");
            Err("this device has no browser bridge".to_string())
        }
    }
}

