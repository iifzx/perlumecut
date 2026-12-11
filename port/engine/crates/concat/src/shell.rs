// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah and Concat contributors

//! The bridge between the Slint window and the HarmonyOS native shell
//! (Phase 6, r156).
//!
//! The native shell owns the settings, docs and report overlays from M1 on.
//! Slint still draws the editor, so the two need one channel and one source
//! of truth:
//!
//! * Slint's own way into a sheet (`SettingsMsg::Open`, `InfoMsg::Open`) is
//!   intercepted while the shell is in `hybrid` mode. The sheet is not laid
//!   out in Slint; instead the ArkTS side is told to put its own overlay up.
//! * The overlay reads a snapshot of the same state the Slint sheet would
//!   have shown, built here from `SettingsData` / `InfoData` and the theme.
//!   Rust keeps the values, the words and the callbacks; ArkTS only draws.
//! * Every choice the overlay makes comes back as a `SettingsMsg` or
//!   `InfoMsg`, so the settings code keeps a single path and the Slint sheet
//!   can still be opened as the fallback for the pages not migrated yet.
//!
//! The channel is a callback installed by `concat-ohos`; a `Mutex` holds the
//! emitter and the current view. All of it is cheap and thread-safe: the
//! heavy lifting happens on the Slint thread inside `publish`.

use std::sync::atomic::{AtomicU8, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use slint::{ComponentHandle, Model};

use crate::format::{parse_colour, running_time, when_phrase};
use crate::host;
use crate::i18n::{t, tf};
use crate::keymap;
use crate::panes::export::ExportMsg;
use crate::panes::info::{InfoMsg, DOCS};
use crate::panes::settings::{SettingsMsg, SHORTCUTS_PAGE};
use crate::panes::start::{shown, StartMsg};
use crate::panes::Msg;
use crate::studio::Studio;
use crate::ui::{App, ModelData, ShortcutData, SystemFactData, Theme};

/// Bumped when the snapshot shape changes; ArkTS ignores a snapshot it does
/// not know. 2: the four native pages (shortcuts, models, automation) and
/// the picker carry their own words and actions (r157). 3: the native home
/// layer (r158). 4: the native editor chrome - title bar, menus, panes
/// (r159).
const SCHEMA_VERSION: i64 = 4;
/// The top bar's height, in logical pixels. The Slint window reserves the
/// same strip under `native-chrome` and the ArkUI bar draws over it.
/// r167: 48 → 58. The system's avoid area reports 36px but the notification
/// icons draw down to ~42px; the extra 10 keeps the menu pills off the
/// status bar. Keep in sync with `EditorChrome.BAR_HEIGHT` (48 + 10).
pub const CHROME_HEIGHT: f32 = 58.0;
/// Slint draws every sheet: the M1 rollback switch.
const MODE_SLINT: u8 = 0;
/// Slint draws the editor; the native shell draws the home, settings,
/// docs and report.
const MODE_HYBRID: u8 = 1;

static MODE: AtomicU8 = AtomicU8::new(MODE_SLINT);
static SEQ: AtomicU64 = AtomicU64::new(1);
static VIEW: Mutex<Option<View>> = Mutex::new(None);
static PENDING: Mutex<Option<Pending>> = Mutex::new(None);
static EMITTER: Mutex<Option<Arc<dyn Fn(String) + Send + Sync>>> = Mutex::new(None);
static LAST_EMIT: Mutex<Option<Instant>> = Mutex::new(None);
/// The last snapshot sent, so a publish that changed nothing the overlay
/// draws does not post the same JSON again.
static LAST_SNAPSHOT: Mutex<Option<String>> = Mutex::new(None);
/// Whether the native home layer is up, and the last home snapshot sent.
static HOME_SHOWN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
static LAST_HOME: Mutex<Option<String>> = Mutex::new(None);
/// The native editor chrome: its bar is up while a project is open, and
/// its snapshot is rebuilt only when something a menu draws has moved.
static CHROME_SHOWN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
static LAST_CHROME: Mutex<Option<String>> = Mutex::new(None);
static CHROME_STAMP: Mutex<Option<String>> = Mutex::new(None);

/// Which overlay the shell has up, and on which page.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum View {
    Settings(i32),
    /// Docs (0) or the report (1).
    Info(i32),
}

/// One event owed to ArkTS: an opening, a close, or a refresh.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Pending {
    Open,
    Close,
}

fn emitter() -> Option<Arc<dyn Fn(String) + Send + Sync>> {
    EMITTER.lock().ok().and_then(|slot| slot.clone())
}

fn view() -> Option<View> {
    VIEW.lock().ok().and_then(|slot| *slot)
}

fn set_view(view: Option<View>) {
    if let Ok(mut slot) = VIEW.lock() {
        *slot = view;
    }
}

fn pending() -> Option<Pending> {
    PENDING.lock().ok().and_then(|mut slot| slot.take())
}

fn set_pending(event: Pending) {
    if let Ok(mut slot) = PENDING.lock() {
        *slot = Some(event);
    }
}

fn clear_snapshot() {
    if let Ok(mut slot) = LAST_SNAPSHOT.lock() {
        *slot = None;
    }
}

/// Registers the ArkTS callback that receives JSON events. Called once, from
/// `ui_attach_shell`.
pub fn install_emitter(callback: Box<dyn Fn(String) + Send + Sync>) {
    if let Ok(mut slot) = EMITTER.lock() {
        *slot = Some(Arc::from(callback));
    }
}

/// `slint` or `hybrid`. Returns the mode now in force.
pub fn set_mode(mode: &str) -> String {
    let mode = match mode.trim().to_lowercase().as_str() {
        "hybrid" => MODE_HYBRID,
        _ => MODE_SLINT,
    };
    MODE.store(mode, Ordering::Relaxed);
    if mode == MODE_SLINT {
        set_view(None);
        if let Ok(mut slot) = PENDING.lock() {
            *slot = None;
        }
        // The native home layer belongs to hybrid mode too. Drop it before
        // Slint takes the launch screen back, and put the window's own
        // launch screen (hidden while the home was up) back in the same
        // turn of the loop.
        if HOME_SHOWN.swap(false, Ordering::Relaxed) {
            if let Ok(mut slot) = LAST_HOME.lock() {
                *slot = None;
            }
            emit(json!({ "type": "shell.home.close", "schemaVersion": SCHEMA_VERSION }));
            log::info!("shell: native home closed for the slint mode");
        }
        // The editor's bar belongs to hybrid too: Slint's own strip comes
        // back with it in the same turn of the loop.
        if CHROME_SHOWN.swap(false, Ordering::Relaxed) {
            if let Ok(mut slot) = LAST_CHROME.lock() {
                *slot = None;
            }
            if let Ok(mut slot) = CHROME_STAMP.lock() {
                *slot = None;
            }
            emit(json!({ "type": "shell.chrome.close", "schemaVersion": SCHEMA_VERSION }));
            log::info!("shell: native chrome closed for the slint mode");
        }
        let _ = host::on_ui(|_studio, app, _models| {
            app.set_native_home(false);
            app.set_native_chrome(false);
        });
    } else {
        // Going back to hybrid must restore the native launch screen at once;
        // otherwise the Slint start page stays up until some other event
        // triggers a publish (r158 found while exercising the fallback).
        let _ = host::on_ui(|studio, app, _models| {
            if studio.on_start {
                app.set_native_home(true);
                publish_home(studio, app);
            } else {
                app.set_native_chrome(true);
                publish_chrome(studio, app);
            }
        });
    }
    let name = if mode == MODE_HYBRID { "hybrid" } else { "slint" };
    log::info!("shell: mode {name}");
    name.to_owned()
}

