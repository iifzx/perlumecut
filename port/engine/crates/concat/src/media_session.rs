// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah and Concat contributors

//! 系统媒体会话（鸿蒙 AVSession）读的那一份状态：工程名、播放头、时长、是否在播。
//!
//! 官方前端没有「媒体会话」这一层；鸿蒙的播控中心、锁屏和蓝牙耳机都通过
//! AVSession 拿状态、下命令（docs/50 §九 #9）。状态在窗口线程的状态定时器上
//! 采样（500 ms 一次），命令经 [`crate::host::on_ui`] 回到同一线程，走官方自己的
//! `Studio::play_toggle` / `pause` / `seek`，与界面上的播放键没有第二条路径。
//!
//! 采样和命令都不碰播放引擎内部：预览的音频输出在鸿蒙上还没有（cpal 没有
//! OHOS 后端，官方 `Playback` 以墙钟当时钟无声运行），所以这里的「播放」是
//! 时间线预览的播放，不是某一条音频流。

use std::sync::Mutex;

use crate::host;

/// 一次采样的只读快照；字段名与 ArkTS 的 `MediaSnapshot` 一一对应。
#[derive(Clone, Debug, Default)]
pub struct Snapshot {
    /// 是否开着工程（启动页、关掉的工程都不上播控卡片）。
    pub opened: bool,
    /// 工程名；没有工程时是应用名。
    pub title: String,
    /// 时间线是否在播。
    pub playing: bool,
    /// 播放头，毫秒。
    pub position_ms: f64,
    /// 工程时长，毫秒。
    pub duration_ms: f64,
}

static SNAPSHOT: Mutex<Option<Snapshot>> = Mutex::new(None);

fn lock() -> std::sync::MutexGuard<'static, Option<Snapshot>> {
    SNAPSHOT
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// 采一次当前工程与播放头。只在窗口线程上调用（`ui_open_official` 的
/// 500 ms 状态定时器里）；窗口还没建好时什么都不做，上一份快照留着。
pub fn sample() {
    host::Shell::with(|shell, _| {
        let studio = shell.studio.borrow();
        let opened = studio.session.is_some();
        let snapshot = Snapshot {
            opened,
            title: if opened && !studio.project_name.is_empty() {
                studio.project_name.clone()
            } else {
                "ConcutHarmony".to_owned()
            },
            playing: studio.playing,
            position_ms: f64::from(studio.playhead) * 1000.0,
            duration_ms: f64::from(studio.duration()) * 1000.0,
        };
        *lock() = Some(snapshot);
    });
}

/// 快照的 JSON：ArkTS 每秒钟取一次，写进 AVSession。
pub fn json() -> String {
    let snapshot = lock().clone().unwrap_or_default();
    let title = serde_json::to_string(&snapshot.title).unwrap_or_else(|_| "\"\"".to_owned());
    format!(
        "{{\"opened\":{},\"title\":{title},\"playing\":{},\"positionMs\":{:.3},\"durationMs\":{:.3}}}",
        snapshot.opened,
        snapshot.playing,
        snapshot.position_ms.max(0.0),
        snapshot.duration_ms.max(0.0),
    )
}

/// 播控中心下发的命令，回到窗口线程走官方 transport。
///
/// `action`：`play` / `pause` / `toggle` / `stop` / `seek`；`seek` 的 `value`
/// 是目标毫秒。未知命令只记一行日志，不改状态。
pub fn command(action: String, value: f64) {
    host::on_ui(move |studio, _app, _models| match action.as_str() {
        "play" => {
            if !studio.playing {
                studio.play_toggle();
            }
        }
        "pause" => {
            if studio.playing {
                studio.play_toggle();
            }
        }
        "toggle" => studio.play_toggle(),
        "seek" => {
            // AVSession 的 seek 是毫秒；官方的 seek 是秒，负数当 0。
            let seconds = (value / 1000.0).max(0.0) as f32;
            studio.seek(seconds);
        }
        "stop" => {
            if studio.playing {
                studio.play_toggle();
            }
            studio.seek(0.0);
        }
        other => log::warn!("media session: unknown command {other}"),
    });
}
