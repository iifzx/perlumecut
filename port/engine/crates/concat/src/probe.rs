// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah and Concat contributors

//! Device probes.
//!
//! Values the studio holds that the platform backend cannot see, but that a
//! device test needs to tell "the chord never ran" from "it ran and changed
//! nothing visible": how many clips a copy held, whether a paste ran, and
//! what the timeline's scale became after a zoom. Written on the editing
//! path, read by `concat-ohos`'s `uiStats` line; relaxed atomics only, and
//! no allocation on the hot path.

use std::sync::Mutex;
use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering};

/// A scale that has never been set; `f32` bits that no zoom can produce.
const NEVER: u32 = u32::MAX;

static COPY_CALLS: AtomicUsize = AtomicUsize::new(0);
static CLIPBOARD_LEN: AtomicUsize = AtomicUsize::new(0);
static PASTE_CALLS: AtomicUsize = AtomicUsize::new(0);
static PASTED_CLIPS: AtomicUsize = AtomicUsize::new(0);
static ZOOM_CALLS: AtomicUsize = AtomicUsize::new(0);
static SECONDS_PER_PIXEL: AtomicU32 = AtomicU32::new(NEVER);
static CHORD_CALLS: AtomicUsize = AtomicUsize::new(0);
static DISPATCH_CALLS: AtomicUsize = AtomicUsize::new(0);
static BLUR_CALLS: AtomicUsize = AtomicUsize::new(0);
static FOCUS_TYPING: AtomicUsize = AtomicUsize::new(0);
static CLIP_COUNT: AtomicUsize = AtomicUsize::new(0);
static SELECTION_COUNT: AtomicUsize = AtomicUsize::new(0);
static MENU_CALLS: AtomicUsize = AtomicUsize::new(0);
static PICK_FOLDER_CALLS: AtomicUsize = AtomicUsize::new(0);
static PICK_RESULT_CALLS: AtomicUsize = AtomicUsize::new(0);
static PICK_CANCEL_CALLS: AtomicUsize = AtomicUsize::new(0);
static PICK_WAIT_MS: AtomicUsize = AtomicUsize::new(0);
static EXPORT_CALLS: AtomicUsize = AtomicUsize::new(0);
static EXPORT_DONE: AtomicUsize = AtomicUsize::new(0);
static EXPORT_FAILS: AtomicUsize = AtomicUsize::new(0);
/// The render's state as the shell reads it: 1 while a render runs, and the
/// frame it is on as a percentage (0–100). The shell shows the progress in a
/// notification while the app is in the background (r144).
static EXPORT_RUNNING: AtomicUsize = AtomicUsize::new(0);
static EXPORT_PROGRESS: AtomicUsize = AtomicUsize::new(0);
static LATE_OPEN_CALLS: AtomicUsize = AtomicUsize::new(0);
static LATE_OPEN_DONE: AtomicUsize = AtomicUsize::new(0);
static LATE_OPEN_FAILS: AtomicUsize = AtomicUsize::new(0);
static FILES_PICK_CALLS: AtomicUsize = AtomicUsize::new(0);
static FILES_RESULT_CALLS: AtomicUsize = AtomicUsize::new(0);
static LAST_FILES_COUNT: AtomicUsize = AtomicUsize::new(0);
static VOLUME_CALLS: AtomicUsize = AtomicUsize::new(0);
static VOLUME_GAIN: AtomicU32 = AtomicU32::new(NEVER);
static FADE_CALLS: AtomicUsize = AtomicUsize::new(0);
static FADE_SECONDS: AtomicU32 = AtomicU32::new(NEVER);
static LAST_PICK_PATH: Mutex<Option<String>> = Mutex::new(None);
static LAST_EXPORT_PATH: Mutex<Option<String>> = Mutex::new(None);
static LAST_CHORD: Mutex<Option<String>> = Mutex::new(None);
static LAST_MENU: Mutex<Option<String>> = Mutex::new(None);
static LAST_ACTION: Mutex<Option<String>> = Mutex::new(None);
static LAST_GATE: Mutex<Option<String>> = Mutex::new(None);
static FOCUS_BOX: Mutex<Option<String>> = Mutex::new(None);

/// A copy ran, holding `len` clips; zero when the selection held nothing.
pub fn note_copy(len: usize) {
    COPY_CALLS.fetch_add(1, Ordering::Relaxed);
    CLIPBOARD_LEN.store(len, Ordering::Relaxed);
}