/// Whether the native shell should draw a sheet right now. Without a
/// callback the answer is no, so a failed attach leaves the Slint sheets
/// working rather than nothing at all.
pub fn active() -> bool {
    MODE.load(Ordering::Relaxed) == MODE_HYBRID && emitter().is_some()
}

/// Slint asked for Settings. Returns true when the shell took it.
pub fn open_settings(tab: i32) -> bool {
    if !active() {
        return false;
    }
    set_view(Some(View::Settings(tab)));
    set_pending(Pending::Open);
    clear_snapshot();
    log::info!("shell: settings overlay asked for, tab {tab}");
    true
}

/// Settings asked for the Shortcuts page right after opening; the native
/// overlay follows the same message.
pub fn settings_tab(index: i32) -> bool {
    if !active() {
        return false;
    }
    if let Some(View::Settings(_)) = view() {
        set_view(Some(View::Settings(index)));
        return true;
    }
    false
}

/// Slint asked to close Settings.
pub fn close_settings() -> bool {
    if !active() {
        return false;
    }
    if !matches!(view(), Some(View::Settings(_))) {
        return false;
    }
    set_view(None);
    set_pending(Pending::Close);
    clear_snapshot();
    true
}

/// Slint asked for the guide or the report.
pub fn open_info(page: i32) -> bool {
    if !active() {
        return false;
    }
    set_view(Some(View::Info(page)));
    set_pending(Pending::Open);
    clear_snapshot();
    log::info!("shell: info overlay asked for, page {page}");
    true
}

/// The guide's chapter picker moved while the native overlay is up.
pub fn info_chapter(_chapter: i32) -> bool {
    if !active() {
        return false;
    }
    matches!(view(), Some(View::Info(_)))
}

/// Slint asked to close the guide or the report.
pub fn close_info() -> bool {
    if !active() {
        return false;
    }
    if !matches!(view(), Some(View::Info(_))) {
        return false;
    }
    set_view(None);
    set_pending(Pending::Close);
    clear_snapshot();
    true
}

/// Called at the end of `Studio::publish`: the one place that sees both the
/// fresh state and the window. Emits what ArkTS is owed.
pub fn publish(studio: &Studio, app: &App) {
    if !active() {
        return;
    }
    // The launch screen is Slint's until a project opens; in hybrid mode the
    // native home is drawn over it instead, so Slint's own launch page and
    // title bar are hidden while the home is up (r158). The editor's title
    // bar comes back with the project.
    app.set_native_home(studio.on_start);
    publish_home(studio, app);
    app.set_native_chrome_height(CHROME_HEIGHT);
    app.set_native_chrome(!studio.on_start);
    publish_chrome(studio, app);
    match pending() {
        Some(Pending::Open) => {
            *LAST_EMIT.lock().unwrap_or_else(|e| e.into_inner()) = Some(Instant::now());
            emit(open_json(app));
        }
        Some(Pending::Close) => {
            *LAST_EMIT.lock().unwrap_or_else(|e| e.into_inner()) = Some(Instant::now());
            emit(json!({ "type": "shell.close", "schemaVersion": SCHEMA_VERSION }));
        }
        None => {
            if view().is_none() {
                return;
            }
            // A settings overlay up while something is playing can publish
            // every frame; 150 ms is faster than a person reads and slow
            // enough not to flood the ArkTS queue. The same JSON is not
            // sent twice: a publish that changes nothing the overlay draws
            // costs one comparison.
            {
                let mut last = LAST_EMIT.lock().unwrap_or_else(|e| e.into_inner());
                if last.map(|at| at.elapsed() < Duration::from_millis(150)) == Some(true) {
                    return;
                }
                let value = snapshot_json(app);
                let text = value.to_string();
                let mut sent = LAST_SNAPSHOT.lock().unwrap_or_else(|e| e.into_inner());
                if sent.as_deref() == Some(text.as_str()) {
                    return;
                }
                *sent = Some(text);
                *last = Some(Instant::now());
                drop(sent);
                drop(last);
                emit(value);
            }
        }
    }
}

fn emit(value: Value) {
    let Some(callback) = emitter() else {
        return;
    };
    let text = value.to_string();
    callback(text);
}

/// The native home layer: up whenever the launch screen is, in hybrid mode.
fn publish_home(studio: &Studio, app: &App) {
    let shown_before = HOME_SHOWN.load(Ordering::Relaxed);
    if studio.on_start {
        let home = home_json(studio, app);
        let theme = theme_json(app);
        let text = json!({ "home": &home, "theme": &theme }).to_string();
        let mut last = LAST_HOME.lock().unwrap_or_else(|e| e.into_inner());
        if !shown_before {
            *last = Some(text);
            drop(last);
            HOME_SHOWN.store(true, Ordering::Relaxed);
            emit(json!({
                "type": "shell.home.open",
                "schemaVersion": SCHEMA_VERSION,
                "seq": SEQ.fetch_add(1, Ordering::Relaxed),
                "home": home,
                "theme": theme,
            }));
            log::info!("shell: native home opened");
        } else if last.as_deref() != Some(text.as_str()) {
            *last = Some(text);
            drop(last);
            emit(json!({
                "type": "shell.home.snapshot",
                "schemaVersion": SCHEMA_VERSION,
                "home": home,
                "theme": theme,
            }));
        }
    } else if shown_before {
        LAST_HOME.lock().unwrap_or_else(|e| e.into_inner()).take();
        HOME_SHOWN.store(false, Ordering::Relaxed);
        emit(json!({ "type": "shell.home.close", "schemaVersion": SCHEMA_VERSION }));
        log::info!("shell: native home closed as a project opened");
    }
}

