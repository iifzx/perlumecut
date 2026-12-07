//! 应用内崩溃兜底（r83）：进程内落「现场」。
//!
//! 三个来源：
//! - 信号处理器（SIGSEGV / SIGABRT / SIGBUS / SIGILL / SIGFPE）：只做异步信号安全的事——
//!   `open/write/close` 写 `<crash>/<ts>-sig<N>.txt`，内容是 `/proc/self/maps`、`/proc/self/status`
//!   与最近 200 行应用日志（`try_lock` 拿不到就跳过日志，绝不阻塞）。写完把该信号恢复默认再
//!   返回，故障指令重放时由系统接管（cppcrash / faultlogger 仍然拿得到，r79 的
//!   `libmaleoon_v200.so` 栈不丢）。
//! - panic hook：panic 现场同样落一份 `<ts>-panic.txt`。
//! - 会话标记 `session.lock`：启动写、正常退出删；下次启动还在，说明上次不是正常退出
//!   （含 r81 的 `onAbilityDied`、强制结束），由 `scan()` 改名为 `-unclean.txt` 上报。
//!
//! `scan()` 在下次启动时把最新报告的头、模块表、日志尾摘要出来，只写 hilog；
//! 完整文件留在沙箱里，用 `hdc file recv` 取（沙箱读权限本轮已确认可读）。
//!
//! r84 起报告正文只写 maps 的**模块表**，不再整份贴 4,800 行 maps：
//! 589 KB → 几十 KB，仍能从栈地址落到模块。r85 起模块行按目录分组压缩：
//! `D<id> <dir>` 目录表 + `M <start> <span> <dir-id> <basename>`，路径不重复，
//! 报告再降到约 35 KB；完整 maps 仍可由 `full-maps.flag` 打开。

#![allow(dead_code)]

use std::collections::HashMap;
use std::fs::File;
use std::io::{Read, Write};
use std::path::PathBuf;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering};

use crate::for_each_log_line;

/// 崩溃目录（ArkTS 传入 `<filesDir>/crash`）。信号处理器只读这个 OnceLock。
static CRASH_DIR: OnceLock<String> = OnceLock::new();
static SESSION_PID: AtomicI32 = AtomicI32::new(0);
/// 完整 maps 开关（`<crash>/full-maps.flag`）：默认只写模块表。
static FULL_MAPS: AtomicBool = AtomicBool::new(false);
/// 崩溃现场最多保留 8 份，超出按修改时间删最旧（自带的目录配额）。
const MAX_REPORTS: usize = 8;

fn now_millis() -> u128 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0)
}

/// 安装信号处理器并确保崩溃目录存在。可重复调用。
pub fn install(dir: &str) -> String {
    let dir = dir.trim_end_matches('/');
    if dir.is_empty() {
        return "crash guard: empty dir".to_string();
    }
    if let Err(error) = std::fs::create_dir_all(dir) {
        return format!("crash guard: mkdir {dir} failed: {error}");
    }
    let _ = CRASH_DIR.set(dir.to_string());
    // 完整 maps 是诊断开关，默认关：报告只写模块表（r84）。
    FULL_MAPS.store(std::path::Path::new(dir).join("full-maps.flag").exists(), Ordering::Relaxed);

    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    {
        let mut installed = Vec::new();
        for (name, signal) in [
            ("segv", libc::SIGSEGV),
            ("abrt", libc::SIGABRT),
            ("bus", libc::SIGBUS),
            ("ill", libc::SIGILL),
            ("fpe", libc::SIGFPE),
        ] {
            unsafe {
                let mut action: libc::sigaction = std::mem::zeroed();
                action.sa_sigaction = handle_signal as usize;
                action.sa_flags = libc::SA_RESETHAND as _;
                libc::sigemptyset(&mut action.sa_mask);
                if libc::sigaction(signal, &action, std::ptr::null_mut()) == 0 {
                    installed.push(name);
                }
            }
        }
        return format!(
            "crash guard dir={dir} handlers={} maps={}",
            installed.join(","),
            if FULL_MAPS.load(Ordering::Relaxed) { "full" } else { "summary" }
        );
    }
    #[cfg(not(all(target_os = "linux", target_env = "ohos")))]
    {
        format!("crash guard dir={dir} (host build: no signal handlers)")
    }
}

// ── 信号处理器：只用异步信号安全的调用，不分配内存 ────────────────────────

