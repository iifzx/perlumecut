// SPDX-License-Identifier: AGPL-3.0-or-later
//! 真机诊断通道：这台设备把 hilog 门控了（`docs/06` §M3：OH_LOG_Print 与
//! log crate 在 `hdc shell hilog` 全部不可见），panic 文本与阶段轨迹只能
//! 落到应用沙箱里的文件，再由 `hdc file recv` 取回。
//!
//! 用法：入口处 `install()` 装 panic hook；导出任务开始处 `set_report(path)`
//! 指定报告文件（截断），之后 `mark(...)` 追加阶段轨迹，panic 时 hook 把
//! 线程、源码位置、消息与回溯一并追加到同一个文件。

use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, Once, OnceLock};
use std::time::Instant;

static REPORT: Mutex<Option<PathBuf>> = Mutex::new(None);
static INSTALLED: Once = Once::new();
static START_AT: OnceLock<Instant> = OnceLock::new();

fn elapsed_ms() -> f64 {
    START_AT.get_or_init(Instant::now).elapsed().as_secs_f64() * 1000.0
}

fn thread_name() -> String {
    std::thread::current().name().unwrap_or("unnamed").to_owned()
}

/// 追加一段文本到报告文件；没有设置报告时什么也不做。
fn append(text: &str) {
    let Ok(guard) = REPORT.try_lock() else {
        return;
    };
    let Some(path) = guard.as_ref() else {
        return;
    };
    if let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    {
        let _ = writeln!(file, "{text}");
        // panic 之后进程马上就要 abort，这一行必须真的落到磁盘上。
        let _ = file.sync_data();
    }
}

/// 阶段轨迹：`[  12.34ms name=OS_FFRT_2_2] message`。
pub fn mark(message: impl AsRef<str>) {
    append(&format!(
        "[{:>8.2}ms name={}] {}",
        elapsed_ms(),
        thread_name(),
        message.as_ref()
    ));
}

/// 一次性安装 panic hook；保留默认 hook 的输出（hilog 门控时看不见，但不碍事）。
pub fn install() {
    INSTALLED.call_once(|| {
        let previous = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            let mut text = String::new();
            text.push_str(&format!(
                "\nPANIC at {:>8.2}ms thread={} pid={}\n",
                elapsed_ms(),
                thread_name(),
                std::process::id()
            ));
            match info.location() {
                Some(location) => text.push_str(&format!(
                    "  location: {}:{}:{}\n",
                    location.file(),
                    location.line(),
                    location.column()
                )),
                None => text.push_str("  location: unknown\n"),
            }
            let payload = info.payload();
            let message = if let Some(message) = payload.downcast_ref::<&str>() {
                (*message).to_owned()
            } else if let Some(message) = payload.downcast_ref::<String>() {
                message.clone()
            } else {
                "non-string panic payload".to_owned()
            };
            text.push_str(&format!("  message: {message}\n"));
            text.push_str("  backtrace:\n");
            text.push_str(&format!("{}\n", std::backtrace::Backtrace::force_capture()));
            append(&text);
            previous(info);
        }));
    });
}

/// 指定本次任务的报告文件（旧内容截断）。
pub fn set_report(path: &Path) {
    install();
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let _ = std::fs::write(path, b"");
    if let Ok(mut guard) = REPORT.try_lock() {
        *guard = Some(path.to_path_buf());
    }
    mark(format!("report file: {}", path.display()));
}