fn home_json(studio: &Studio, app: &App) -> Value {
    let data = studio.start.data();
    let total = studio.recents.len() as i32;
    let returning = total > 0;

    let rows = shown(&studio.recents, data.query.as_str(), data.sort);
    let recents: Vec<Value> = rows
        .iter()
        .map(|recent| {
            let project = &recent.info;
            let poster = concat_host::media::poster_cache(&project.path);
            json!({
                "path": project.path.as_str(),
                "name": project.name.as_str(),
                "frame": format!("{} × {}", project.width, project.height),
                "when": when_phrase(recent.edited_at.unwrap_or(project.opened_at)),
                "length": studio
                    .recent_length_seconds(&project.path)
                    .filter(|seconds| *seconds > 0.0)
                    .map(running_time)
                    .unwrap_or_default(),
                "ratio": project.width as f64 / project.height.max(1) as f64,
                "missing": !recent.present,
                "poster": if poster.exists() {
                    poster.to_string_lossy().into_owned()
                } else {
                    String::new()
                },
            })
        })
        .collect();

    let aspects: Vec<Value> = (0..app.get_start_aspects().row_count())
        .filter_map(|index| app.get_start_aspects().row_data(index))
        .map(|chip| json!({
            "label": chip.label.to_string(),
            "ratio": chip.ratio as f64,
        }))
        .collect();
    let sizes: Vec<Value> = (0..app.get_start_sizes().row_count())
        .filter_map(|index| app.get_start_sizes().row_data(index))
        .map(|chip| json!({ "label": chip.label.to_string() }))
        .collect();
    let rates = strings(data.rate_options.clone());

    let mut texts = serde_json::Map::new();
    let mut put = |key: &str, value: String| {
        texts.insert(key.to_owned(), Value::String(value));
    };
    put("welcome", if returning { t("start.welcomeBack") } else { t("start.welcome") });
    put(
        "welcomeNote",
        if returning { t("start.welcomeBackNote") } else { t("start.welcomeNote") },
    );
    for key in [
        "newProject",
        "newProjectNote",
        "openProject",
        "importCapcut",
        "recentProjects",
        "searchProjects",
        "sortRecent",
        "sortName",
        "noProjectsYet",
        "noProjectsNote",
        "folderNotFound",
        "newsNote",
        "documentation",
        "keyboardShortcuts",
        "reportProblem",
        "location",
        "chooseAFolder",
        "choose",
        "shape",
        "background",
        "create",
        "creating",
        "projectFolderCreatedNow",
        "settingsApplyWholeEdit",
        "transparent",
        "removeFromList",
        "showInFolder",
    ] {
        put(key, t(&format!("start.{key}")));
    }
    for (key, locale) in [
        ("name", "common.name"),
        ("size", "common.size"),
        ("frameRate", "common.frameRate"),
        ("custom", "common.custom"),
        ("settings", "common.settings"),
    ] {
        put(key, t(locale));
    }
    put("cancel", t("common.cancel"));
    put("untitledProject", t("common.untitledProject"));
    put("github", "GitHub".to_owned());
    put("version", env!("CARGO_PKG_VERSION").to_owned());
    put("whatsNew", tf("start.whatsNew", &[&env!("CARGO_PKG_VERSION")]));
    // Kept with its placeholder: the page fills in the query it is showing.
    put("noMatches", t("start.noMatches"));

    json!({
        "recents": recents,
        "total": total,
        "query": data.query.to_string(),
        "sort": data.sort,
        "busy": data.busy,
        "composing": data.composing,
        "version": env!("CARGO_PKG_VERSION"),
        "capcut": app.get_capcut(),
        "start": {
            "name": data.name.to_string(),
            "location": data.location.to_string(),
            "aspect": data.aspect,
            "size": data.size,
            "rate": data.rate,
            "sizeReadout": data.size_readout.to_string(),
            "rateReadout": data.rate_readout.to_string(),
            "customWidth": data.custom_width as f64,
            "customHeight": data.custom_height as f64,
            "customFps": data.custom_fps as f64,
            "frameAspect": data.frame_aspect as f64,
            "canvas": hex_rgba(data.canvas),
            "rateOptions": rates,
            "error": data.error.to_string(),
            "dropped": data.dropped,
        },
        "aspects": aspects,
        "sizes": sizes,
        "rates": strings(data.rate_options),
        "texts": texts,
    })
}

// ── the native editor chrome ───────────────────────────────────────────

/// The bar over the editor: the project's name and saved state, the three
/// menus, the panel picker, Export and Settings (Phase 6 M2-b). Built only
/// when something it draws has moved - `chrome_stamp` - because a playing
/// project publishes on every frame.
pub(crate) fn publish_chrome(studio: &Studio, app: &App) {
    if !active() {
        return;
    }
    let shown_before = CHROME_SHOWN.load(Ordering::Relaxed);
    let wanted = !studio.on_start && !studio.meters.phone;
    if !wanted {
        if shown_before {
            CHROME_SHOWN.store(false, Ordering::Relaxed);
            LAST_CHROME.lock().unwrap_or_else(|e| e.into_inner()).take();
            CHROME_STAMP.lock().unwrap_or_else(|e| e.into_inner()).take();
            emit(json!({ "type": "shell.chrome.close", "schemaVersion": SCHEMA_VERSION }));
            log::info!("shell: native chrome closed as the project closed");
        }
        return;
    }
    let stamp = chrome_stamp(studio, app);
    let changed = CHROME_STAMP
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_deref()
        != Some(stamp.as_str());
    if changed {
        *CHROME_STAMP.lock().unwrap_or_else(|e| e.into_inner()) = Some(stamp);
    }
    if !changed && shown_before {
        return;
    }
    let chrome = chrome_json(studio, app);
    let theme = theme_json(app);
    let text = json!({ "chrome": &chrome, "theme": &theme }).to_string();
    let mut last = LAST_CHROME.lock().unwrap_or_else(|e| e.into_inner());
    if !shown_before {
        *last = Some(text);
        drop(last);
        CHROME_SHOWN.store(true, Ordering::Relaxed);
        emit(json!({
            "type": "shell.chrome.open",
            "schemaVersion": SCHEMA_VERSION,
            "seq": SEQ.fetch_add(1, Ordering::Relaxed),
            "chrome": chrome,
            "theme": theme,
        }));
        log::info!("shell: native chrome opened");
    } else if last.as_deref() != Some(text.as_str()) {
        *last = Some(text);
        drop(last);
        emit(json!({
            "type": "shell.chrome.snapshot",
            "schemaVersion": SCHEMA_VERSION,
            "chrome": chrome,
            "theme": theme,
        }));
    }
}

/// What the chrome shows, reduced to one line: a publish that moves none of
/// it costs a comparison rather than a menu build.
fn chrome_stamp(studio: &Studio, app: &App) -> String {
    use crate::ui::PaneKind;

    let (undo, redo) = studio
        .session
        .as_ref()
        .map_or((false, false), |session| {
            (session.can_undo(), session.can_redo())
        });
    let playhead = f64::from(studio.playhead);
    let straddled = studio.timeline().clips.iter().any(|clip| {
        clip.start + f64::from(crate::studio::MIN_DURATION) < playhead
            && playhead < clip.start + clip.duration - f64::from(crate::studio::MIN_DURATION)
    });
    let docked = [
        PaneKind::Media,
        PaneKind::Preview,
        PaneKind::Inspector,
        PaneKind::Keyframes,
        PaneKind::Timeline,
    ]
    .iter()
    .map(|kind| u8::from(studio.dock.contains(*kind)))
    .fold(0u8, |bits, on| (bits << 1) | on);
    let theme = app.global::<Theme>();
    format!(
        "{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}",
        studio.on_start,
        studio.meters.phone,
        studio.project_name,
        app.get_project_status(),
        studio.selection.len(),
        undo,
        redo,
        straddled,
        studio.lanes.snap,
        studio.prefs.magnetic(),
        studio.timeline().linkage,
        studio.media.sort,
        studio.timeline().clips.len(),
        studio.lanes.pan_mode,
        studio.prefs.preview_axis,
        docked,
        theme.get_dark(),
        theme.get_accent_choice(),
        theme.get_ui_scale(),
        studio.export.open
            || studio.settings.open
            || studio.info.open
            || studio.project_sheet.open
            || studio.relink.open
            || studio.confirm.is_some(),
    )
}

