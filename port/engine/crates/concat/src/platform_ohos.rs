// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah and Concat contributors

use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicI8, AtomicU32, Ordering};
use std::time::Instant;

use slint::PlatformError;

use crate::gpu::Gpu;

pub const MACOS: bool = false;
pub const OWN_WINDOW_BUTTONS: bool = false;

/// What the system says its theme is, when the shell has told us:
/// `Some(true)` dark, `Some(false)` light. The window follows it until the
/// person picks a theme of their own in Settings (`prefs.dark`), after
/// which the recollection is only a fact about the system, not a choice.
static SYSTEM_DARK: AtomicI8 = AtomicI8::new(-1);

/// Remembers the system's theme; the shell calls this at launch and again
/// whenever the system reports a configuration change.
pub fn set_system_dark(dark: bool) {
    SYSTEM_DARK.store(if dark { 1 } else { 0 }, Ordering::Relaxed);
}

/// The system's theme, or `None` before the shell has said (the first
/// frames of a launch on a backend that cannot report it).
pub fn system_dark() -> Option<bool> {
    match SYSTEM_DARK.load(Ordering::Relaxed) {
        0 => Some(false),
        1 => Some(true),
        _ => None,
    }
}

/// The platform's folder picker, installed by the HarmonyOS shell once the
/// ArkTS side has a picker to hand. Called on the event loop and allowed to
/// block: the picker is a system sheet on another thread, and the window
/// behind it is not asked to draw until an answer comes back.
pub type FolderPicker = Box<dyn Fn(&str, &str) -> Option<PathBuf> + Send + Sync>;

static FOLDER_PICKER: Mutex<Option<FolderPicker>> = Mutex::new(None);

/// Installs the folder picker; a later install replaces the earlier one.
pub fn install_folder_picker(picker: FolderPicker) {
    if let Ok(mut slot) = FOLDER_PICKER.lock() {
        *slot = Some(picker);
    }
}

/// The platform's media picker: asks the shell for files matching the
/// extensions (`suffixes`, lowercase, no dot; empty is every kind), and
/// calls back later with the copies it made inside the sandbox, or with an
/// empty list for nothing. Installed before the window runs.
pub type FilesPicker = Box<dyn Fn(&str, Vec<String>, Box<dyn FnOnce(Vec<PathBuf>) + Send>) + Send + Sync>;

static FILES_PICKER: Mutex<Option<FilesPicker>> = Mutex::new(None);

/// Installs the media picker; a later install replaces the earlier one.
pub fn install_files_picker(picker: FilesPicker) {
    if let Ok(mut slot) = FILES_PICKER.lock() {
        *slot = Some(picker);
    }
}

/// Moves a finished render where the person asked it to go: the shell copies
/// it to the folder picked in the export sheet, and answers with the place
/// it ended up (docs/70). Installed before the window runs.
pub type ExportPublisher =
    Box<dyn Fn(String, Box<dyn FnOnce(Result<String, String>) + Send>) + Send + Sync>;

static EXPORT_PUBLISHER: Mutex<Option<ExportPublisher>> = Mutex::new(None);
static EXPORT_TARGET_ARMED: AtomicBool = AtomicBool::new(false);

/// Installs the export publisher; a later install replaces the earlier one.
pub fn install_export_publisher(publisher: ExportPublisher) {
    if let Ok(mut slot) = EXPORT_PUBLISHER.lock() {
        *slot = Some(publisher);
    }
}

/// Arms the publisher: the export sheet picked a folder outside the sandbox,
/// so the finished file must be handed over once the render ends.
pub fn set_export_target(armed: bool) {
    EXPORT_TARGET_ARMED.store(armed, Ordering::Relaxed);
}

pub fn publish_export(
    path: PathBuf,
    done: impl FnOnce(Result<String, String>) + Send + 'static,
) -> bool {
    if !EXPORT_TARGET_ARMED.load(Ordering::Relaxed) {
        return false;
    }
    let callback: Box<dyn FnOnce(Result<String, String>) + Send> = Box::new(done);
    let handed = EXPORT_PUBLISHER
        .lock()
        .ok()
        .and_then(|slot| {
            slot.as_ref()
                .map(|publisher| publisher(path.to_string_lossy().into_owned(), callback))
        });
    if handed.is_none() {
        log::warn!("export: the OHOS publisher is not installed; the file stays in the sandbox");
    }
    handed.is_some()
}