/// A paste ran and created `created` clips; zero when nothing was held, or
/// when every held clip was refused a place.
pub fn note_paste(created: usize) {
    PASTE_CALLS.fetch_add(1, Ordering::Relaxed);
    PASTED_CLIPS.store(created, Ordering::Relaxed);
}

/// The timeline's scale after a zoom, in seconds per pixel.
pub fn note_zoom(seconds_per_pixel: f32) {
    ZOOM_CALLS.fetch_add(1, Ordering::Relaxed);
    SECONDS_PER_PIXEL.store(seconds_per_pixel.to_bits(), Ordering::Relaxed);
}

/// A key press reached the chord table, as the chord it made (`None` when
/// the press was no chord at all). Starts the press's record over, so the
/// action and the gate read back belong to this press and not the last.
pub fn note_chord(chord: Option<&str>) {
    CHORD_CALLS.fetch_add(1, Ordering::Relaxed);
    store(&LAST_CHORD, chord.unwrap_or("-"));
    store(&LAST_ACTION, "-");
    store(&LAST_GATE, "pending");
}

/// The action the chord resolved to, or `-` when it resolved to none.
pub fn note_action(action: Option<&str>) {
    store(&LAST_ACTION, action.unwrap_or("-"));
}

/// Where the press went: `unresolved`, `capture`, `start`, `typing`,
/// `sheet`, `dispatch`, or `no-chord`/`pending`.
pub fn note_gate(gate: &str) {
    store(&LAST_GATE, gate);
}

/// A press became a chord the editor dispatched.
pub fn note_dispatch() {
    DISPATCH_CALLS.fetch_add(1, Ordering::Relaxed);
}

/// The clips the timeline held and the clips selected, at the press.
pub fn note_selection(clips: usize, selection: usize) {
    CLIP_COUNT.store(clips, Ordering::Relaxed);
    SELECTION_COUNT.store(selection, Ordering::Relaxed);
}

/// The sound line on a clip was dragged: how many times the drag wrote a
/// gain, and the last gain it wrote. A drag that never reaches the studio
/// leaves both alone, which tells a hit-test miss from a write that landed
/// on unity.
pub fn note_volume(gain: f32) {
    VOLUME_CALLS.fetch_add(1, Ordering::Relaxed);
    VOLUME_GAIN.store(gain.to_bits(), Ordering::Relaxed);
}

/// A fade knob wrote `seconds`; counted like the volume line's.
pub fn note_fade(seconds: f32) {
    FADE_CALLS.fetch_add(1, Ordering::Relaxed);
    FADE_SECONDS.store(seconds.to_bits(), Ordering::Relaxed);
}

/// A press that asked the window to take the focus back from a field.
pub fn note_blur() {
    BLUR_CALLS.fetch_add(1, Ordering::Relaxed);
}

/// A window-level menu action arrived: a menu row, or a chord that the
/// window's own binding in `app.slint` took before `key-pressed` could see it.
/// `last-menu` says which; `chord-calls` staying flat next to this says the
/// key never reached the keymap's door.
pub fn note_menu(action: &str) {
    MENU_CALLS.fetch_add(1, Ordering::Relaxed);
    store(&LAST_MENU, action);
}

/// A folder pick was asked for. On this platform the hook is still a stub,
/// so a chord that resolves to "open project" ends here and shows nothing.
pub fn note_pick_folder() {
    PICK_FOLDER_CALLS.fetch_add(1, Ordering::Relaxed);
}

/// The platform picker answered with `path`, after `waited_ms`. An empty
/// path is a picker dismissed with nothing chosen: `pick_cancel_calls`
/// moves and `last_pick_path` stays as it was.
pub fn note_pick_result(path: &str, waited_ms: u64) {
    PICK_WAIT_MS.store(waited_ms.min(usize::MAX as u64) as usize, Ordering::Relaxed);
    if path.is_empty() {
        PICK_CANCEL_CALLS.fetch_add(1, Ordering::Relaxed);
        return;
    }
    PICK_RESULT_CALLS.fetch_add(1, Ordering::Relaxed);
    store(&LAST_PICK_PATH, path);
}

/// The export sheet began a render to `path`.
pub fn note_export_start(path: &str) {
    EXPORT_CALLS.fetch_add(1, Ordering::Relaxed);
    EXPORT_RUNNING.store(1, Ordering::Relaxed);
    EXPORT_PROGRESS.store(0, Ordering::Relaxed);
    store(&LAST_EXPORT_PATH, path);
}

/// The render's frame, as a fraction of the whole; read by the shell's
/// background task so its notification follows the work.
pub fn note_export_progress(fraction: f32) {
    let percent = (fraction.clamp(0.0, 1.0) * 100.0).round() as usize;
    EXPORT_PROGRESS.store(percent.min(100), Ordering::Relaxed);
}