fn chrome_json(studio: &Studio, app: &App) -> Value {
    // The status the strip always showed: English when it is the editor's
    // own "unsaved changes", the locale's word once it is saved.
    let status = match app.get_project_status().to_string().as_str() {
        "saved" => t("common.saved"),
        other => other.to_owned(),
    };
    // A Slint sheet is up. The bar stays where it is - hiding it would leave
    // its reserved strip empty - but it stops taking clicks: a menu over a
    // modal sheet would act on what the sheet covers.
    let blocked = studio.export.open
        || studio.settings.open
        || studio.info.open
        || studio.project_sheet.open
        || studio.relink.open
        || studio.confirm.is_some();
    let mut texts = serde_json::Map::new();
    for (key, locale) in [
        ("file", "titleBar.file"),
        ("edit", "titleBar.edit"),
        ("view", "titleBar.view"),
        ("export", "common.export"),
        ("settings", "common.settings"),
        ("addPane", "paneSwitcher.addAPanel"),
        ("saved", "common.saved"),
    ] {
        texts.insert(key.to_owned(), Value::String(t(locale)));
    }
    json!({
        "visible": !studio.on_start && !studio.meters.phone,
        "name": studio.project_name.as_str(),
        "status": status,
        "blocked": blocked,
        "menus": menus_json(studio),
        "panes": panes_json(studio),
        "texts": texts,
    })
}

fn menus_json(studio: &Studio) -> Vec<Value> {
    let labels = [
        ("file", t("titleBar.file")),
        ("edit", t("titleBar.edit")),
        ("view", t("titleBar.view")),
    ];
    labels
        .iter()
        .enumerate()
        .map(|(index, (id, label))| {
            let mut rows = studio.menu_rows(index as i32);
            // The store build leaves text-to-speech out of File; the sheet
            // and its engine stay, but nothing on screen offers it.
            if !crate::SPEECH_UI {
                rows.retain(|row| row.id != "speech");
            }
            // Close Window is the desktop's own verb. A tablet has no window
            // to close and the system owns quitting the app; Close Project is
            // the project-level exit and keeps its row. (Not carried, M2-b.)
            rows.retain(|row| row.id != "close-window");
            let items: Vec<Value> = rows
                .iter()
                .map(|row| {
                    if matches!(row.kind, crate::ui::MenuRow::Separator) {
                        json!({ "kind": "separator" })
                    } else {
                        json!({
                            "kind": "action",
                            "id": row.id.to_string(),
                            "label": row.label.to_string(),
                            "shortcut": row.shortcut.to_string(),
                            "enabled": row.enabled,
                            "checked": row.checked,
                            "checkable": row.checkable,
                            "danger": row.danger,
                        })
                    }
                })
                .collect();
            json!({ "id": id, "label": label, "items": items })
        })
        .collect()
}

fn panes_json(studio: &Studio) -> Vec<Value> {
    use crate::ui::PaneKind;

    let rows = [
        ("media", PaneKind::Media, t("paneSwitcher.library")),
        ("preview", PaneKind::Preview, t("common.preview")),
        ("inspector", PaneKind::Inspector, t("paneSwitcher.inspector")),
        ("keyframes", PaneKind::Keyframes, t("common.keyframes")),
        ("timeline", PaneKind::Timeline, t("paneSwitcher.timeline")),
    ];
    rows.iter()
        .map(|(id, kind, label)| {
            json!({
                "id": id,
                "label": label,
                "current": studio.dock.contains(*kind),
            })
        })
        .collect()
}

fn open_json(app: &App) -> Value {    match view() {
        Some(View::Settings(tab)) => json!({
            "type": "shell.open",
            "schemaVersion": SCHEMA_VERSION,
            "seq": SEQ.fetch_add(1, Ordering::Relaxed),
            "overlay": "settings",
            "settings": settings_json(app),
            "theme": theme_json(app),
            "tab": tab,
        }),
        Some(View::Info(page)) => json!({
            "type": "shell.open",
            "schemaVersion": SCHEMA_VERSION,
            "seq": SEQ.fetch_add(1, Ordering::Relaxed),
            "overlay": if page == crate::panes::info::FEEDBACK { "report" } else { "docs" },
            "info": info_json(app),
            "theme": theme_json(app),
        }),
        None => json!({ "type": "shell.close", "schemaVersion": SCHEMA_VERSION }),
    }
}

fn snapshot_json(app: &App) -> Value {
    match view() {
        Some(View::Settings(_)) => json!({
            "type": "shell.snapshot",
            "schemaVersion": SCHEMA_VERSION,
            "settings": settings_json(app),
            "theme": theme_json(app),
        }),
        Some(View::Info(_)) => json!({
            "type": "shell.snapshot",
            "schemaVersion": SCHEMA_VERSION,
            "info": info_json(app),
            "theme": theme_json(app),
        }),
        None => json!({ "type": "shell.close", "schemaVersion": SCHEMA_VERSION }),
    }
}

// ── the snapshots ──────────────────────────────────────────────────────

fn hex(colour: slint::Color) -> String {
    format!("#{:02x}{:02x}{:02x}", colour.red(), colour.green(), colour.blue())
}

/// ArkUI's `#AARRGGBB`, so a translucent token keeps its alpha.
fn argb(colour: slint::Color) -> String {
    format!(
        "#{:02x}{:02x}{:02x}{:02x}",
        colour.alpha(),
        colour.red(),
        colour.green(),
        colour.blue()
    )
}

/// `#rrggbb`, or `#rrggbbaa` when the colour has an alpha worth keeping:
/// the spelling [`parse_colour`] reads back, for the new-project form's
/// background swatch.
fn hex_rgba(colour: slint::Color) -> String {
    if colour.alpha() == 255 {
        hex(colour)
    } else {
        format!(
            "#{:02x}{:02x}{:02x}{:02x}",
            colour.red(),
            colour.green(),
            colour.blue(),
            colour.alpha()
        )
    }
}

/// The six accents, in the order `Theme.accent-names` lists them, for the
/// palette that is on. Kept here rather than parsed from the `.slint` files at
/// run time: the overlay draws dots, and a dot has to be the exact colour the
/// editor will wear, not an approximation of it.
fn accent_palette(dark: bool) -> Vec<String> {
    let colours: [&str; 6] = if dark {
        ["cbf53f", "5fb8ff", "b394ff", "ff6fa3", "ffb340", "3fdcc4"]
    } else {
        ["4d7c0f", "1f66d1", "7239e6", "cf2468", "b4530a", "0f7a6e"]
    };
    colours.iter().map(|c| format!("#{c}")).collect()
}