#[cfg(all(target_os = "linux", target_env = "ohos"))]
unsafe fn write_bytes(fd: libc::c_int, bytes: &[u8]) {
    if bytes.is_empty() {
        return;
    }
    let mut offset = 0usize;
    while offset < bytes.len() {
        let written = unsafe {
            libc::write(
                fd,
                bytes[offset..].as_ptr() as *const libc::c_void,
                bytes.len() - offset,
            )
        };
        if written <= 0 {
            return;
        }
        offset += written as usize;
    }
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
unsafe fn write_num(fd: libc::c_int, value: u64) {
    let mut digits = [0u8; 20];
    let mut at = digits.len();
    let mut rest = value;
    loop {
        at -= 1;
        digits[at] = b'0' + (rest % 10) as u8;
        rest /= 10;
        if rest == 0 {
            break;
        }
    }
    unsafe { write_bytes(fd, &digits[at..]) };
}

/// 把 /proc 下的文本文件整份追加到报告里（maps 约几十到一百多 KB）。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
unsafe fn append_proc_file(fd: libc::c_int, path: &[u8]) {
    // path 自带结尾 NUL。
    let file = unsafe { libc::open(path.as_ptr() as *const libc::c_char, libc::O_RDONLY) };
    if file < 0 {
        unsafe { write_bytes(fd, b"(open failed)\n") };
        return;
    }
    let mut buffer = [0u8; 8192];
    let mut total = 0usize;
    loop {
        let read = unsafe { libc::read(file, buffer.as_mut_ptr() as *mut libc::c_void, buffer.len()) };
        if read <= 0 {
            break;
        }
        unsafe { write_bytes(fd, &buffer[..read as usize]) };
        total += read as usize;
        if total > 1_048_576 {
            unsafe { write_bytes(fd, b"(truncated)\n") };
            break;
        }
    }
    unsafe { libc::close(file) };
    unsafe { write_bytes(fd, b"\n") };
}

// ── maps 模块表（r84）：报告只留“模块名 + 地址范围”，不整份贴 maps ──────────

/// 一条 maps 记录归到哪个模块：地址升序扫描，同一路径的连续段合并。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
struct MapGroup {
    path: [u8; 256],
    path_len: usize,
    start: u64,
    end: u64,
    segs: u32,
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
impl MapGroup {
    fn empty() -> Self {
        MapGroup { path: [0; 256], path_len: 0, start: 0, end: 0, segs: 0 }
    }
}

/// 模块表按目录分组（r85）：目录只写一次，模块行只留 basename 与目录 id。
/// 64 个目录 × 176 B 在栈上，信号处理器不分配。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
const MAX_DIRS: usize = 64;
#[cfg(all(target_os = "linux", target_env = "ohos"))]
const DIR_PATH_MAX: usize = 176;

#[cfg(all(target_os = "linux", target_env = "ohos"))]
#[derive(Clone, Copy)]
struct DirEntry {
    len: usize,
    path: [u8; DIR_PATH_MAX],
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
impl DirEntry {
    const EMPTY: Self = DirEntry { len: 0, path: [0; DIR_PATH_MAX] };
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
struct DirTable {
    count: usize,
    dirs: [DirEntry; MAX_DIRS],
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
unsafe fn write_hex(fd: libc::c_int, value: u64) {
    let mut digits = [0u8; 16];
    let mut at = digits.len();
    let mut rest = value;
    if rest == 0 {
        unsafe { write_bytes(fd, b"0") };
        return;
    }
    while rest > 0 && at > 0 {
        at -= 1;
        let nibble = (rest & 0xf) as u8;
        digits[at] = if nibble < 10 { b'0' + nibble } else { b'a' + nibble - 10 };
        rest >>= 4;
    }
    unsafe { write_bytes(fd, &digits[at..]) };
}

/// 目录表里查一个目录（它第几个出现就编号几），首次见到时先写 `D<id> <dir>`。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
unsafe fn intern_dir(fd: libc::c_int, table: &mut DirTable, dir: &[u8]) -> u8 {
    if dir.is_empty() {
        return 0;
    }
    for index in 0..table.count {
        let entry = &table.dirs[index];
        if entry.len == dir.len() && entry.path[..entry.len] == *dir {
            return (index + 1) as u8;
        }
    }
    if table.count >= MAX_DIRS {
        return 0;
    }
    let take = dir.len().min(DIR_PATH_MAX);
    let index = table.count;
    table.dirs[index].path[..take].copy_from_slice(&dir[..take]);
    table.dirs[index].len = take;
    table.count += 1;
    unsafe {
        write_bytes(fd, b"D");
        write_num(fd, (index + 1) as u64);
        write_bytes(fd, b" ");
        write_bytes(fd, &dir[..take]);
        write_bytes(fd, b"\n");
    }
    (index + 1) as u8
}

/// 只有共享库（`.so`/`.so.N`）进模块表：native 栈的地址都落在这些库里；
/// `/dev/…`、ashmem、参数文件之类的段只计数，避免 1,500 条噪声把报告撑回 170 KB。
fn library_path(path: &[u8]) -> bool {
    path.ends_with(b".so") || path.windows(4).any(|window| window == b".so.")
}

fn parse_hex(bytes: &[u8]) -> Option<(u64, usize)> {
    let mut value = 0u64;    let mut used = 0usize;
    for &byte in bytes {
        let digit = match byte {
            b'0'..=b'9' => byte - b'0',
            b'a'..=b'f' => byte - b'a' + 10,
            b'A'..=b'F' => byte - b'A' + 10,
            _ => break,
        };
        value = (value << 4) | digit as u64;
        used += 1;
    }
    if used == 0 { None } else { Some((value, used)) }
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
fn split_dir(path: &[u8]) -> (&[u8], &[u8]) {
    match path.iter().rposition(|&byte| byte == b'/') {
        Some(at) if at > 0 => (&path[..at], &path[at + 1..]),
        _ => (b"?", path),
    }
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
unsafe fn flush_group(
    fd: libc::c_int,
    group: &MapGroup,
    modules: &mut u32,
    dirs: &mut DirTable,
) {
    if group.path_len == 0 {
        return;
    }
    let path = &group.path[..group.path_len];
    let (dir, base) = split_dir(path);
    let id = unsafe { intern_dir(fd, dirs, dir) };
    unsafe {
        write_bytes(fd, b"M ");
        write_hex(fd, group.start);
        write_bytes(fd, b" ");
        write_hex(fd, group.end.saturating_sub(group.start));
        write_bytes(fd, b" ");
        write_num(fd, id as u64);
        write_bytes(fd, b" ");
        write_bytes(fd, base);
        write_bytes(fd, b"\n");
    }
    *modules += 1;
}

/// 处理一行 maps；只保留共享库路径（`[anon:…]`/空路径/设备段只计数）。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
unsafe fn feed_maps_line(
    fd: libc::c_int,
    line: &[u8],
    group: &mut MapGroup,
    modules: &mut u32,
    dirs: &mut DirTable,
    anon: &mut u32,
    special: &mut u32,
    other: &mut u32,
    other_span: &mut u64,
    lines: &mut u32,
) {
    if line.is_empty() {
        return;
    }
    *lines += 1;
    let Some((start, used)) = parse_hex(line) else { return };
    if line.get(used) != Some(&b'-') {
        return;
    }
    let Some((end, used_end)) = parse_hex(&line[used + 1..]) else { return };
    let mut at = used + 1 + used_end;
    // start-end 之后还有 perms、offset、dev、inode 四个字段，路径在它们后面。
    for _ in 0..4 {
        while at < line.len() && line[at] == b' ' {
            at += 1;
        }
        while at < line.len() && line[at] != b' ' {
            at += 1;
        }
    }
    while at < line.len() && line[at] == b' ' {
        at += 1;
    }
    let path = &line[at..];
    if path.is_empty() {
        *anon += 1;
        return;
    }
    if path[0] == b'[' {
        *special += 1;
        return;
    }
    if !library_path(path) {
        *other += 1;
        *other_span += end.saturating_sub(start);
        return;
    }
    if group.path_len == path.len() && &group.path[..group.path_len] == path {
        group.end = end;
        group.segs += 1;
    } else {
        unsafe { flush_group(fd, group, modules, dirs) };
        let take = path.len().min(group.path.len());
        group.path[..take].copy_from_slice(&path[..take]);
        group.path_len = take;
        group.start = start;
        group.end = end;
        group.segs = 1;
    }
}

/// 信号处理器里的 maps 摘要：一次读完 `/proc/self/maps`，逐行归并后写模块表。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
unsafe fn write_maps_digest(fd: libc::c_int) {
    let file = unsafe { libc::open(b"/proc/self/maps\0".as_ptr() as *const libc::c_char, libc::O_RDONLY) };
    if file < 0 {
        unsafe { write_bytes(fd, b"maps-summary modules=0 anon=0 special=0 other=0 other_span=0 lines=0 (open failed)\n") };
        return;
    }
    let mut buffer = [0u8; 8192];
    let mut line = [0u8; 512];
    let mut line_len = 0usize;
    let mut group = MapGroup::empty();
    let mut dirs = DirTable { count: 0, dirs: [DirEntry::EMPTY; MAX_DIRS] };
    let mut modules = 0u32;
    let mut anon = 0u32;
    let mut special = 0u32;
    let mut other = 0u32;
    let mut other_span = 0u64;
    let mut lines = 0u32;
    loop {
        let read = unsafe { libc::read(file, buffer.as_mut_ptr() as *mut libc::c_void, buffer.len()) };
        if read <= 0 {
            break;
        }
        for &byte in &buffer[..read as usize] {
            if byte == b'\n' {
                unsafe {
                    feed_maps_line(
                        fd,
                        &line[..line_len],
                        &mut group,
                        &mut modules,
                        &mut dirs,
                        &mut anon,
                        &mut special,
                        &mut other,
                        &mut other_span,
                        &mut lines,
                    )
                };
                line_len = 0;
            } else if line_len < line.len() {
                line[line_len] = byte;
                line_len += 1;
            }
        }
    }
    if line_len > 0 {
        unsafe {
            feed_maps_line(
                fd,
                &line[..line_len],
                &mut group,
                &mut modules,
                &mut dirs,
                &mut anon,
                &mut special,
                &mut other,
                &mut other_span,
                &mut lines,
            )
        };
    }
    unsafe {
        flush_group(fd, &group, &mut modules, &mut dirs);
        libc::close(file);
        write_bytes(fd, b"maps-summary modules=");
        write_num(fd, modules as u64);
        write_bytes(fd, b" anon=");
        write_num(fd, anon as u64);
        write_bytes(fd, b" special=");
        write_num(fd, special as u64);
        write_bytes(fd, b" other=");
        write_num(fd, other as u64);
        write_bytes(fd, b" other_span=");
        write_num(fd, other_span);
        write_bytes(fd, b" lines=");
        write_num(fd, lines as u64);
        write_bytes(fd, b"\n");
    }
}

/// panic 路径（可分配内存）用同一套归并规则产出模块表文本。
fn compact_module(text: &mut String, dirs: &mut Vec<(String, u8)>, path: &str, start: u64, end: u64) {
    let (dir, base) = match path.rfind('/') {
        Some(at) if at > 0 => (&path[..at], &path[at + 1..]),
        _ => ("?", path),
    };
    let id = match dirs.iter().find(|(held, _)| held == dir) {
        Some((_, id)) => *id,
        None => {
            let id = (dirs.len() + 1).min(255) as u8;
            dirs.push((dir.to_string(), id));
            text.push_str(&format!("D{id} {dir}\n"));
            id
        }
    };
    text.push_str(&format!("M {start:x} {:x} {id} {base}\n", end.saturating_sub(start)));
}

pub fn summarize_maps(maps: &str) -> (String, usize, usize) {
    let mut text = String::new();
    let mut dirs: Vec<(String, u8)> = Vec::new();
    let mut group: Option<(String, u64, u64, u32)> = None;
    let mut modules = 0usize;
    let mut anon = 0usize;
    let mut special = 0usize;
    let mut other = 0usize;
    let mut other_span = 0u64;
    let mut lines = 0usize;
    for line in maps.lines() {
        if line.is_empty() {
            continue;
        }
        lines += 1;
        let Some((start, used)) = parse_hex(line.as_bytes()) else { continue };
        if line.as_bytes().get(used) != Some(&b'-') {
            continue;
        }
        let Some((end, used_end)) = parse_hex(&line.as_bytes()[used + 1..]) else { continue };
        let mut at = used + 1 + used_end;
        for _ in 0..4 {
            while at < line.len() && line.as_bytes()[at] == b' ' {
                at += 1;
            }
            while at < line.len() && line.as_bytes()[at] != b' ' {
                at += 1;
            }
        }
        while at < line.len() && line.as_bytes()[at] == b' ' {
            at += 1;
        }
        let path = &line[at..];
        if path.is_empty() {
            anon += 1;
            continue;
        }
        if path.starts_with('[') {
            special += 1;
            continue;
        }
        if !(path.ends_with(".so") || path.contains(".so.")) {
            other += 1;
            other_span += end.saturating_sub(start);
            continue;
        }
        let same = match group.as_ref() {
            Some((held, _, _, _)) => held.as_str() == path,
            None => false,
        };
        if same {
            if let Some((_, _, held_end, segs)) = group.as_mut() {
                *held_end = end;
                *segs += 1;
            }
        } else {
            if let Some((held, held_start, held_end, _segs)) = group.take() {
                compact_module(&mut text, &mut dirs, &held, held_start, held_end);
                modules += 1;
            }
            group = Some((path.to_string(), start, end, 1));
        }
    }
    if let Some((held, start, end, _segs)) = group.take() {
        compact_module(&mut text, &mut dirs, &held, start, end);
        modules += 1;
    }
    text.push_str(&format!(
        "maps-summary modules={modules} anon={anon} special={special} other={other} other_span={other_span} lines={lines}\n"
    ));
    (text, modules, anon)
}

/// 往栈上路径缓冲追加字节（越界就截断，不分配）。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
fn push_path(buffer: &mut [u8], len: &mut usize, bytes: &[u8]) {
    for byte in bytes {
        if *len < buffer.len() - 1 {
            buffer[*len] = *byte;
            *len += 1;
        }
    }
}

/// 十进制数字写进栈上数组，返回起始下标（信号处理器里不分配）。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
fn digits_into(value: u64, digits: &mut [u8; 20]) -> usize {
    let mut at = digits.len();
    let mut rest = value;
    loop {
        at -= 1;
        digits[at] = b'0' + (rest % 10) as u8;
        rest /= 10;
        if rest == 0 {
            break;
        }
    }
    at
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
extern "C" fn handle_signal(signal: libc::c_int) {
    // SA_RESETHAND 已把处理器复位；这里再显式设一次默认，写完返回后系统按默认动作
    // 终止进程（cppcrash 仍会生成）。
    unsafe { libc::signal(signal, libc::SIG_DFL) };

    let Some(dir) = CRASH_DIR.get() else {
        return;
    };

    // 路径：<dir>/<epoch>-sig<N>.txt，全部用栈上缓冲，不碰堆。
    let mut path = [0u8; 320];
    let mut len = 0usize;
    push_path(&mut path, &mut len, dir.as_bytes());
    push_path(&mut path, &mut len, b"/");
    let timestamp = unsafe { libc::time(std::ptr::null_mut()) as u64 };
    let mut timestamp_digits = [0u8; 20];
    let mut at = digits_into(timestamp, &mut timestamp_digits);
    push_path(&mut path, &mut len, &timestamp_digits[at..]);
    push_path(&mut path, &mut len, b"-sig");
    let mut signal_digits = [0u8; 20];
    at = digits_into(signal as u64, &mut signal_digits);
    push_path(&mut path, &mut len, &signal_digits[at..]);
    push_path(&mut path, &mut len, b".txt");
    path[len] = 0;

    unsafe {
        let fd = libc::open(
            path.as_ptr() as *const libc::c_char,
            libc::O_WRONLY | libc::O_CREAT | libc::O_TRUNC,
            0o644,
        );
        if fd < 0 {
            return;
        }
        write_bytes(fd, b"signal=");
        write_num(fd, signal as u64);
        write_bytes(fd, b" pid=");
        write_num(fd, libc::getpid() as u64);
        write_bytes(fd, b"\n");
        // r84：默认只写模块表（几十 KB）；诊断开关打开时再附整份 maps。
        write_maps_digest(fd);
        if FULL_MAPS.load(Ordering::Relaxed) {
            append_proc_file(fd, b"/proc/self/maps\0");
        }
        append_proc_file(fd, b"/proc/self/status\0");
        write_bytes(fd, b"log:\n");
        for_each_log_line(|line| {
            write_bytes(fd, b"log: ");
            write_bytes(fd, line.as_bytes());
            write_bytes(fd, b"\n");
        });
        write_bytes(fd, b"end\n");
        libc::close(fd);
    }
}

// ── panic / 会话 / 下次启动扫描 ─────────────────────────────────────────

pub fn report_panic(info: &str) -> String {
    let Some(dir) = CRASH_DIR.get() else {
        return "panic: no crash dir".to_string();
    };
    let timestamp = now_millis();
    let path = format!("{dir}/{timestamp}-panic.txt");
    let mut text = String::new();
    text.push_str(&format!(
        "panic pid={} time={}\ninfo={}\n",
        std::process::id(),
        timestamp,
        info
    ));
    if let Ok(maps) = std::fs::read_to_string("/proc/self/maps") {
        let (digest, _modules, _anon) = summarize_maps(&maps);
        text.push_str(&digest);
        if FULL_MAPS.load(Ordering::Relaxed) {
            text.push_str("maps:\n");
            text.push_str(&maps);
            text.push('\n');
        }
    }
    if let Ok(status) = std::fs::read_to_string("/proc/self/status") {
        text.push_str("status:\n");
        text.push_str(&status);
        text.push('\n');
    }
    text.push_str("log:\n");
    for_each_log_line(|line| {
        text.push_str("log: ");
        text.push_str(line);
        text.push('\n');
    });
    text.push_str("end\n");
    let _ = std::fs::write(&path, &text);
    path
}

pub fn begin_session() -> String {
    let Some(dir) = CRASH_DIR.get() else {
        return "session: no crash dir".to_string();
    };
    let pid = std::process::id() as i32;
    let path = format!("{dir}/session.lock");
    let _ = std::fs::write(&path, format!("pid={pid} time={}\n", now_millis()));
    SESSION_PID.store(pid, Ordering::Relaxed);
    format!("session begin pid={pid}")
}

pub fn end_session() {
    if let Some(dir) = CRASH_DIR.get() {
        let _ = std::fs::remove_file(format!("{dir}/session.lock"));
    }
    SESSION_PID.store(0, Ordering::Relaxed);
}

fn is_report(name: &str) -> bool {
    name.ends_with(".txt") && !name.starts_with('.')
}

fn looks_like_maps_line(line: &str) -> bool {
    // 例：7f2a1b0000-7f2a1b1000 r-xp 00000000 fd:01 1234 /system/lib64/libc.so
    line.len() > 32
        && line.contains('-')
        && (line.contains(" r-xp ") || line.contains(" rw-p ") || line.contains(" r--p "))
}

pub fn scan() -> String {
    let Some(dir) = CRASH_DIR.get() else {
        return "crash scan: no crash dir".to_string();
    };

    // 上一个会话的 lock：进程没走到 uiClose（崩溃、被杀、force-stop），改名为报告。
    let lock = format!("{dir}/session.lock");
    let mut unclean = false;
    let mut session_pid = String::from("-");
    if let Ok(text) = std::fs::read_to_string(&lock) {
        unclean = true;
        if let Some(pid) = text
            .split("pid=")
            .nth(1)
            .and_then(|rest| rest.split_whitespace().next())
        {
            session_pid = pid.to_string();
        }
        let _ = std::fs::rename(&lock, format!("{dir}/{}-unclean.txt", now_millis()));
    }

    let mut reports: Vec<(u128, PathBuf, u64)> = Vec::new();
    if let Ok(entries) = std::fs::read_dir(dir) {
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().to_string();
            if !is_report(&name) {
                continue;
            }
            let Ok(meta) = entry.metadata() else { continue };
            let modified = meta
                .modified()
                .ok()
                .and_then(|time| time.duration_since(std::time::UNIX_EPOCH).ok())
                .map(|d| d.as_millis())
                .unwrap_or(0);
            reports.push((modified, entry.path(), meta.len()));
        }
    }
    reports.sort_by(|a, b| b.0.cmp(&a.0));

    // 目录配额：只留最近 MAX_REPORTS 份。
    let mut pruned = 0usize;
    for (_, path, _) in reports.iter().skip(MAX_REPORTS) {
        if std::fs::remove_file(path).is_ok() {
            pruned += 1;
        }
    }
    reports.truncate(MAX_REPORTS);

    let latest = reports.first();
    let (name, size, head, tail, maps_lines, modules, mali) = match latest {
        Some((_, path, size)) => {
            let mut text = String::new();
            let _ = File::open(path).and_then(|mut file| file.read_to_string(&mut text));
            let mut head = String::new();
            let mut tail_lines: Vec<String> = Vec::new();
            let mut maps_lines = 0usize;
            let mut modules = 0usize;
            let mut mali = String::new();
            let mut dirs: HashMap<u8, String> = HashMap::new();
            for line in text.lines() {
                if looks_like_maps_line(line) {
                    maps_lines += 1;
                }
                if let Some(rest) = line.strip_prefix('D') {
                    if let Some((id, dir)) = rest.split_once(' ') {
                        if let Ok(id) = id.parse::<u8>() {
                            dirs.insert(id, dir.to_string());
                        }
                    }
                    continue;
                }
                if let Some(rest) = line.strip_prefix("M ") {
                    modules += 1;
                    let mut fields = rest.splitn(4, ' ');
                    let (Some(start), Some(span), Some(id), Some(name)) =
                        (fields.next(), fields.next(), fields.next(), fields.next())
                    else {
                        continue;
                    };
                    if mali.is_empty() && name.contains("maleoon") {
                        let start = u64::from_str_radix(start, 16).unwrap_or(0);
                        let span = u64::from_str_radix(span, 16).unwrap_or(0);
                        let dir = id
                            .parse::<u8>()
                            .ok()
                            .and_then(|id| dirs.get(&id).cloned())
                            .unwrap_or_default();
                        let path = if dir.is_empty() {
                            name.to_string()
                        } else {
                            format!("{dir}/{name}")
                        };
                        mali = format!(
                            "module start=0x{start:x} end=0x{:x} span={span} {path}",
                            start + span
                        );
                    }
                    continue;
                }
                if line.starts_with("log: ") {
                    tail_lines.push(line.trim_start_matches("log: ").to_string());
                    if tail_lines.len() > 4 {
                        tail_lines.remove(0);
                    }
                } else if head.len() < 160
                    && !line.is_empty()
                    && !line.starts_with("maps-summary")
                {
                    head.push_str(line);
                    head.push(' ');
                }
            }
            (
                path.file_name()
                    .map(|n| n.to_string_lossy().to_string())
                    .unwrap_or_default(),
                *size,
                head.trim().to_string(),
                tail_lines.join(" | "),
                maps_lines,
                modules,
                if mali.is_empty() { "-".to_string() } else { mali },
            )
        }
        None => (String::from("none"), 0, String::new(), String::new(), 0, 0, String::from("-")),
    };

    format!(
        "crash scan dir={dir} reports={} pruned={pruned} unclean={unclean} previous_pid={session_pid} latest={name} size={size} maps_lines={maps_lines} modules={modules} mali=[{mali}] head=[{head}] tail=[{tail}]",
        reports.len()
    )
}

/// 诊断开关：完整 maps 只在需要时打开（设置页/调试入口）。
pub fn set_full_maps(enabled: bool) -> String {
    let Some(dir) = CRASH_DIR.get() else {
        return "full maps: no crash dir".to_string();
    };
    let flag = format!("{dir}/full-maps.flag");
    let result = if enabled {
        std::fs::write(&flag, format!("enabled time={}\n", now_millis()))
    } else {
        match std::fs::remove_file(&flag) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(error),
        }
    };
    match result {
        Ok(()) => {
            FULL_MAPS.store(enabled, Ordering::Relaxed);
            format!("full maps: {} flag={flag}", if enabled { "on" } else { "off" })
        }
        Err(error) => format!("full maps: {enabled} failed: {error}"),
    }
}

/// 自测入口：HUD 的“崩溃测试”按钮触发，验证信号处理器与下次启动上报。
pub fn test_crash(kind: &str) -> String {
    if kind != "segv" && kind != "abort" {
        return format!("crash test: unknown kind {kind}");
    }
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    {
        let signal = if kind == "segv" {
            libc::SIGSEGV
        } else {
            libc::SIGABRT
        };
        std::thread::spawn(move || unsafe {
            // 第一次 raise 让处理器写现场并把该信号复位成 SIG_DFL；
            // 第二次 raise 走默认动作终止进程（真实故障是重放故障指令，效果相同）。
            libc::raise(signal);
            std::thread::sleep(std::time::Duration::from_millis(200));
            libc::raise(signal);
        });
        format!("crash test requested: {kind} (signal handler should leave a report)")
    }
    #[cfg(not(all(target_os = "linux", target_env = "ohos")))]
    {
        format!("crash test {kind}: host build, skipped")
    }
}