/// The scale the system asks for, as a multiplier of the display's own: the
/// HarmonyOS font size slider (`Configuration.fontSizeScale`), which the
/// shell reports at launch and on every configuration change. The bits are
/// zero until the shell has said, and the interface then keeps the display's
/// own scale.
static SYSTEM_UI_SCALE_BITS: AtomicU32 = AtomicU32::new(0);

/// The interface scale Settings chose, as a percent of the display's own;
/// 0 follows the system's font size. See [`apply_ui_scale`].
static UI_SCALE: AtomicU32 = AtomicU32::new(0);

/// The multiplier [`apply_ui_scale`] last gave the open window; the window's
/// own scale factor over this is the display's.
static APPLIED_UI_SCALE_BITS: AtomicU32 = AtomicU32::new(f32::to_bits(1.0));

/// Remembers the system's font size scale; the shell clamps it to the
/// 0.5–1.5 the product supports (docs/135 §九 #4) and calls this at launch
/// and on every configuration change. Followed while Settings reads
/// "System"; a percent picked there wins over it.
pub fn set_system_ui_scale(scale: f32) {
    if scale.is_finite() && scale > 0.0 {
        let clamped = scale.clamp(0.5, 1.5);
        SYSTEM_UI_SCALE_BITS.store(clamped.to_bits(), Ordering::Relaxed);
        log::info!("display: the system asks for a {clamped:.2}× interface scale");
    }
}

/// The system's font size scale, or `None` before the shell has said.
pub fn system_ui_scale() -> Option<f32> {
    let bits = SYSTEM_UI_SCALE_BITS.load(Ordering::Relaxed);
    (bits != 0).then(|| f32::from_bits(bits))
}

/// Remembers the interface scale Settings chose: a percent of the display's
/// own, or `None` for the system's font size.
pub fn set_ui_scale(percent: Option<u32>) {
    UI_SCALE.store(percent.unwrap_or(0), Ordering::Relaxed);
}

/// The multiplier the window should wear now: the Settings choice when
/// there is one, else the system's font size scale (1 until it is known).
fn chosen_ui_scale() -> f32 {
    let percent = UI_SCALE.load(Ordering::Relaxed);
    if percent != 0 {
        percent as f32 / 100.0
    } else {
        system_ui_scale().unwrap_or(1.0)
    }
}

/// Scales `window` to the display's own scale times the chosen multiplier.
/// The OHOS backend has no winit window to ask for the display's scale, so
/// the factor it last applied is remembered and divided back out; the window
/// keeps its physical size and lays the interface out again in fewer logical
/// pixels, as the desktop's `apply_ui_scale` does.
pub fn apply_ui_scale(window: &slint::Window) {
    let chosen = chosen_ui_scale();
    let applied = f32::from_bits(APPLIED_UI_SCALE_BITS.load(Ordering::Relaxed));
    let current = window.scale_factor();
    let base = if applied > 0.0 { current / applied } else { current };
    let factor = (base * chosen).max(0.001);
    if (current - factor).abs() < 1e-3 {
        APPLIED_UI_SCALE_BITS.store(chosen.to_bits(), Ordering::Relaxed);
        return;
    }
    log::info!(
        "display: interface scale {factor:.2} · the display's {base:.2} times the chosen {chosen:.2}"
    );
    let physical = window.size();
    window.dispatch_event(slint::platform::WindowEvent::ScaleFactorChanged {
        scale_factor: factor,
    });
    window.dispatch_event(slint::platform::WindowEvent::Resized {
        size: physical.to_logical(factor),
    });
    APPLIED_UI_SCALE_BITS.store(chosen.to_bits(), Ordering::Relaxed);
}

/// This product is a tablet's and a PC's: **there is no phone shell here**
/// (2026-12-01, docs/50 §3.2). `CONCAT_PHONE` is not read on OHOS, so the
/// official phone UI under `ui/phone/` is never worn and a narrow window
/// keeps the desk's dock rather than switching to it.
pub fn phone() -> bool {
    false
}

pub fn select_backend(
    _on_files_dropped: impl Fn(Vec<PathBuf>) + 'static,
    _on_pressed_away: impl Fn() + 'static,
    _on_focused: impl Fn() + 'static,
    _on_exiting: impl Fn() + 'static,
) -> Result<Option<Gpu>, PlatformError> {
    Ok(None)
}