fn theme_json(app: &App) -> Value {
    let theme = app.global::<Theme>();
    let dark = theme.get_dark();
    json!({
        "dark": dark,
        "palette": accent_palette(dark),
        "playheadDefault": hex(theme.get_playhead_default()),
        "accentIsCustom": theme.get_accent_is_custom(),
        "accentCustom": hex(theme.get_accent_custom()),
        "playheadIsCustom": theme.get_playhead_is_custom(),
        "playheadCustom": hex(theme.get_playhead_custom()),
        "accent": hex(theme.get_accent()),
        "accentSoft": argb(theme.get_accent_soft()),
        "onAccent": hex(theme.get_on_accent()),
        "window": argb(theme.get_window()),
        // The editor's own ground under the strip; the native bar wears it
        // so the Slint window it covers reads as one room.
        "page": argb(theme.get_page()),
        "card": argb(theme.get_card()),
        "cardHover": argb(theme.get_card_hover()),
        "field": argb(theme.get_field()),
        "fieldHover": argb(theme.get_field_hover()),
        "fg": argb(theme.get_fg()),
        "fgMuted": argb(theme.get_fg_muted()),
        "fgDim": argb(theme.get_fg_dim()),
        "line": argb(theme.get_line()),
        "lineStrong": argb(theme.get_line_strong()),
        "scrim": argb(theme.get_scrim()),
        "accentChoice": theme.get_accent_choice(),
        "playheadChoice": theme.get_playhead_choice(),
        "playhead": hex(theme.get_playhead()),
        "uiScale": theme.get_ui_scale(),
        "launchPage": argb(theme.get_launch_page()),
        "launchPanel": argb(theme.get_launch_panel()),
        "launchWell": argb(theme.get_launch_well()),
        "launchField": argb(theme.get_launch_field()),
        "launchRaised": argb(theme.get_launch_raised()),
        "danger": hex(theme.get_danger()),
        "dangerSoft": argb(theme.get_danger_soft()),
    })
}

fn strings(model: slint::ModelRc<slint::SharedString>) -> Vec<String> {
    (0..model.row_count())
        .filter_map(|index| model.row_data(index))
        .map(|row| row.to_string())
        .collect()
}

fn model_json(model: &ModelData) -> Value {
    json!({
        "id": model.id.to_string(),
        "name": model.name.to_string(),
        "note": model.note.to_string(),
        "size": model.size.to_string(),
        "accuracy": model.accuracy,
        "installed": model.installed,
        "active": model.active,
        "downloading": model.downloading,
        "progress": model.progress,
        "transferred": model.transferred.to_string(),
        "eta": model.eta.to_string(),
        "problem": model.problem.to_string(),
        "manual": model.manual,
        "file": model.file.to_string(),
    })
}

fn models_json(model: slint::ModelRc<ModelData>) -> Vec<Value> {
    (0..model.row_count())
        .filter_map(|index| model.row_data(index))
        .map(|row| model_json(&row))
        .collect()
}

fn shortcuts_json(model: slint::ModelRc<ShortcutData>) -> Vec<Value> {
    (0..model.row_count())
        .filter_map(|index| model.row_data(index))
        .map(|row| {
            json!({
                "id": row.id.to_string(),
                "label": row.label.to_string(),
                "keys": row.keys.to_string(),
                "custom": row.custom,
            })
        })
        .collect()
}

fn facts_json(model: slint::ModelRc<SystemFactData>) -> Vec<Value> {
    (0..model.row_count())
        .filter_map(|index| model.row_data(index))
        .map(|row| json!({ "label": row.label.to_string(), "value": row.value.to_string() }))
        .collect()
}

fn pages() -> Vec<(&'static str, i32, String, bool)> {
    let mut pages = vec![
        ("general", 0, t("settings.general"), true),
        ("appearance", 1, t("settings.appearance"), true),
        ("shortcuts", SHORTCUTS_PAGE, t("settings.shortcuts"), true),
        ("transcriber", 2, t("common.transcriber"), true),
    ];
    if crate::SPEECH_UI {
        pages.push(("speech", 3, t("common.speech"), true));
    }
    pages.push(("automation", 4, t("settings.automation"), true));
    pages.push(("version", 6, t("settings.version"), true));
    pages.push(("about", 5, t("settings.about"), true));
    pages
}

fn settings_json(app: &App) -> Value {
    let data = app.get_settings();
    let language_options = strings(app.get_languages());
    let log_levels: Vec<String> = ["settings.logErrors", "settings.logWarnings", "settings.logNormal", "settings.logDebug", "settings.logEverything"]
        .iter()
        .map(|key| t(key))
        .collect();
    let mut scales = vec![t("settings.scaleSystem")];
    scales.extend(
        ["100%", "110%", "125%", "150%", "175%", "200%"]
            .iter()
            .map(|percent| (*percent).to_owned()),
    );
    let accent_names = strings(app.global::<Theme>().get_accent_names());
    let accent_labels: Vec<String> = ["settings.lime", "settings.sky", "settings.rose", "settings.amber", "settings.violet", "settings.teal"]
        .iter()
        .map(|key| t(key))
        .collect();

    let mut general = vec![
        json!({
            "kind": "select",
            "id": "language",
            "title": t("settings.language"),
            "value": data.language,
            "options": language_options,
            "enabled": true,
        }),
        json!({
            "kind": "select",
            "id": "logLevel",
            "title": t("settings.logLevel"),
            "hint": t("settings.logLevelHint"),
            "value": data.log_level,
            "options": log_levels,
            "enabled": true,
        }),
        json!({
            "kind": "note",
            "id": "downloads",
            "title": t("settings.downloads"),
            "body": t("settings.modelsNotProvided"),
        }),
        json!({
            "kind": "switch",
            "id": "magnetic",
            "title": t("common.magneticTimeline"),
            "hint": t("settings.deletingClipPullsWhat"),
            "on": data.magnetic,
            "enabled": true,
        }),
        json!({
            "kind": "switch",
            "id": "playheadStops",
            "title": t("settings.playhead"),
            "hint": t("settings.offClickRulerPast"),
            "on": data.playhead_stops,
            "enabled": true,
        }),
        json!({
            "kind": "switch",
            "id": "proxies",
            "title": t("settings.proxies"),
            "hint": t("settings.proxiesHint"),
            "on": data.proxies,
            "enabled": true,
        }),
        json!({
            "kind": "switch",
            "id": "rememberLayout",
            "title": t("settings.rememberLayout"),
            "hint": t("settings.rememberLayoutHint"),
            "on": data.remember_layout,
            "enabled": data.layout_switchable,
        }),
        json!({
            "kind": "switch",
            "id": "gpu",
            "title": t("settings.gpu"),
            "hint": t("settings.gpuHint"),
            "on": data.gpu,
            "enabled": data.gpu_switchable,
        }),
    ];
    if !data.disk.is_empty() {
        general.push(json!({ "kind": "footnote", "text": data.disk.to_string() }));
    }

    let theme = app.global::<Theme>();
    let accent_colours = accent_palette(theme.get_dark());
    let mut playhead_colours = accent_colours.clone();
    playhead_colours[0] = hex(theme.get_playhead_default());
    let appearance = vec![
        json!({
            "kind": "select",
            "id": "scale",
            "title": t("settings.scale"),
            "hint": t("settings.scaleHint"),
            "value": theme.get_ui_scale(),
            "options": scales,
            "enabled": true,
        }),
        json!({
            "kind": "segmented",
            "id": "theme",
            "title": t("settings.theme"),
            "value": if app.global::<Theme>().get_dark() { 1 } else { 0 },
            "options": [t("settings.light"), t("settings.dark")],
        }),
        json!({
            "kind": "swatches",
            "id": "accent",
            "title": t("settings.accent"),
            "choice": theme.get_accent_choice(),
            "names": accent_labels,
            "keys": accent_names,
            "colors": accent_colours,
            "custom": hex(theme.get_accent_custom()),
            "customSet": theme.get_accent_is_custom(),
        }),
        json!({
            "kind": "swatches",
            "id": "playheadColor",
            "title": t("settings.playhead"),
            "hint": t("settings.lineAcrossLanesMarks"),
            "choice": theme.get_playhead_choice(),
            "names": accent_labels,
            "keys": accent_names,
            "colors": playhead_colours,
            "custom": hex(theme.get_playhead_custom()),
            "customSet": theme.get_playhead_is_custom(),
        }),
    ];

    let versions = strings(app.get_versions());
    let version_details = strings(app.get_version_details());

    json!({
        "schemaVersion": SCHEMA_VERSION,
        "pages": pages().into_iter().map(|(id, page, label, native)| json!({
            "id": id,
            "page": page,
            "label": label,
            "native": native,
        })).collect::<Vec<_>>(),
        "tab": data.tab,
        "general": general,
        "appearance": appearance,
        "versionPage": {
            "version": data.version.to_string(),
            "status": data.update_status.to_string(),
            "checking": data.checking,
            "versions": versions,
            "details": version_details,
            "choice": data.version_choice,
            "installing": data.installing,
            "progress": data.install_progress,
            "transferred": data.install_transferred.to_string(),
            "canInstall": data.can_install,
            "note": data.install_note.to_string(),
        },
        "about": {
            "version": data.version.to_string(),
            "facts": facts_json(app.get_system_facts()),
            "report": app.get_system_report().to_string(),
            "sharesLog": data.shares_log,
        },
        "server": {
            "enabled": data.server_enabled,
            "host": data.server_host.to_string(),
            "port": data.server_port,
            "token": data.server_token.to_string(),
            "status": data.server_status.to_string(),
            "state": data.server_state,
            "local": data.server_local,
        },
        "download": {
            "source": data.download_source,
            "base": data.download_base.to_string(),
        },
        "models": {
            "transcribers": models_json(app.get_transcribers()),
            "voices": models_json(app.get_voices()),
            "disk": data.disk.to_string(),
        },
        "shortcuts": shortcuts_json(data.shortcuts.clone()),
        "capturing": data.capturing.to_string(),
        "texts": settings_texts(&data.version),
    })
}