/// The render ended: `ok` says whether a file was written, `path` is the
/// file it wrote (or was writing when it failed).
pub fn note_export_end(ok: bool, path: &str) {
    EXPORT_RUNNING.store(0, Ordering::Relaxed);
    if ok {
        EXPORT_DONE.fetch_add(1, Ordering::Relaxed);
        EXPORT_PROGRESS.store(100, Ordering::Relaxed);
    } else {
        EXPORT_FAILS.fetch_add(1, Ordering::Relaxed);
    }
    if !path.is_empty() {
        store(&LAST_EXPORT_PATH, path);
    }
}

/// The person stopped the render: no file, and no failure to report.
pub fn note_export_cancelled() {
    EXPORT_RUNNING.store(0, Ordering::Relaxed);
}

/// What held the focus when a key reached the chord callback: whether it was
/// a text input, and where that input sat in the window (logical pixels).
pub fn note_focus(typing: bool, box_text: &str) {
    FOCUS_TYPING.store(typing as usize, Ordering::Relaxed);
    store(&FOCUS_BOX, box_text);
}

/// A picker answered after the copy was done, asking the window to open
/// the project it imported (docs/70). The picker itself answered nothing,
/// so the official open flow has already ended by the time this arrives.
pub fn note_late_open() {
    LATE_OPEN_CALLS.fetch_add(1, Ordering::Relaxed);
}

/// The late open ran: `ok` says whether the folder opened as a project.
pub fn note_late_open_end(ok: bool) {
    if ok {
        LATE_OPEN_DONE.fetch_add(1, Ordering::Relaxed);
    } else {
        LATE_OPEN_FAILS.fetch_add(1, Ordering::Relaxed);
    }
}

/// The media picker was asked for files (Import in the media pane).
pub fn note_files_pick() {
    FILES_PICK_CALLS.fetch_add(1, Ordering::Relaxed);
}

/// The media picker answered with `count` sandbox paths.
pub fn note_files_result(count: usize) {
    FILES_RESULT_CALLS.fetch_add(1, Ordering::Relaxed);
    LAST_FILES_COUNT.store(count, Ordering::Relaxed);
}

fn store(slot: &Mutex<Option<String>>, value: &str) {
    if let Ok(mut held) = slot.lock() {
        *held = Some(value.to_owned());
    }
}

fn read(slot: &Mutex<Option<String>>) -> String {
    slot.lock()
        .ok()
        .and_then(|held| held.clone())
        .unwrap_or_else(|| "-".to_string())
}