pub fn report_startup_failure(error: &str) {
    log::error!("start: could not start the window: {error}");
}

pub fn no_graphics_driver() -> bool {
    false
}

pub fn keys(parts: &[&str]) -> String {
    slint::Keys::from_parts(parts.iter().copied())
        .map(|keys| keys.to_string())
        .unwrap_or_default()
}

pub fn delete_key(shift: bool) -> String {
    if shift { "Shift+Del" } else { "Del" }.to_owned()
}

pub fn minimize(_window: &slint::Window) {}

pub fn is_maximized(_window: &slint::Window) -> bool {
    false
}

pub fn begin_drag(_window: &slint::Window) {}

pub fn toggle_maximize(_window: &slint::Window) {}

pub fn pick_folder(title: &str, start: &str) -> Option<PathBuf> {
    crate::probe::note_pick_folder();
    let started = Instant::now();
    let picked = FOLDER_PICKER
        .lock()
        .ok()
        .and_then(|slot| slot.as_ref().map(|picker| picker(title, start)))
        .flatten();
    let waited = started.elapsed().as_millis() as u64;
    match &picked {
        Some(path) => crate::probe::note_pick_result(&path.to_string_lossy(), waited),
        None => crate::probe::note_pick_result("", waited),
    }
    match &picked {
        Some(path) => log::info!(
            "start: folder picker chose {path:?} after {waited} ms ({title})"
        ),
        None => log::info!(
            "start: folder picker answered nothing after {waited} ms ({title})"
        ),
    }
    picked
}

pub fn pick_files_async(
    title: &str,
    filter: Option<(&str, &[&str])>,
    on_picked: impl FnOnce(Vec<PathBuf>) + Send + 'static,
) {
    crate::probe::note_files_pick();
    let suffixes: Vec<String> = filter
        .map(|(_, extensions)| extensions.iter().map(|extension| extension.to_string()).collect())
        .unwrap_or_default();
    let callback: Box<dyn FnOnce(Vec<PathBuf>) + Send> = Box::new(on_picked);
    let picked = FILES_PICKER
        .lock()
        .ok()
        .and_then(|slot| {
            slot.as_ref()
                .map(|picker| picker(title, suffixes, callback))
        });
    if picked.is_none() {
        log::warn!("import: the OHOS file picker is not installed; nothing was picked ({title})");
    }
}

pub fn save_file(
    _title: &str,
    _directory: &std::path::Path,
    _name: &str,
    _filter: (&str, &[&str]),
) -> Option<PathBuf> {
    None
}

pub fn pick_files(_title: &str, _filter: Option<(&str, &[&str])>) -> Option<Vec<PathBuf>> {
    None
}

pub fn reveal(path: &str) -> Result<(), String> {
    Err(format!(
        "this device has no file manager bridge to open {path} with"
    ))
}

/// The platform's browser: takes an address and starts the system's handler
/// for it. Installed by the shell, which is the side that can start an
/// ability; until it is, [`open_link`] says there is no bridge.
pub type LinkOpener = Box<dyn Fn(&str) -> Result<(), String> + Send + Sync>;

static LINK_OPENER: Mutex<Option<LinkOpener>> = Mutex::new(None);

/// Installs the browser bridge; a later install replaces the earlier one.
pub fn install_link_opener(opener: LinkOpener) {
    if let Ok(mut slot) = LINK_OPENER.lock() {
        *slot = Some(opener);
    }
}

pub fn open_link(url: &str) -> Result<(), String> {
    let opener = LINK_OPENER
        .lock()
        .ok()
        .and_then(|slot| slot.as_ref().map(|opener| opener(url)));
    match opener {
        Some(result) => result,
        None => Err(format!(
            "this device has no browser bridge to open {url} with"
        )),
    }
}

/// 麦克风的系统授权在 `AudioCapturer` 第一次打开时弹框（ArkTS 侧
/// `requestPermissionsFromUser`），这里若先返回 false，面板会永远停在
/// 「No microphone」。放行，让开麦那一步去要权限；拒绝了由录音器把
/// 系统错误原文报回面板。
pub fn microphone_allowed() -> bool {
    true
}

pub fn published_folder() -> Option<&'static str> {
    None
}

pub fn publish_document(
    _path: PathBuf,
    _mime: &'static str,
    _on_done: impl FnOnce(Result<String, String>) + Send + 'static,
) -> bool {
    false
}