/// The settings page's words. Kept out of `settings_json`: one more level of
/// nesting here is what tipped `json!` over the macro recursion limit (r157).
fn settings_texts(version: &str) -> Value {
    json!({
        "title": t("common.settings"),
        "docs": t("info.docs"),
        "report": t("info.feedback"),
        "copy": t("common.copy"),
        "copied": t("modal.copied"),
        "openInBrowser": t("info.openInBrowser"),
        "checkUpdates": t("settings.checkForUpdates"),
        "checking": t("settings.checkingForUpdates"),
        "install": t("settings.install"),
        "cancel": t("common.cancel"),
        "copySystemInformation": t("settings.copySystemInformation"),
        "shareTheLog": t("settings.shareTheLog"),
        "systemInformation": t("settings.systemInformation"),
        "openLegacy": t("settings.openLegacy"),
        "noReleasesYet": t("settings.noReleasesYet"),
        "switchNote": t("settings.switchVersionNote"),
        "chapter": t("info.chapter"),
        "versionOf": tf("info.version", &[&version]),
        "delete": t("common.delete"),
        "custom": t("common.custom"),
        "none": t("common.none"),
        "importModel": t("settings.importModel"),
        "modelImportHint": t("settings.modelImportHint"),
        "modelUrlPlaceholder": t("settings.modelUrlPlaceholder"),
        "downloadFromUrl": t("settings.modelDownloadFromUrl"),
        "chooseFile": t("settings.chooseFile"),
        "inUse": t("settings.inUse"),
        "models": t("settings.models"),
        "modelsNotProvided": t("settings.modelsNotProvided"),
        "voices": t("settings.voices"),
        "runsLocally": t("settings.runsLocally"),
        "scriptsAndApps": t("settings.scriptsAndApps"),
        "servesApi": t("settings.servesPerlumeCutApiWhile"),
        "agentsConnectWithMcp": t("settings.agentsConnectWithMcp"),
        "address": t("settings.address"),
        "addressHint": t("settings.addressHint"),
        "exposedAddressWarning": t("settings.exposedAddressWarning"),
        "thisComputerOnly": t("settings.thisComputerOnly"),
        "token": t("settings.token"),
        "whatConnectionMustPresent": t("settings.whatConnectionMustPresent"),
        "showTheToken": t("settings.showTheToken"),
        "hideTheToken": t("settings.hideTheToken"),
        "copyTheToken": t("settings.copyTheToken"),
        "newToken": t("settings.newToken"),
        "shortcutsHint": t("shortcuts.hint"),
        "press": t("shortcuts.press"),
        "resetAll": t("shortcuts.resetAll"),
        "resetShortcut": t("shortcuts.reset"),
        "back": t("common.back"),
        "unbound": t("shortcuts.unboundNow"),
        "reserved": t("shortcuts.reserved"),
    })
}

fn info_json(app: &App) -> Value {
    let data = app.get_info();
    let chapters: Vec<String> = strings(data.chapters.clone());
    let sections: Vec<Value> = (0..data.sections.row_count())
        .filter_map(|index| data.sections.row_data(index))
        .map(|row| json!({ "title": row.title.to_string(), "body": row.body.to_string() }))
        .collect();
    json!({
        "schemaVersion": SCHEMA_VERSION,
        "page": data.page,
        "title": if data.page == crate::panes::info::FEEDBACK { t("info.feedback") } else { data.title.to_string() },
        "chapters": chapters,
        "chapter": data.chapter,
        "sections": sections,
        "repo": data.repo.to_string(),
        "email": data.email.to_string(),
        "version": data.version.to_string(),
        "texts": {
            "chapter": t("info.chapter"),
            "repository": t("info.repository"),
            "email": t("info.email"),
            "feedbackIntro": t("info.feedbackIntro"),
            "feedbackNote": tf("info.feedbackNote", &[&data.version]),
            "openInBrowser": t("info.openInBrowser"),
            "copy": t("common.copy"),
            "copied": t("modal.copied"),
            "docs": t("info.docs"),
            "report": t("info.feedback"),
            "versionOf": tf("info.version", &[&data.version]),
        },
    })
}

// ── choices coming back from ArkTS ─────────────────────────────────────

/// Applies one action from the native overlay. Posted to the Slint thread;
/// the publish that follows carries the fresh snapshot back.
pub fn dispatch(action: String, payload: String) -> String {
    if !active() {
        return "shell off".to_owned();
    }
    let posted = action.clone();
    host::on_ui(move |studio, app, _models| {
        apply(studio, app, &action, &payload);
    });
    log::info!("shell: action {posted}");
    "queued".to_owned()
}