/// The probes as `uiStats` fields: one line, never any allocation beyond the
/// format itself.
pub fn stats() -> String {
    let bits = SECONDS_PER_PIXEL.load(Ordering::Relaxed);
    let scale = if bits == NEVER {
        "-".to_string()
    } else {
        format!("{:.4}", f32::from_bits(bits))
    };
    let volume_bits = VOLUME_GAIN.load(Ordering::Relaxed);
    let volume = if volume_bits == NEVER {
        "-".to_string()
    } else {
        format!("{:.3}", f32::from_bits(volume_bits))
    };
    let fade_bits = FADE_SECONDS.load(Ordering::Relaxed);
    let fade = if fade_bits == NEVER {
        "-".to_string()
    } else {
        format!("{:.3}", f32::from_bits(fade_bits))
    };
    format!(
        "copy_calls={} clipboard_len={} paste_calls={} pasted_clips={} zoom_calls={} timeline_spp={scale} chord_calls={} dispatch_calls={} blur_calls={} focus_typing={} focus_box={} last_chord={} last_action={} chord_gate={} menu_calls={} last_menu={} pick_folder_calls={} clip_count={} selection_count={} pick_result_calls={} pick_cancel_calls={} pick_wait_ms={} last_pick_path={} export_calls={} export_done={} export_fails={} export_running={} export_progress={} last_export_path={} late_open_calls={} late_open_done={} late_open_fails={} files_pick_calls={} files_result_calls={} last_files_count={} volume_calls={} volume_gain={volume} fade_calls={} fade_seconds={fade}",
        COPY_CALLS.load(Ordering::Relaxed),
        CLIPBOARD_LEN.load(Ordering::Relaxed),
        PASTE_CALLS.load(Ordering::Relaxed),
        PASTED_CLIPS.load(Ordering::Relaxed),
        ZOOM_CALLS.load(Ordering::Relaxed),
        CHORD_CALLS.load(Ordering::Relaxed),
        DISPATCH_CALLS.load(Ordering::Relaxed),
        BLUR_CALLS.load(Ordering::Relaxed),
        FOCUS_TYPING.load(Ordering::Relaxed),
        read(&FOCUS_BOX),
        read(&LAST_CHORD),
        read(&LAST_ACTION),
        read(&LAST_GATE),
        MENU_CALLS.load(Ordering::Relaxed),
        read(&LAST_MENU),
        PICK_FOLDER_CALLS.load(Ordering::Relaxed),
        CLIP_COUNT.load(Ordering::Relaxed),
        SELECTION_COUNT.load(Ordering::Relaxed),
        PICK_RESULT_CALLS.load(Ordering::Relaxed),
        PICK_CANCEL_CALLS.load(Ordering::Relaxed),
        PICK_WAIT_MS.load(Ordering::Relaxed),
        read(&LAST_PICK_PATH),
        EXPORT_CALLS.load(Ordering::Relaxed),
        EXPORT_DONE.load(Ordering::Relaxed),
        EXPORT_FAILS.load(Ordering::Relaxed),
        EXPORT_RUNNING.load(Ordering::Relaxed),
        EXPORT_PROGRESS.load(Ordering::Relaxed),
        read(&LAST_EXPORT_PATH),
        LATE_OPEN_CALLS.load(Ordering::Relaxed),
        LATE_OPEN_DONE.load(Ordering::Relaxed),
        LATE_OPEN_FAILS.load(Ordering::Relaxed),
        FILES_PICK_CALLS.load(Ordering::Relaxed),
        FILES_RESULT_CALLS.load(Ordering::Relaxed),
        LAST_FILES_COUNT.load(Ordering::Relaxed),
        VOLUME_CALLS.load(Ordering::Relaxed),
        FADE_CALLS.load(Ordering::Relaxed)
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn probes_read_back_what_was_noted() {
        note_copy(3);
        assert_eq!(CLIPBOARD_LEN.load(Ordering::Relaxed), 3);
        note_paste(2);
        assert_eq!(PASTED_CLIPS.load(Ordering::Relaxed), 2);
        note_zoom(0.0357);
        note_chord(Some("ctrl+="));
        note_action(Some("zoom-in"));
        note_gate("dispatch");
        note_menu("open");
        note_pick_folder();
        note_pick_result("/data/files/opened/p", 812);
        note_export_start("/data/files/Movies/a.mp4");
        note_export_progress(0.42);
        let running = stats();
        assert!(running.contains("export_running=1"), "{running}");
        assert!(running.contains("export_progress=42"), "{running}");
        note_export_end(true, "/data/files/Movies/a.mp4");
        note_selection(6, 1);
        note_blur();
        note_focus(true, "10,20,30,40");
        note_late_open();
        note_late_open_end(true);
        note_files_pick();
        note_files_result(2);
        let line = stats();
        assert!(line.contains("timeline_spp=0.0357"), "{line}");
        assert!(line.contains("clipboard_len=3"), "{line}");
        assert!(line.contains("last_chord=ctrl+="), "{line}");
        assert!(line.contains("last_action=zoom-in"), "{line}");
        assert!(line.contains("chord_gate=dispatch"), "{line}");
        assert!(line.contains("menu_calls=1"), "{line}");
        assert!(line.contains("last_menu=open"), "{line}");
        assert!(line.contains("pick_folder_calls=1"), "{line}");
        assert!(line.contains("pick_result_calls=1"), "{line}");
        assert!(line.contains("last_pick_path=/data/files/opened/p"), "{line}");
        assert!(line.contains("export_calls=1"), "{line}");
        assert!(line.contains("export_done=1"), "{line}");
        assert!(line.contains("export_running=0"), "{line}");
        assert!(line.contains("export_progress=100"), "{line}");
        assert!(line.contains("last_export_path=/data/files/Movies/a.mp4"), "{line}");
        assert!(line.contains("clip_count=6"), "{line}");
        assert!(line.contains("selection_count=1"), "{line}");
        assert!(line.contains("blur_calls=1"), "{line}");
        assert!(line.contains("focus_typing=1"), "{line}");
        assert!(line.contains("focus_box=10,20,30,40"), "{line}");
        assert!(line.contains("late_open_calls=1"), "{line}");
        assert!(line.contains("late_open_done=1"), "{line}");
        assert!(line.contains("files_pick_calls=1"), "{line}");
        assert!(line.contains("files_result_calls=1"), "{line}");
        assert!(line.contains("last_files_count=2"), "{line}");
    }
}