pub fn share_log() -> Result<(), String> {
    let files: Vec<PathBuf> = concat_host::logs::previous()
        .map(|run| run.path.clone())
        .into_iter()
        .chain(concat_host::logs::current().map(std::path::Path::to_path_buf))
        .filter(|path| path.is_file())
        .collect();
    log::info!("settings: Share the log · {} file(s)", files.len());
    if files.is_empty() {
        return Err("this run keeps no log file".to_owned());
    }
    match LOG_SHARER.lock() {
        Ok(slot) => match slot.as_ref() {
            Some(share) => share(&files),
            None => Err("this tablet offers no way to share a file".to_owned()),
        },
        Err(_) => Err("the share bridge is poisoned".to_owned()),
    }
}

/// How the HarmonyOS shell shares the log: Share Kit shows the system's own
/// panel with the current and previous run's files. Installed before the
/// window runs.
pub type LogSharer = Box<dyn Fn(&[PathBuf]) -> Result<(), String> + Send + Sync>;

static LOG_SHARER: Mutex<Option<LogSharer>> = Mutex::new(None);

pub fn install_log_sharer(sharer: LogSharer) {
    if let Ok(mut slot) = LOG_SHARER.lock() {
        *slot = Some(sharer);
    }
}

/// How the shell hands a finished render to Share Kit: one video, the
/// system's own panel over the app. Installed before the window runs.
pub type ExportSharer = Box<dyn Fn(&PathBuf) -> Result<(), String> + Send + Sync>;

static EXPORT_SHARER: Mutex<Option<ExportSharer>> = Mutex::new(None);

pub fn install_export_sharer(sharer: ExportSharer) {
    if let Ok(mut slot) = EXPORT_SHARER.lock() {
        *slot = Some(sharer);
    }
}

/// The export sheet offers Share on a platform whose shell can show the
/// system's share sheet (docs/50 §7.1 #10).
pub fn shares_export() -> bool {
    EXPORT_SHARER.lock().map(|slot| slot.is_some()).unwrap_or(false)
}

/// A phone has no file manager bridge to show a sandbox path in, so the
/// sheet does not offer Show in folder here.
pub fn reveals_export() -> bool {
    false
}

/// Hands a finished render to the system share sheet; the shell opens it
/// and this returns at once.
pub fn share_export(path: &str) -> Result<(), String> {
    let path = Path::new(path);
    if !path.is_file() {
        return Err(format!("the file is not there: {}", path.display()));
    }
    log::info!("export: Share · {}", path.display());
    match EXPORT_SHARER.lock() {
        Ok(slot) => match slot.as_ref() {
            Some(share) => share(&path.to_path_buf()),
            None => Err("this tablet offers no way to share a file".to_owned()),
        },
        Err(_) => Err("the share bridge is poisoned".to_owned()),
    }
}

/// How the shell saves a finished render to the system gallery: the
/// PhotoAccessHelper authorization dialog grants the write and the shell
/// copies the file into the asset. Installed before the window runs.
pub type ExportGallerySaver = Box<dyn Fn(&PathBuf) -> Result<(), String> + Send + Sync>;

static EXPORT_GALLERY_SAVER: Mutex<Option<ExportGallerySaver>> = Mutex::new(None);

pub fn install_export_gallery_saver(saver: ExportGallerySaver) {
    if let Ok(mut slot) = EXPORT_GALLERY_SAVER.lock() {
        *slot = Some(saver);
    }
}

/// The export sheet offers Save to gallery on a platform whose shell can
/// write to the system gallery (docs/50 §7.1 #11).
pub fn saves_export_to_gallery() -> bool {
    EXPORT_GALLERY_SAVER
        .lock()
        .map(|slot| slot.is_some())
        .unwrap_or(false)
}

/// Saves a finished render to the system gallery; the shell shows the
/// system's authorization dialog and this returns at once.
pub fn save_export_to_gallery(path: &str) -> Result<(), String> {
    let path = Path::new(path);
    if !path.is_file() {
        return Err(format!("the file is not there: {}", path.display()));
    }
    log::info!("export: Save to gallery · {}", path.display());
    match EXPORT_GALLERY_SAVER.lock() {
        Ok(slot) => match slot.as_ref() {
            Some(save) => save(&path.to_path_buf()),
            None => Err("this tablet offers no way to save to the gallery".to_owned()),
        },
        Err(_) => Err("the gallery bridge is poisoned".to_owned()),
    }
}