/// Posts an open from the ArkTS side (the HUD's test buttons), so the same
/// path as a Slint entry is exercised without a mouse.
pub fn open_from_shell(kind: &str, page: i32) -> String {
    if !active() {
        return "shell off".to_owned();
    }
    let kind = kind.to_owned();
    host::on_ui(move |studio, _app, _models| match kind.as_str() {
        "settings" => {
            studio.handle(Msg::Settings(SettingsMsg::Open));
            studio.handle(Msg::Settings(SettingsMsg::PageChanged(page)));
        }
        "docs" => studio.handle(Msg::Info(InfoMsg::Open(DOCS))),
        "report" => studio.handle(Msg::Info(InfoMsg::Open(crate::panes::info::FEEDBACK))),
        other => log::warn!("shell: unknown overlay {other}"),
    });
    "queued".to_owned()
}

/// One physical key, while a Shortcuts row is listening. `text` is what
/// the platform's own key table makes the code: the same text Slint's
/// key-pressed would have carried. The chord is made and bound here, in the
/// same order as the editor's capture (`lib.rs`), because the native overlay
/// swallows the key before Slint ever sees it.
pub fn capture_chord(text: String, shift: bool, alt: bool, control: bool, meta: bool) -> String {
    if !active() {
        return "shell off".to_owned();
    }
    host::on_ui(move |studio, app, _models| {
        if studio.settings.capturing.is_none() {
            return;
        }
        // A modifier on its own waits for the key it is holding out for.
        let Some(chord) = keymap::chord(&text, shift, alt, control, meta) else {
            return;
        };
        if chord == "escape" {
            studio.settings.capturing = None;
            return;
        }
        if keymap::reserved(&chord) {
            studio.notify(&t("shortcuts.reserved"), true);
            return;
        }
        let Some(id) = studio.settings.capturing.clone() else {
            return;
        };
        studio.settings.capturing = None;
        let lost = keymap::bind(&mut studio.prefs, &id, &chord);
        studio.prefs.save(&studio.host.dirs);
        match lost {
            Some(lost) => {
                log::info!("shell: Shortcuts {id} {chord} · taken from {lost}");
                studio.notify(&tf("shortcuts.unboundNow", &[&keymap::name(lost)]), false);
            }
            None => log::info!("shell: Shortcuts {id} {chord}"),
        }
    });
    "queued".to_owned()
}

fn number(value: &Value, fallback: i32) -> i32 {
    value.as_i64().map(|n| n as i32).unwrap_or(fallback)
}

fn boolean(value: &Value, fallback: bool) -> bool {
    value.as_bool().unwrap_or(fallback)
}

fn text(value: &Value) -> String {
    value.as_str().unwrap_or_default().to_owned()
}

fn apply(studio: &mut Studio, app: &App, action: &str, payload: &str) {
    let value: Value = serde_json::from_str(payload).unwrap_or(Value::Null);
    match action {
        // ── the native home ────────────────────────────────────────────
        "home.settings" => studio.handle(Msg::Settings(SettingsMsg::Open)),
        "home.open" => studio.handle(Msg::Start(StartMsg::Open)),
        "home.compose" => studio.handle(Msg::Start(StartMsg::Compose)),
        "home.dismiss" => studio.handle(Msg::Start(StartMsg::Dismiss)),
        "home.create" => studio.handle(Msg::Start(StartMsg::Create)),
        "home.browse" => studio.handle(Msg::Start(StartMsg::Browse)),
        "home.dismissError" => studio.handle(Msg::Start(StartMsg::DismissError)),
        "home.importCapcut" => studio.handle(Msg::Start(StartMsg::ImportCapcut)),
        "home.openRecent" => studio.handle(Msg::Start(StartMsg::OpenRecent(text(&value)))),
        "home.forgetRecent" => studio.handle(Msg::Start(StartMsg::ForgetRecent(text(&value)))),
        "home.revealRecent" => studio.handle(Msg::Start(StartMsg::RevealRecent(text(&value)))),
        "home.search" => studio.handle(Msg::Start(StartMsg::SearchEdited(text(&value)))),
        "home.sort" => studio.handle(Msg::Start(StartMsg::Sort(number(&value, 0)))),
        "home.name" => studio.handle(Msg::Start(StartMsg::NameEdited(text(&value)))),
        "home.location" => studio.handle(Msg::Start(StartMsg::LocationEdited(text(&value)))),
        "home.aspect" => studio.handle(Msg::Start(StartMsg::AspectChanged(number(&value, 0)))),
        "home.size" => studio.handle(Msg::Start(StartMsg::SizeChanged(number(&value, 0)))),
        "home.rate" => studio.handle(Msg::Start(StartMsg::RateChanged(number(&value, 0)))),
        "home.customWidth" => {
            let width = value.as_f64().unwrap_or_default() as f32;
            studio.handle(Msg::Start(StartMsg::CustomWidth(width)));
        }
        "home.customHeight" => {
            let height = value.as_f64().unwrap_or_default() as f32;
            studio.handle(Msg::Start(StartMsg::CustomHeight(height)));
        }
        "home.customFps" => {
            let fps = value.as_f64().unwrap_or_default() as f32;
            studio.handle(Msg::Start(StartMsg::CustomFps(fps)));
        }
        "home.canvas" => {
            if let Some(colour) = parse_colour(&text(&value)) {
                studio.handle(Msg::Start(StartMsg::CanvasChanged([
                    colour.red(),
                    colour.green(),
                    colour.blue(),
                    colour.alpha(),
                ])));
            }
        }
        "home.link" => studio.handle(Msg::Start(StartMsg::Link(text(&value)))),

        // ── the native editor chrome ───────────────────────────────────
        "chrome.menu" => {
            let id = text(&value);
            studio.menu_action(&id);
        }
        "chrome.settings" => studio.handle(Msg::Settings(SettingsMsg::Open)),
        "chrome.export" => studio.handle(Msg::Export(ExportMsg::Open)),
        "chrome.addPane" => {
            use crate::ui::PaneKind;
            let kind = match text(&value).as_str() {
                "media" => Some(PaneKind::Media),
                "preview" => Some(PaneKind::Preview),
                "inspector" => Some(PaneKind::Inspector),
                "keyframes" => Some(PaneKind::Keyframes),
                "timeline" => Some(PaneKind::Timeline),
                other => {
                    log::warn!("shell: unknown pane {other}");
                    None
                }
            };
            if let Some(kind) = kind {
                crate::add_pane(studio, kind);
            }
        }
        "settings.close" => studio.handle(Msg::Settings(SettingsMsg::Close)),
        "settings.page" => studio.handle(Msg::Settings(SettingsMsg::PageChanged(number(&value, 0)))),

        "settings.language" => {
            studio.handle(Msg::Settings(SettingsMsg::LanguageChanged(number(&value, 0))))
        }
        "settings.logLevel" => {
            studio.handle(Msg::Settings(SettingsMsg::LogLevelChanged(number(&value, 0))))
        }
        "settings.magnetic" => {
            studio.handle(Msg::Settings(SettingsMsg::MagneticChanged(boolean(&value, false))))
        }
        "settings.playheadStops" => {
            studio.handle(Msg::Settings(SettingsMsg::PlayheadStopsChanged(boolean(&value, false))))
        }
        "settings.proxies" => {
            studio.handle(Msg::Settings(SettingsMsg::ProxiesChanged(boolean(&value, false))))
        }
        "settings.rememberLayout" => {
            studio.handle(Msg::Settings(SettingsMsg::RememberLayoutChanged(boolean(&value, false))))
        }
        "settings.gpu" => studio.handle(Msg::Settings(SettingsMsg::GpuChanged(boolean(&value, false)))),

        "settings.theme" => {
            let dark = number(&value, 0) == 1;
            app.global::<Theme>().set_dark(dark);
            studio.prefs.dark = Some(dark);
            studio.prefs.save(&studio.host.dirs);
            log::info!("shell: Theme {}", if dark { "Dark" } else { "Light" });
        }
        "settings.accent" => {
            let index = number(&value, 0);
            let theme = app.global::<Theme>();
            let names = strings(theme.get_accent_names());
            if let Some(name) = names.get(index.max(0) as usize) {
                theme.set_accent_choice(index);
                studio.prefs.accent = Some(crate::prefs::Preferences::accent_id(name));
                studio.prefs.save(&studio.host.dirs);
                log::info!("shell: Accent {name}");
            }
        }
        "settings.accentCustom" => {
            if let Some(colour) = crate::format::parse_colour(&text(&value)) {
                let theme = app.global::<Theme>();
                // A colour picked by hand is past the six named ones: the
                // choice index is what `accent-is-custom` reads (theme.slint),
                // so it has to move as well as the colour.
                let count = strings(theme.get_accent_names()).len() as i32;
                theme.set_accent_custom(colour);
                theme.set_accent_choice(count);
                studio.prefs.accent = Some(crate::format::hex_of(colour));
                studio.prefs.save(&studio.host.dirs);
                log::info!("shell: Accent custom");
            }
        }
        "settings.playhead" => {
            let index = number(&value, 0);
            let theme = app.global::<Theme>();
            let names = strings(theme.get_accent_names());
            if let Some(name) = names.get(index.max(0) as usize) {
                theme.set_playhead_choice(index);
                studio.prefs.playhead = if index == 0 {
                    None
                } else {
                    Some(crate::prefs::Preferences::accent_id(name))
                };
                studio.prefs.save(&studio.host.dirs);
            }
        }
        "settings.playheadCustom" => {
            if let Some(colour) = crate::format::parse_colour(&text(&value)) {
                let theme = app.global::<Theme>();
                let count = strings(theme.get_accent_names()).len() as i32;
                theme.set_playhead_custom(colour);
                theme.set_playhead_choice(count);
                studio.prefs.playhead = Some(crate::format::hex_of(colour));
                studio.prefs.save(&studio.host.dirs);
                log::info!("shell: Playhead custom");
            }
        }
        "settings.scale" => {
            let index = number(&value, 0);
            let percent = crate::prefs::Preferences::scale_at(index.max(0) as usize);
            studio.prefs.ui_scale = percent;
            studio.prefs.save(&studio.host.dirs);
            app.global::<Theme>().set_ui_scale(index);
            crate::platform::set_ui_scale(percent);
            crate::platform::apply_ui_scale(app.window());
            log::info!("shell: Scale {index}");
        }
        "settings.checkUpdates" => studio.handle(Msg::Settings(SettingsMsg::CheckUpdates)),
        "settings.versionChosen" => {
            studio.handle(Msg::Settings(SettingsMsg::VersionChosen(number(&value, 0))))
        }
        "settings.install" => studio.handle(Msg::Settings(SettingsMsg::InstallVersion)),
        "settings.installCancel" => studio.handle(Msg::Settings(SettingsMsg::InstallCancel)),
        "settings.showLog" => studio.handle(Msg::Settings(SettingsMsg::ShowLog)),

        // The Shortcuts page: a row asks for the next key, a row goes back
        // to the chord it ships on, or every row does.
        "settings.shortcutCapture" => studio.handle(Msg::Settings(SettingsMsg::ShortcutCapture(
            text(&value),
        ))),
        "settings.shortcutReset" => {
            studio.handle(Msg::Settings(SettingsMsg::ShortcutReset(text(&value))))
        }
        "settings.shortcutResetAll" => studio.handle(Msg::Settings(SettingsMsg::ShortcutResetAll)),

        // The model pages: activating an installed model, bringing an absent
        // one in from an address or a file, cancelling, removing.
        "settings.modelActivated" => {
            studio.handle(Msg::Settings(SettingsMsg::ModelActivated(text(&value))))
        }
        "settings.modelDownload" => {
            studio.handle(Msg::Settings(SettingsMsg::ModelDownload(text(&value))))
        }
        "settings.modelImported" => {
            let id = text(value.get("id").unwrap_or(&Value::Null));
            let url = text(value.get("url").unwrap_or(&Value::Null));
            studio.handle(Msg::Settings(SettingsMsg::ModelImported { id, url }));
        }
        "settings.modelCancel" => {
            studio.handle(Msg::Settings(SettingsMsg::ModelCancel(text(&value))))
        }
        "settings.modelRemove" => {
            studio.handle(Msg::Settings(SettingsMsg::ModelRemove(text(&value))))
        }
        "settings.modelOpenLink" => {
            studio.handle(Msg::Settings(SettingsMsg::ModelOpenLink(text(&value))))
        }
        "settings.modelChooseFile" => {
            studio.handle(Msg::Settings(SettingsMsg::ModelChooseFile(text(&value))))
        }

        // The Automation page: the server switch, the address, the token.
        "settings.serverEnabled" => studio.handle(Msg::Settings(
            SettingsMsg::ServerEnabledChanged(boolean(&value, false)),
        )),
        "settings.serverHost" => {
            studio.handle(Msg::Settings(SettingsMsg::ServerHostEdited(text(&value))))
        }
        "settings.serverPort" => {
            studio.handle(Msg::Settings(SettingsMsg::ServerPortEdited(number(&value, 0))))
        }
        "settings.serverToken" => {
            studio.handle(Msg::Settings(SettingsMsg::ServerTokenEdited(text(&value))))
        }
        "settings.serverTokenGenerated" => {
            studio.handle(Msg::Settings(SettingsMsg::ServerTokenGenerated))
        }

        "settings.openLegacy" => {
            // The page not migrated yet: the native overlay steps aside and
            // Slint's own sheet opens on the same page.
            set_view(None);
            set_pending(Pending::Close);
            studio.settings.open = true;
            studio.settings.tab = number(&value, 0);
            studio.handle(Msg::Settings(SettingsMsg::PageChanged(number(&value, 0))));
        }

        "info.chapter" => studio.handle(Msg::Info(InfoMsg::Chapter(number(&value, 0)))),
        "info.close" => studio.handle(Msg::Info(InfoMsg::Close)),
        "info.openLink" => {
            let url = text(&value);
            if let Err(error) = crate::platform::open_link(&url) {
                studio.notify(&error, true);
            }
        }

        "shell.none" => {}
        other => log::warn!("shell: unknown action {other}"),
    }
}
