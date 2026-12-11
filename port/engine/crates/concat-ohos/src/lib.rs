//! Concat 的鸿蒙入口壳：官方 Slint 前端 + i-slint-backend-ohos。
//!
//! 保留 M0 探针接口用于回归；`ui_open_official` 运行官方 `concat::run()`。

#![allow(dead_code)]

use std::io::Write;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::{Duration, Instant};

use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::{FnArgs, Function, Object, Unknown};
use napi_ohos::threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode};
use napi_ohos::{Env, Result, Status};

mod audio;
mod crash;
mod input;
mod picker;
mod tts;

slint::include_modules!();

/// 官方 Hanken Grotesk 5 个字重（与 `concat-upstream/src/crates/concat-text/fonts` 同一份文件）。
const HANKEN: &[&[u8]] = &[
    include_bytes!(
        "../../../../../concat-upstream/src/crates/concat-text/fonts/HankenGrotesk-Regular.ttf"
    ),
    include_bytes!(
        "../../../../../concat-upstream/src/crates/concat-text/fonts/HankenGrotesk-Medium.ttf"
    ),
    include_bytes!(
        "../../../../../concat-upstream/src/crates/concat-text/fonts/HankenGrotesk-SemiBold.ttf"
    ),
    include_bytes!(
        "../../../../../concat-upstream/src/crates/concat-text/fonts/HankenGrotesk-Bold.ttf"
    ),
    include_bytes!(
        "../../../../../concat-upstream/src/crates/concat-text/fonts/HankenGrotesk-Italic.ttf"
    ),
];

static RUNNING: AtomicBool = AtomicBool::new(false);
static FRAMES: AtomicU64 = AtomicU64::new(0);
static PRESENT_FAILS: AtomicU64 = AtomicU64::new(0);
/// 每秒帧数 × 100（事件循环每 500ms 折一次）。
static FPS_CENTI: AtomicU64 = AtomicU64::new(0);
/// 最近一次「渲染 + 上屏」耗时 × 100 毫秒。
static FRAME_MS_CENTI: AtomicU64 = AtomicU64::new(0);
static LAST_ERROR: Mutex<Option<String>> = Mutex::new(None);
static FONT_STATUS: Mutex<Option<String>> = Mutex::new(None);
/// 应用日志环形缓冲：崩溃现场要最近 200 行（r83）。旧值是 16 行，扩大后探针读数不变。
static LOG_TAIL: Mutex<Vec<String>> = Mutex::new(Vec::new());
const LOG_TAIL_CAPACITY: usize = 512;

struct RingLog;

impl log::Log for RingLog {
    fn enabled(&self, _: &log::Metadata<'_>) -> bool {
        true
    }

    fn log(&self, record: &log::Record<'_>) {
        let Ok(mut tail) = LOG_TAIL.lock() else {
            return;
        };
        if tail.len() == LOG_TAIL_CAPACITY {
            tail.remove(0);
        }
        tail.push(format!(
            "{}:{}:{}",
            record.level(),
            record.target(),
            record.args()
        ));
    }

    fn flush(&self) {}
}

/// 崩溃处理器用：把所有日志行按时间顺序交给回调；拿不到锁就直接跳过（绝不阻塞）。
pub(crate) fn for_each_log_line(mut visit: impl FnMut(&str)) {
    if let Ok(tail) = LOG_TAIL.try_lock() {
        let start = tail.len().saturating_sub(200);
        for line in &tail[start..] {
            visit(line);
        }
    }
}

fn log_tail() -> String {
    LOG_TAIL
        .lock()
        .ok()
        .map(|tail| {
            tail.iter()
                .rev()
                .take(6)
                .cloned()
                .collect::<Vec<_>>()
                .join(" | ")
                .replace(' ', "_")
        })
        .unwrap_or_default()
}

/// surface 请求：ArkTS 侧 created/changed/destroyed 写入，presenter 按代际重建原生窗口。
#[derive(Clone, Copy, Default)]
struct SurfaceRequest {
    generation: u64,
    current: Option<(u64, u32, u32)>,
}

static SURFACE_REQUEST: Mutex<SurfaceRequest> = Mutex::new(SurfaceRequest {
    generation: 0,
    current: None,
});
/// 原生窗口绑定次数（首次 + 每次重建）。
static SURFACE_BINDS: AtomicU64 = AtomicU64::new(0);
/// ArkTS 上报的 surface 事件数（created/changed/destroyed）。
static SURFACE_EVENTS: AtomicU64 = AtomicU64::new(0);
/// 当前绑定的 surface id（0 表示无）。
static SURFACE_ID: AtomicU64 = AtomicU64::new(0);

fn update_surface(current: Option<(u64, u32, u32)>) -> String {
    SURFACE_EVENTS.fetch_add(1, Ordering::Relaxed);
    let mut text = String::from("surface none");
    if let Ok(mut slot) = SURFACE_REQUEST.lock() {
        slot.generation = slot.generation.wrapping_add(1);
        slot.current = current;
        if let Some((id, width, height)) = current {
            SURFACE_ID.store(id, Ordering::Relaxed);
            text = format!("surface {id} {width}x{height} gen={}", slot.generation);
        } else {
            SURFACE_ID.store(0, Ordering::Relaxed);
            text = format!("surface destroyed gen={}", slot.generation);
        }
    }
    i_slint_backend_ohos::input::wake();
    text
}

fn parse_surface_id(surface_id: &str) -> Option<u64> {
    surface_id.trim().parse().ok()
}

/// surface 首次就绪（XComponent `onSurfaceCreated`）。
#[napi]
pub fn ui_surface_ready(surface_id: String, width: u32, height: u32) -> String {
    match parse_surface_id(&surface_id) {
        Some(id) => update_surface(Some((id, width.max(1), height.max(1)))),
        None => {
            let text = format!("surfaceId 不是十进制：{surface_id}");
            set_error(text.clone());
            text
        }
    }
}

/// surface 尺寸变化（XComponent `onSurfaceChanged`）；id 可能变也可能不变。
#[napi]
pub fn ui_surface_changed(surface_id: String, width: u32, height: u32) -> String {
    ui_surface_ready(surface_id, width, height)
}

/// surface 销毁（XComponent `onSurfaceDestroyed`）：停止上屏，等下一次 created 重建。
#[napi]
pub fn ui_surface_destroyed(surface_id: String) -> String {
    let reported = surface_id.trim().to_string();
    let current = SURFACE_ID.load(Ordering::Relaxed);
    if !reported.is_empty() {
        if let Some(id) = parse_surface_id(&reported) {
            if current != 0 && id != current {
                return format!("忽略旧 surface {id} 的销毁（当前 {current}）");
            }
        }
    }
    input::reset_all_touch();
    input::reset_key_state();
    update_surface(None)
}

fn set_error(error: impl Into<String>) {
    if let Ok(mut slot) = LAST_ERROR.lock() {
        *slot = Some(error.into());
    }
}

fn register_fonts() -> String {
    let mut collection = slint::fontique_011::shared_collection();
    let mut registered = 0usize;
    for bytes in HANKEN {
        let blob = slint::fontique_011::fontique::Blob::new(std::sync::Arc::new(bytes.to_vec()));
        registered += collection.register_fonts(blob, None).len();
    }
    for path in [
        "/system/fonts/HarmonyOS_Sans_SC.ttf",
        "/system/fonts/NotoSansCJK-Regular.ttc",
    ] {
        if let Ok(bytes) = std::fs::read(path) {
            let blob = slint::fontique_011::fontique::Blob::new(std::sync::Arc::new(bytes));
            registered += collection.register_fonts(blob, None).len();
        }
    }
    let families = collection.family_names().count();
    let chinese = collection.family_id("HarmonyOS Sans SC").is_some();
    let status = format!("register {registered} faces; {families} families; SC={chinese}");
    if let Ok(mut slot) = FONT_STATUS.lock() {
        *slot = Some(status.clone());
    }
    status
}

fn default_dir() -> String {
    "/data/storage/el2/base/haps/entry/files".to_string()
}

/// 应用自己的 native 库目录：从 `/proc/self/maps` 找 `libconcat_ohos.so`
/// 被加载的那一行。安装路径随用户（el1/el2）与系统版本变化，读映射比猜路径稳。
#[cfg(target_env = "ohos")]
fn native_library_dir() -> Option<std::path::PathBuf> {
    let maps = std::fs::read_to_string("/proc/self/maps").ok()?;
    for line in maps.lines() {
        let path = line.split_whitespace().last()?;
        if path.ends_with("/libconcat_ohos.so") {
            return std::path::Path::new(path)
                .parent()
                .map(|dir| dir.to_path_buf());
        }
    }
    None
}

/// ONNX Runtime（r131）：官方 `concat-vision` 走 ort 的 load-dynamic，
/// 鸿蒙没有现成的 libonnxruntime.so。这里把 OpenHarmony TPC 的 ORT 1.23.2
/// （静态链进 liblibrary.so 后仍导出 C API）随包安装成 libonnxruntime.so，
/// 在官方引擎起线程前把路径交代给 ort；人声分离、抠像都从这里开始。
#[cfg(target_env = "ohos")]
fn prepare_onnx() {
    // r131：`is_file()` 在应用沙箱里对安装目录返回 false（SELinux 只放行
    // dlopen，不放行 stat），但同一个路径 uiOrtProbe 能 dlopen 成功；
    // 因此直接给路径，不再先检查存在。
    let library = std::path::PathBuf::from("/data/storage/el1/bundle/libs/arm64/libonnxruntime.so");
    // SAFETY: before any Session, on the engine thread.
    unsafe {
        std::env::set_var("ORT_DYLIB_PATH", &library);
    }
    match ort::init_from(&library) {
        Ok(builder) => {
            if builder.commit() {
                log::info!("onnx: runtime loaded from {}", library.display());
            } else {
                log::warn!("onnx: an environment was already set up; keeping it");
            }
        }
        Err(error) => log::error!("onnx: could not load {}: {error}", library.display()),
    }
}

#[cfg(not(target_env = "ohos"))]
fn prepare_onnx() {}

/// ORT 分步探针的落盘行（r132）：进程一旦 SIGABRT，hilog 只剩半行，
/// 每步 `sync_data` 后即便 abort 也能从 `files/ort-steps.log` 看到停在哪一步。
#[cfg(target_env = "ohos")]
fn ort_steps_log(line: &str) {
    if let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open("/data/storage/el2/base/haps/entry/files/ort-steps.log")
    {
        let _ = writeln!(file, "{line}");
        let _ = file.flush();
        let _ = file.sync_data();
    }
    log::info!("ort steps: {line}");
}

/// 人声分离的自检（r131）：ORT 与 Spleeter 两网跑一次真的分离，结果写进
/// HUD 的 last_error。素材由 ArkTS 从 rawfile 拷到 files/selftest（HAP 安装后
/// rawfile 不解包成目录，Rust 读不到包内路径），拷完再经 NAPI 叫这里。
#[cfg(target_env = "ohos")]
fn voice_selftest() -> String {
    let files = std::path::Path::new("/data/storage/el2/base/haps/entry/files");
    let done = files.join("voice-selftest.done");
    if done.exists() {
        return "voice selftest: already done".to_string();
    }
    let staged = files.join("selftest");
    let source = staged.join("speech-rare.wav");
    let networks = concat_speech::vocals::Networks {
        vocals: staged.join("spleeter-vocals.onnx"),
        accompaniment: staged.join("spleeter-accompaniment.onnx"),
    };
    if !source.is_file() || !networks.vocals.is_file() || !networks.accompaniment.is_file() {
        let status = format!("voice selftest: fixtures missing under {}", staged.display());
        log::warn!("{status}");
        return status;
    }
    let out = files.join("voice-selftest");
    let _ = std::fs::create_dir_all(&out);
    // r132：`ready()` 在非 macOS 上是空转，ort 的 API 表必须先由这里装载
    // （自检早于 uiOpen，`prepare_onnx` 还没跑过）。
    match ort::init_from("/data/storage/el1/bundle/libs/arm64/libonnxruntime.so") {
        Ok(builder) => {
            let _ = builder.commit();
            ort_steps_log("selftest 0 ort init ok");
        }
        Err(error) => {
            let status = format!("voice selftest: ort init: {error}");
            ort_steps_log(&status);
            return status;
        }
    }
    // r132：分步落盘。`separate` 内部才碰 ort 的 Session；先把「读字节」与
    // 「建 Session」拆开，各自写一行，SIGABRT 时就知道死在 crate 封装还是推理。
    for (label, path) in [
        ("vocals", &networks.vocals),
        ("accompaniment", &networks.accompaniment),
    ] {
        let bytes = match std::fs::read(path) {
            Ok(bytes) => bytes,
            Err(error) => {
                let status = format!("voice selftest: read {label}: {error}");
                ort_steps_log(&status);
                return status;
            }
        };
        ort_steps_log(&format!("selftest 1 {label} read {} bytes", bytes.len()));
        match concat_vision::runtime::Model::from_bytes_on_cpu(&bytes, 1) {
            Ok(model) => {
                ort_steps_log(&format!("selftest 2 {label} session ok"));
                drop(model);
            }
            Err(error) => {
                let status = format!("voice selftest: {label} session: {error}");
                ort_steps_log(&status);
                return status;
            }
        }
    }
    ort_steps_log("selftest 3 separate start");
    let stems = concat_speech::isolate::Stems {
        voice: out.join("voice.wav"),
        rest: out.join("rest.wav"),
    };
    let cancel = std::sync::atomic::AtomicBool::new(false);
    let started = std::time::Instant::now();
    let outcome = concat_speech::vocals::separate(
        &source,
        None,
        &networks,
        &stems,
        2,
        &cancel,
        &mut |_| {},
    );
    let status = match outcome {
        Ok(()) => {
            let voice = std::fs::metadata(&stems.voice).map_or(0, |meta| meta.len());
            let rest = std::fs::metadata(&stems.rest).map_or(0, |meta| meta.len());
            let _ = std::fs::write(&done, "ok");
            format!(
                "voice selftest ok in {} ms: voice={voice} rest={rest}",
                started.elapsed().as_millis()
            )
        }
        Err(error) => format!(
            "voice selftest failed after {} ms: {error}",
            started.elapsed().as_millis()
        ),
    };
    log::info!("{status}");
    if let Ok(mut slot) = LAST_ERROR.lock() {
        *slot = Some(status.clone());
    }
    status
}

#[cfg(not(target_env = "ohos"))]
fn voice_selftest() -> String {
    "voice selftest: not an OHOS build".to_string()
}

/// 开设备熔断（r86，docs/75）：上一轮在打开 GPU 设备/建管线时死掉，
/// `<files>/gpu-open.lock` 会留到这次启动。把现场改名留证，写一份持久的
/// `gpu-disabled.flag`，本轮及以后都不再碰设备，预览与导出走 CPU——不让
/// Mali 驱动把每次启动都变成一次崩溃。用户要重试 GPU 时删 flag 再启动
/// （HUD“重试 GPU”做的就是这件事）。
#[cfg(target_env = "ohos")]
fn check_device_open_marker() {
    let dir = default_dir();
    let compat = format!("{dir}/gpu-disabled.flag");
    // 设置页的开关（r87，docs/77）：official `settings.json` 里
    // `drawInSoftware` 为真时，这一轮也不碰设备。它是用户自己的选择，
    // 也是从熔断里出来的正式入口。
    if concat::draws_in_software_here() {
        concat_render::gpu::disable_device_open();
        log::warn!(
            "gpu: the setting to draw on the GPU is off; this launch draws on the CPU (Settings > General)"
        );
    }
    // 持久标记优先：上一次已经判定过这台设备的驱动不稳，后续启动直接兼容
    // 模式，不再等锁出现。日志里重复给出来源，方便从崩溃报告对上时间。
    if let Ok(note) = std::fs::read_to_string(&compat) {
        concat_render::gpu::disable_device_open();
        log::warn!(
            "gpu: compatibility mode is on from an earlier crash ({note}); this launch draws on the CPU until {compat} is removed"
        );
    }
    let lock = format!("{dir}/gpu-open.lock");
    let Ok(text) = std::fs::read_to_string(&lock) else {
        return;
    };
    let millis = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|elapsed| elapsed.as_millis())
        .unwrap_or(0);
    // 这一轮死在开设备：结论也写进 settings.json，设置页的“使用 GPU 绘制”
    // 显示为关，用户从正式界面就能回到 GPU（r87）。
    concat::note_start_died_opening_device();
    // 锁是谁留下的：同一时刻之后有崩溃报告，就是崩溃（信号处理器写过
    // `<crash>/<ts>-sig*.txt`）；没有报告，就是外部强杀、重启或断电。
    let origin = lock_origin(&text, &dir);
    let died = format!("{dir}/gpu-open-died-{millis}.txt");
    // 证据文件自己带结论：日志环只有 200 行，启动时的 warn 可能被后续 wgpu
    // 日志挤掉；这个文件不依赖日志，读一次就知道本轮为什么走了 CPU。
    let evidence = format!(
        "{text}decision=CPU\npersist=yes\norigin={origin}\nreason=the last launch died while opening a device\n"
    );
    if let Err(error) = std::fs::write(&died, evidence) {
        log::warn!("gpu: could not write the safe-start evidence {died}: {error}");
    }
    let flag = format!(
        "since={millis}\nsource={died}\norigin={origin}\nreason=the last launch died while opening a device\n"
    );
    if let Err(error) = std::fs::write(&compat, flag) {
        log::warn!("gpu: could not write the compatibility flag {compat}: {error}");
    }
    let _ = std::fs::remove_file(&lock);
    concat_render::gpu::disable_device_open();
    log::warn!(
        "gpu: the last launch died while opening a device ({text}); GPU stays on the CPU until {compat} is removed; evidence={died}; origin={origin}"
    );
}

/// 锁是谁留下的：同一时刻之后有崩溃报告，说明是崩溃；没有报告，就是
/// 外部强杀、重启或断电（`unclean`）。信号处理器的现场以秒时间戳开头
/// （`<ts>-sig6.txt`，栈上只调 `libc::time`）；panic hook 用毫秒
/// （`<ts>-panic.txt`），比较前统一到毫秒。
#[cfg(target_env = "ohos")]
fn lock_origin(text: &str, dir: &str) -> &'static str {
    let time: u128 = text
        .split_whitespace()
        .find_map(|word| word.strip_prefix("time="))
        .and_then(|value| value.parse().ok())
        .unwrap_or(0);
    let Ok(entries) = std::fs::read_dir(std::path::Path::new(dir).join("crash")) else {
        return "unclean";
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        let Some(mut stamp) = name
            .split('-')
            .next()
            .and_then(|stamp| stamp.parse::<u128>().ok())
        else {
            continue;
        };
        // The signal handler writes `<epoch seconds>-sigN.txt` (stack-only,
        // `libc::time`); the panic hook and the session lock use milliseconds.
        // A signal in the same second as the lock is still newer than it, so
        // treat a seconds stamp as the end of that second.
        if stamp < 10_000_000_000 {
            stamp = stamp * 1000 + 999;
        }
        if stamp > time && name.ends_with(".txt") {
            // `crash::scan()` also renames the dead session's `session.lock`
            // to `<now>-unclean.txt` at this launch - its stamp is newer than
            // the GPU lock by definition, but it is the record of the kill,
            // not a crash. Only the signal handler (`-sigN`) and the panic
            // hook (`-panic`) write a stack that can explain a device death.
            if name.contains("-sig") || name.contains("-panic") {
                return "crash";
            }
        }
    }
    "unclean"
}

#[cfg(not(target_env = "ohos"))]
fn check_device_open_marker() {}

/// 离屏渲染一帧到 PNG，返回尺寸/耗时/文件信息。用于 M0 的像素证据。
#[napi]
pub fn ui_probe(dir: String, width: u32, height: u32, scale: f64) -> String {
    let started = Instant::now();
    let backend = match i_slint_backend_ohos::init(width, height, scale as f32) {
        Ok(backend) => backend,
        Err(error) => return format!("init 失败：{error}"),
    };
    let fonts = register_fonts();

    let ui = match ProbeWindow::new() {
        Ok(ui) => ui,
        Err(error) => return format!("组件创建失败：{error}"),
    };
    ui.set_clock("2026-11-27 19:00".into());
    ui.set_progress(0.42);
    ui.set_frames(1);
    ui.set_info(
        format!(
            "{width}×{height} px @{scale:.3} · {:.0}×{:.0} vp",
            width as f32 / scale as f32,
            height as f32 / scale as f32
        )
        .into(),
    );
    ui.set_perf("offline probe".into());
    if let Err(error) = ui.show() {
        return format!("show 失败：{error}");
    }

    let Some(rgba) = backend.render_rgba() else {
        return "首帧没有渲染请求".to_string();
    };
    let elapsed = started.elapsed();

    let dir = if dir.is_empty() { default_dir() } else { dir };
    let path = format!("{dir}/slint-probe-{width}x{height}.png");
    let file = match std::fs::File::create(&path) {
        Ok(file) => file,
        Err(error) => return format!("建文件失败 {path}: {error}"),
    };
    let mut encoder = png::Encoder::new(file, width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let mut writer = match encoder.write_header() {
        Ok(writer) => writer,
        Err(error) => return format!("写 PNG 头失败：{error}"),
    };
    if let Err(error) = writer.write_image_data(&rgba) {
        return format!("写 PNG 数据失败：{error}");
    }
    drop(writer);

    let bytes = std::fs::metadata(&path).map(|m| m.len()).unwrap_or(0);
    let mut out = String::new();
    out.push_str(&format!(
        "ok {width}x{height} scale={scale} rgba={} bytes={bytes} render_ms={:.1} total_ms={:.1}\n",
        rgba.len(),
        elapsed.as_secs_f64() * 1000.0,
        started.elapsed().as_secs_f64() * 1000.0
    ));
    out.push_str(&format!("fonts: {fonts}\n"));
    out.push_str(&format!("png: {path}\n"));
    out
}

/// 把探针 UI 挂到 XComponent 上，取 surfaceId 后起渲染线程，立即返回。
#[napi]
pub fn ui_open(surface_id: String, width: u32, height: u32, scale: f64) -> String {
    if RUNNING.swap(true, Ordering::SeqCst) {
        return "已经在运行".to_string();
    }
    let id: u64 = match surface_id.trim().parse() {
        Ok(id) => id,
        Err(error) => {
            RUNNING.store(false, Ordering::SeqCst);
            return format!("surfaceId 不是十进制：{surface_id} ({error})");
        }
    };
    std::thread::spawn(move || {
        let backend = match i_slint_backend_ohos::init(width, height, scale as f32) {
            Ok(backend) => backend,
            Err(error) => {
                set_error(format!("init: {error}"));
                RUNNING.store(false, Ordering::SeqCst);
                return;
            }
        };
        let fonts = register_fonts();
        log::info!("concat-ohos: {fonts}");

        let ui = match ProbeWindow::new() {
            Ok(ui) => ui,
            Err(error) => {
                set_error(format!("component: {error}"));
                RUNNING.store(false, Ordering::SeqCst);
                return;
            }
        };
        ui.set_clock("--:--".into());
        ui.set_info(
            format!(
                "{width}×{height} px @{scale:.3} · {:.0}×{:.0} vp",
                width as f32 / scale as f32,
                height as f32 / scale as f32
            )
            .into(),
        );
        ui.set_perf("starting".into());
        if let Err(error) = ui.show() {
            set_error(format!("show: {error}"));
            RUNNING.store(false, Ordering::SeqCst);
            return;
        }

        #[cfg(all(target_os = "linux", target_env = "ohos"))]
        let mut surface =
            match i_slint_backend_ohos::native_window::NativeSurface::new(id, width, height) {
                Ok(surface) => surface,
                Err(error) => {
                    set_error(format!("surface: {error}"));
                    RUNNING.store(false, Ordering::SeqCst);
                    return;
                }
            };

        let weak = ui.as_weak();
        let progress_timer = slint::Timer::default();
        progress_timer.start(
            slint::TimerMode::Repeated,
            Duration::from_millis(16),
            move || {
                let Some(ui) = weak.upgrade() else { return };
                let frames = FRAMES.load(Ordering::Relaxed) + 1;
                ui.set_frames(frames as i32);
                ui.set_progress((frames % 120) as f32 / 120.0);
            },
        );
        let clock_weak = ui.as_weak();
        let clock_timer = slint::Timer::default();
        let mut last_frames = 0u64;
        clock_timer.start(
            slint::TimerMode::Repeated,
            Duration::from_millis(500),
            move || {
                let Some(ui) = clock_weak.upgrade() else {
                    return;
                };
                let now = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .unwrap_or_default();
                let seconds = now.as_secs();
                ui.set_clock(
                    format!(
                        "{:02}:{:02}:{:02}",
                        (seconds / 3600) % 24,
                        (seconds / 60) % 60,
                        seconds % 60
                    )
                    .into(),
                );
                let frames = FRAMES.load(Ordering::Relaxed);
                let fps = (frames.saturating_sub(last_frames) * 2) as f64;
                FPS_CENTI.store((fps * 100.0) as u64, Ordering::Relaxed);
                last_frames = frames;
                let frame_ms = FRAME_MS_CENTI.load(Ordering::Relaxed) as f64 / 100.0;
                ui.set_perf(format!("{fps:.1} fps · {frame_ms:.1} ms/frame").into());
            },
        );

        let result = backend.run(move |renderer| {
            #[cfg(all(target_os = "linux", target_env = "ohos"))]
            {
                let started = Instant::now();
                match surface.present(renderer) {
                    Ok(()) => {
                        FRAMES.fetch_add(1, Ordering::Relaxed);
                        FRAME_MS_CENTI.store(
                            (started.elapsed().as_secs_f64() * 100_000.0) as u64,
                            Ordering::Relaxed,
                        );
                    }
                    Err(error) => {
                        let fails = PRESENT_FAILS.fetch_add(1, Ordering::Relaxed) + 1;
                        if fails <= 3 {
                            set_error(format!("present: {error}"));
                            log::warn!("concat-ohos present: {error}");
                        }
                    }
                }
            }
        });
        if let Err(error) = result {
            set_error(format!("event loop: {error}"));
        }
        drop((progress_timer, clock_timer));
        RUNNING.store(false, Ordering::SeqCst);
    });
    format!("已启动 surface {id} {width}x{height} scale={scale}")
}

/// 启动官方 concat 前端（R1-GL：femtovg + EGL，直接画到 surface）。
#[napi]
pub fn ui_open_official_gl(surface_id: String, width: u32, height: u32, scale: f64) -> String {
    if RUNNING.swap(true, Ordering::SeqCst) {
        return "已经在运行".to_string();
    }
    let id: u64 = match surface_id.trim().parse() {
        Ok(id) => id,
        Err(error) => {
            RUNNING.store(false, Ordering::SeqCst);
            return format!("surfaceId 不是十进制：{surface_id} ({error})");
        }
    };
    FRAMES.store(0, Ordering::Relaxed);
    PRESENT_FAILS.store(0, Ordering::Relaxed);
    FPS_CENTI.store(0, Ordering::Relaxed);
    FRAME_MS_CENTI.store(0, Ordering::Relaxed);
    SURFACE_BINDS.store(0, Ordering::Relaxed);
    SURFACE_EVENTS.store(0, Ordering::Relaxed);
    i_slint_backend_ohos::input::reset_stats();
    i_slint_backend_ohos::metrics::reset();
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    i_slint_backend_ohos::gl::reset_surface_stats();
    if let Ok(mut slot) = LAST_ERROR.lock() {
        *slot = None;
    }

    std::thread::spawn(move || {
        let root = default_dir();
        // SAFETY: called before the official engine starts its worker threads.
        unsafe {
            std::env::set_var("HOME", &root);
            std::env::set_var("XDG_CONFIG_HOME", &root);
            std::env::set_var("XDG_DATA_HOME", &root);
        }
        concat::open_logging(Some(Box::new(RingLog)));
        // ONNX Runtime：人声分离/抠像的第一道门（r131）。
        prepare_onnx();
        // 开设备熔断（r86）：先看上一轮有没有死在 GPU 打开阶段，再开始出图。
        check_device_open_marker();
        // 官方 pick_folder 的平台钩子：ArkTS 选择器 + 同步回信（docs/67）。
        concat::install_folder_picker(Box::new(picker::pick_folder));
        // 媒体库 Import：ArkTS 多选文件 → 沙箱副本 → 回信（docs/70）。
        concat::install_files_picker(Box::new(picker::pick_files));
        // 导出 Browse 选外部目录：成片写完后交给 ArkTS 拷过去（docs/70）。
        concat::install_export_publisher(Box::new(picker::publish_export));
        // 外部链接：GitHub 卡片与报告页的「在浏览器打开」交给 ArkTS（r152）。
        concat::install_link_opener(Box::new(picker::open_link));
        // 系统 TTS：官方 speech 引擎的「手机自己的声音」走 Core Speech Kit（r129）。
        tts::install();
        // 旁白录制：官方 record 的麦克风走 ArkTS AudioCapturer（r130）。
        audio::install();
        // 崩溃兜底：panic 与启动失败都要留现场（r83）。
        let previous_hook = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            log::error!("concat-ohos panic: {info}");
            let path = crash::report_panic(&info.to_string());
            log::error!("concat-ohos crash report: {path}");
            previous_hook(info);
        }));

        #[cfg(all(target_os = "linux", target_env = "ohos"))]
        let window = {
            let native = match i_slint_backend_ohos::native_window::NativeWindowHandle::new(
                id, width, height,
            ) {
                Ok(native) => native,
                Err(error) => {
                    set_error(format!("surface: {error}"));
                    RUNNING.store(false, Ordering::SeqCst);
                    return;
                }
            };
            // 首个 surface 与 CPU 路径同一套代际语义：created/changed/destroyed 都走这里。
            update_surface(Some((id, width, height)));
            let generation = SURFACE_REQUEST
                .lock()
                .map(|slot| slot.generation)
                .unwrap_or(0);
            let surface_source = move || {
                SURFACE_REQUEST
                    .lock()
                    .map(|slot| (slot.generation, slot.current))
                    .unwrap_or((0, None))
            };
            let (window, info) = match i_slint_backend_ohos::gl::init(
                native,
                width,
                height,
                scale as f32,
                generation,
                surface_source,
                move |elapsed_us| {
                    FRAMES.fetch_add(1, Ordering::Relaxed);
                    FRAME_MS_CENTI.store(elapsed_us / 10, Ordering::Relaxed);
                    concat::window_drew();
                },
            ) {
                Ok(result) => result,
                Err(error) => {
                    set_error(format!("gl: {error}"));
                    log::error!("concat-ohos gl: {error}");
                    RUNNING.store(false, Ordering::SeqCst);
                    return;
                }
            };
            // shared_collection() 依赖已安装的 Slint 平台，必须在 gl::init 之后。
            let fonts = register_fonts();
            concat::set_ui_renderer_info("Femtovg / OpenGL ES", &info);
            log::info!("concat-ohos gl: {info} · {fonts}");
            if let Ok(mut slot) = FONT_STATUS.lock() {
                *slot = Some(format!("{fonts} | {info}"));
            }
            window.set_ime_handler(input::emit_ime);
            window
        };

        #[cfg(all(target_os = "linux", target_env = "ohos"))]
        let _ = &window;

        let stats_timer = slint::Timer::default();
        let mut last_frames = 0u64;
        stats_timer.start(
            slint::TimerMode::Repeated,
            Duration::from_millis(500),
            move || {
                let frames = FRAMES.load(Ordering::Relaxed);
                FPS_CENTI.store(
                    (frames.saturating_sub(last_frames) * 200) as u64,
                    Ordering::Relaxed,
                );
                last_frames = frames;
                // 媒体会话（r148）：工程名/播放头/时长每 500ms 采一次，
                // ArkTS 的 AVSession 每秒读一次。窗口线程上直接读 Studio。
                concat::media_session::sample();
            },
        );

        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(concat::run));
        let result = match result {
            Ok(result) => result,
            Err(_) => {
                set_error("official ui panicked (see files/crash)");
                RUNNING.store(false, Ordering::SeqCst);
                return;
            }
        };
        drop(stats_timer);
        if let Err(error) = &result {
            set_error(format!("official ui: {error}"));
            concat::report_startup_failure(error);
        }
        RUNNING.store(false, Ordering::SeqCst);
    });
    format!("已启动官方 UI(GL) surface {id} {width}x{height} scale={scale}")
}

/// 在 NAPI 模块注册阶段取得 ArkUI 注入的 XComponent 原生对象。
#[napi(module_exports)]
pub fn capture_xcomponent(env: Env, exports: Object) {
    input::capture(env, exports);
}

/// 把已捕获的 XComponent 注册到 ArkUI 输入回调。
#[napi]
pub fn ui_attach_input() -> Result<String> {
    input::attach()
}

#[napi]
pub fn ui_attach_ime(callback: napi_ohos::bindgen_prelude::Function<'static>) -> Result<String> {
    input::attach_ime(callback)
}

#[napi]
pub fn ui_detach_ime() -> String {
    input::detach_ime();
    "IME callback detached".to_string()
}

#[napi]
pub fn ui_ime_event(action: i32, text: String, start: i32, end: i32) -> Result<()> {
    input::ime_event(action, text, start, end)
}

#[napi]
pub fn ui_key_event(event_type: i32, code: i32, timestamp_ns: i64) {
    input::arkts_key_event(event_type, code, timestamp_ns);
}

/// 注册 ArkTS 侧的系统文件夹选择器；官方 pick_folder 会同步等它的回信。
#[napi]
pub fn ui_attach_picker(callback: napi_ohos::bindgen_prelude::Function<'static>) -> Result<String> {
    picker::attach(callback)
}

/// ArkTS 选择器回信：选中目录的沙箱路径，空串表示取消。
#[napi]
pub fn ui_picker_result(path: String) -> String {
    picker::result(path);
    "picker result recorded".to_string()
}

/// 注册 ArkTS 侧的文件选择器：媒体库 Import 会用它。
#[napi]
pub fn ui_attach_files_picker(
    callback: napi_ohos::bindgen_prelude::Function<'static>,
) -> Result<String> {
    picker::attach_files(callback)
}

/// 注册 ArkTS 侧的浏览器桥：`platform::open_link` 把地址投给它，
/// 由 ArkTS 起一个 viewData 的 want（GitHub 卡片、报告页都用）。
#[napi]
pub fn ui_attach_link_opener(
    callback: napi_ohos::bindgen_prelude::Function<'static>,
) -> Result<String> {
    picker::attach_link(callback)
}

/// ArkTS 文件选择器回信：请求 id 与沙箱里的素材副本。
#[napi]
pub fn ui_files_result(id: u32, paths: Vec<String>) -> String {
    let count = paths.len();
    picker::files_result(id, paths);
    format!("files result recorded: {count}")
}

/// 拷贝完成后打开工程：官方 pick_folder 已经回空，这里走独立入口（docs/70）。
#[napi]
pub fn ui_open_project_at(path: String) -> String {
    let target = path.clone();
    concat::open_project_later(path);
    format!("open project queued: {target}")
}

/// 崩溃兜底（r83）：安装信号处理器 → 扫描上次未正常退出的现场 → 写本次会话标记。
#[napi]
pub fn ui_crash_boot(dir: String) -> String {
    let install = crash::install(&dir);
    let scan = crash::scan();
    let session = crash::begin_session();
    format!("{install} | {scan} | {session}")
}

/// 自测：HUD 的“崩溃测试”按钮触发一次受控崩溃（只用于验收信号处理器）。
#[napi]
pub fn ui_test_crash(kind: String) -> String {
    crash::test_crash(&kind)
}

/// 双指捏合夹具：`uitest`/`uinput` 都注不进两个点，直接把两根手指喂进
/// 输入队列，走真实的 Slint 手势链路（docs/80）。坐标是物理像素。
#[napi]
pub fn ui_test_pinch(x1: f64, y1: f64, x2: f64, y2: f64, steps: u32) -> String {
    input::test_pinch(x1, y1, x2, y2, steps)
}

/// 崩溃报告诊断开关：true 时报告附整份 maps（默认只写模块表）。
#[napi]
pub fn ui_crash_full_maps(enabled: bool) -> String {
    crash::set_full_maps(enabled)
}

/// 注册 ArkTS 侧导出落盘器：成片写完以后由它拷到导出页选的目录。
#[napi]
pub fn ui_attach_export_publisher(
    callback: napi_ohos::bindgen_prelude::Function<'static>,
) -> Result<String> {
    picker::attach_export(callback)
}

/// 导出页 Browse 选中外部目录后，把发布器置为待命。
#[napi]
pub fn ui_set_export_target(armed: bool) -> String {
    concat::set_ohos_export_target(armed);
    format!("export target armed: {armed}")
}

/// ArkTS 拷完成片后回信：`ok` 与最终位置/原因。
#[napi]
pub fn ui_publish_result(ok: bool, message: String) -> String {
    picker::publish_result(ok, message.clone());
    format!("export publish recorded: {ok} {message}")
}

/// 注册 ArkTS 侧的系统 TTS；官方 speech 引擎的「手机声音」会同步等回信。
#[napi]
pub fn ui_attach_tts(callback: napi_ohos::bindgen_prelude::Function<'static>) -> Result<String> {
    tts::attach(callback)
}

/// ArkTS 写完旁白 WAV（或失败）后回信。
#[napi]
pub fn ui_tts_result(request_id: u32, ok: bool, message: String) -> String {
    tts::result(request_id, ok, message);
    format!("tts result recorded: {ok}")
}

/// 注册 ArkTS 侧的麦克风；官方 record 的旁白录制同步等回信。
#[napi]
pub fn ui_attach_audio(callback: napi_ohos::bindgen_prelude::Function<'static>) -> Result<String> {
    audio::attach(callback)
}

/// ArkTS 开好麦克风（或失败）后回信；rate 是设备采样率。
#[napi]
pub fn ui_audio_opened(id: u32, ok: bool, message: String, rate: u32) -> String {
    audio::opened(id, ok, message, rate);
    format!("audio opened recorded: {ok}")
}

/// ArkTS 建好一条 take 的文件后回信。
#[napi]
pub fn ui_audio_begin(id: u32, ok: bool, message: String) -> String {
    audio::begun(id, ok, message);
    format!("audio begin recorded: {ok}")
}

/// ArkTS 写完 take 的 WAV 后回信。
#[napi]
pub fn ui_audio_finished(id: u32, ok: bool, message: String, seconds: f64) -> String {
    audio::finished(id, ok, message, seconds);
    format!("audio finished recorded: {ok}")
}

/// ArkTS 每块采样的电平/时长。
#[napi]
pub fn ui_audio_level(
    id: u32,
    peak: f64,
    rms: f64,
    clipped: bool,
    seconds: f64,
    heard: bool,
) -> String {
    audio::level(id, peak as f32, rms as f32, clipped, seconds, heard);
    "audio level recorded".to_string()
}

/// 采集中途出错。
#[napi]
pub fn ui_audio_error(id: u32, message: String) -> String {
    audio::error(id, message);
    "audio error recorded".to_string()
}

/// 系统主题：ArkTS 在开窗前与每次系统配置变化时调用（r144）。没在设置里
/// 手选过主题时，窗口跟随系统；选过就以设置为准。
#[napi]
pub fn ui_system_dark(dark: bool) -> String {
    concat::set_system_dark(dark);
    format!("system theme recorded: dark={dark}")
}

/// 系统语言（r150）：ArkTS 从 `Configuration.locale` 读到的语言码，开窗前送
/// 一次；首次打开时界面就用设备的语言，设置里手选的语言此后优先。
#[napi]
pub fn ui_system_locale(locale: String) -> String {
    concat::set_system_locale(&locale);
    format!("system locale recorded: {locale}")
}

/// 系统字体缩放（r145）：ArkTS 从 `Configuration.fontSizeScale` 读到的倍数，
/// 启动时与每次配置变化时送进来；设置里手选的百分比优先（docs/135）。
#[napi]
pub fn ui_system_font_scale(scale: f64) -> String {
    concat::set_system_ui_scale(scale as f32);
    format!("system font scale recorded: {scale}")
}

/// 媒体会话状态（r148）：工程名、播放头、时长、是否在播，JSON。ArkTS 每秒
/// 读一次，写进系统的 AVSession 播控卡片。
#[napi]
pub fn ui_media_state() -> String {
    concat::media_session::json()
}

/// 媒体会话命令（r148）：`play`/`pause`/`toggle`/`stop`；`seek` 的 `value`
/// 是毫秒。命令回到窗口线程，走官方自己的播放/暂停/跳转。
#[napi]
pub fn ui_media_command(action: String, value: f64) -> String {
    concat::media_session::command(action.clone(), value);
    format!("media command queued: {action}")
}

/// 测试钩子（r144）：忘掉设置里手选的主题，回到跟随系统。只在
/// `files/theme-follow-test.flag` 存在时由 UiProbe 调一次。
#[napi]
pub fn ui_theme_follow_test() -> String {
    concat::forget_theme_choice();
    "theme choice forgotten; following the system".to_string()
}

/// 分享日志：Settings 的「Share the log」把本轮与上一轮的日志交给
/// Share Kit。ArkTS 拉起系统分享面板，Rust 立即返回（r144）。
type LogShareJsArgs = FnArgs<(Vec<String>,)>;
type LogShareCallback =
    ThreadsafeFunction<LogShareJsArgs, Unknown<'static>, LogShareJsArgs, Status, false>;

static LOG_SHARE_CALLBACK: Mutex<Option<LogShareCallback>> = Mutex::new(None);

#[napi]
pub fn ui_attach_log_sharer(callback: Function<'static>) -> Result<String> {
    let callback: LogShareCallback = callback
        .build_threadsafe_function::<LogShareJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = LOG_SHARE_CALLBACK.lock() {
        *slot = Some(callback);
    }
    concat::install_log_sharer(Box::new(|files| {
        let paths: Vec<String> = files
            .iter()
            .map(|path| path.to_string_lossy().into_owned())
            .collect();
        let posted = LOG_SHARE_CALLBACK.lock().ok().and_then(|callback| {
            callback.as_ref().map(|callback| {
                callback.call(
                    FnArgs::from((paths.clone(),)),
                    ThreadsafeFunctionCallMode::NonBlocking,
                )
            })
        });
        if posted == Some(Status::Ok) {
            Ok(())
        } else {
            log::warn!("concat-ohos share: no ArkTS share callback, the log stays in the sandbox");
            Err("the system share sheet is not attached".to_string())
        }
    }));
    log::info!("concat-ohos share: ArkTS log sharer registered");
    Ok("ArkTS log sharer registered".to_string())
}

/// 分享成片：导出完成页的 Share 把成片交给 Share Kit。ArkTS 拉起系统
/// 分享面板，Rust 立即返回（r146，docs/50 §7.1 #10）。
type ExportShareJsArgs = FnArgs<(String,)>;
type ExportShareCallback =
    ThreadsafeFunction<ExportShareJsArgs, Unknown<'static>, ExportShareJsArgs, Status, false>;

static EXPORT_SHARE_CALLBACK: Mutex<Option<ExportShareCallback>> = Mutex::new(None);

#[napi]
pub fn ui_attach_export_sharer(callback: Function<'static>) -> Result<String> {
    let callback: ExportShareCallback = callback
        .build_threadsafe_function::<ExportShareJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = EXPORT_SHARE_CALLBACK.lock() {
        *slot = Some(callback);
    }
    concat::install_export_sharer(Box::new(|path| {
        let path = path.to_string_lossy().into_owned();
        let posted = EXPORT_SHARE_CALLBACK.lock().ok().and_then(|callback| {
            callback.as_ref().map(|callback| {
                callback.call(
                    FnArgs::from((path.clone(),)),
                    ThreadsafeFunctionCallMode::NonBlocking,
                )
            })
        });
        if posted == Some(Status::Ok) {
            Ok(())
        } else {
            log::warn!("concat-ohos share: no ArkTS export share callback; the file stays put");
            Err("the system share sheet is not attached".to_string())
        }
    }));
    log::info!("concat-ohos share: ArkTS export sharer registered");
    Ok("ArkTS export sharer registered".to_string())
}

/// 保存成片到图库：导出完成页的 Save to gallery 拉起 PhotoAccessHelper
/// 授权弹窗，ArkTS 写入后记日志；Rust 立即返回（r147，docs/50 §7.1 #11）。
type GallerySaveJsArgs = FnArgs<(String,)>;
type GallerySaveCallback =
    ThreadsafeFunction<GallerySaveJsArgs, Unknown<'static>, GallerySaveJsArgs, Status, false>;

static GALLERY_SAVE_CALLBACK: Mutex<Option<GallerySaveCallback>> = Mutex::new(None);

#[napi]
pub fn ui_attach_gallery_saver(callback: Function<'static>) -> Result<String> {
    let callback: GallerySaveCallback = callback
        .build_threadsafe_function::<GallerySaveJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = GALLERY_SAVE_CALLBACK.lock() {
        *slot = Some(callback);
    }
    concat::install_export_gallery_saver(Box::new(|path| {
        let path = path.to_string_lossy().into_owned();
        let posted = GALLERY_SAVE_CALLBACK.lock().ok().and_then(|callback| {
            callback.as_ref().map(|callback| {
                callback.call(
                    FnArgs::from((path.clone(),)),
                    ThreadsafeFunctionCallMode::NonBlocking,
                )
            })
        });
        if posted == Some(Status::Ok) {
            Ok(())
        } else {
            log::warn!("concat-ohos gallery: no ArkTS gallery callback; the file stays put");
            Err("the gallery is not attached".to_string())
        }
    }));
    log::info!("concat-ohos gallery: ArkTS gallery saver registered");
    Ok("ArkTS gallery saver registered".to_string())
}

/// Phase 6 原生壳：ArkTS 注册 JSON 事件回调，Rust 把浮层的打开/关闭/快照
/// 推过去（r156）。事件只是文本，ArkTS 解析后画自己的页面。
type ShellJsArgs = FnArgs<(String,)>;
type ShellCallback = ThreadsafeFunction<ShellJsArgs, Unknown<'static>, ShellJsArgs, Status, false>;

static SHELL_CALLBACK: Mutex<Option<ShellCallback>> = Mutex::new(None);

#[napi]
pub fn ui_attach_shell(callback: Function<'static>) -> Result<String> {
    let callback: ShellCallback = callback
        .build_threadsafe_function::<ShellJsArgs>()
        .callee_handled::<false>()
        .build_callback(|context| Ok(context.value))?;
    if let Ok(mut slot) = SHELL_CALLBACK.lock() {
        *slot = Some(callback);
    }
    concat::shell::install_emitter(Box::new(|event| {
        let posted = SHELL_CALLBACK.lock().ok().and_then(|callback| {
            callback.as_ref().map(|callback| {
                callback.call(
                    FnArgs::from((event,)),
                    ThreadsafeFunctionCallMode::NonBlocking,
                )
            })
        });
        if posted != Some(Status::Ok) {
            log::warn!("concat-ohos shell: event dropped, no ArkTS callback");
        }
    }));
    log::info!("concat-ohos shell: ArkTS event callback registered");
    Ok("ArkTS shell callback registered".to_string())
}

/// `hybrid`：Slint 画编辑器，原生浮层画设置/文档/报告；`slint`：全部回退。
#[napi]
pub fn ui_shell_set_mode(mode: String) -> String {
    concat::shell::set_mode(&mode)
}

/// 浮层里的一次选择：转成 SettingsMsg/InfoMsg，在 Slint 线程上应用。
#[napi]
pub fn ui_shell_dispatch(action: String, payload: String) -> String {
    concat::shell::dispatch(action, payload)
}

/// 原生壳的快捷键捕获：ArkTS 送来物理键的 keyCode 与修饰键状态。
/// 键码走平台同一张表（`key_code_from_arkts` → `key_from_ohos`）换成
/// 文本，再由 `capture_chord` 按编辑器同一条规则绑定。
#[napi]
pub fn ui_shell_key(code: i32, shift: bool, alt: bool, control: bool, meta: bool) -> String {
    // ArkUI 的 keyCode 在新版本直接给 OHOS 键值（2017 = A），旧版本给
    // Linux 键位（30 = A）。小的走平台映射表，大的原样交给键表。
    let code = if (1..=100).contains(&code) {
        i_slint_backend_ohos::input::key_code_from_arkts(code).unwrap_or(code)
    } else {
        code
    };
    let text = i_slint_backend_ohos::input::key_from_ohos(
        code,
        shift,
        i_slint_backend_ohos::input::caps_lock(),
    );
    match text {
        Some(text) => concat::shell::capture_chord(text.to_string(), shift, alt, control, meta),
        None => "unmapped".to_string(),
    }
}

/// 从 ArkTS 侧打开浮层（HUD 自测用），与 Slint 入口走同一条消息路径。
#[napi]
pub fn ui_shell_open(kind: String, page: i32) -> String {
    concat::shell::open_from_shell(&kind, page)
}

/// 启动官方 concat 前端；平台窗口与呈现仍由 i-slint-backend-ohos 提供。
#[napi]
pub fn ui_open_official(surface_id: String, width: u32, height: u32, scale: f64) -> String {
    if RUNNING.swap(true, Ordering::SeqCst) {
        return "已经在运行".to_string();
    }
    let id: u64 = match surface_id.trim().parse() {
        Ok(id) => id,
        Err(error) => {
            RUNNING.store(false, Ordering::SeqCst);
            return format!("surfaceId 不是十进制：{surface_id} ({error})");
        }
    };
    FRAMES.store(0, Ordering::Relaxed);
    PRESENT_FAILS.store(0, Ordering::Relaxed);
    FPS_CENTI.store(0, Ordering::Relaxed);
    FRAME_MS_CENTI.store(0, Ordering::Relaxed);
    SURFACE_BINDS.store(0, Ordering::Relaxed);
    SURFACE_EVENTS.store(0, Ordering::Relaxed);
    i_slint_backend_ohos::input::reset_stats();
    i_slint_backend_ohos::metrics::reset();
    if let Ok(mut slot) = LAST_ERROR.lock() {
        *slot = None;
    }

    std::thread::spawn(move || {
        let root = default_dir();
        // SAFETY: called before the official engine starts its worker threads.
        unsafe {
            std::env::set_var("HOME", &root);
            std::env::set_var("XDG_CONFIG_HOME", &root);
            std::env::set_var("XDG_DATA_HOME", &root);
        }
        concat::open_logging(Some(Box::new(RingLog)));
        // ONNX Runtime：人声分离/抠像的第一道门（r131）。
        prepare_onnx();
        concat::install_folder_picker(Box::new(picker::pick_folder));
        concat::install_files_picker(Box::new(picker::pick_files));
        concat::install_export_publisher(Box::new(picker::publish_export));
        concat::install_link_opener(Box::new(picker::open_link));
        let previous_hook = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            log::error!("concat-ohos panic: {info}");
            let path = crash::report_panic(&info.to_string());
            log::error!("concat-ohos crash report: {path}");
            previous_hook(info);
        }));
        let backend = match i_slint_backend_ohos::init(width, height, scale as f32) {
            Ok(backend) => backend,
            Err(error) => {
                set_error(format!("init: {error}"));
                RUNNING.store(false, Ordering::SeqCst);
                return;
            }
        };
        backend.set_ime_handler(input::emit_ime);
        let fonts = register_fonts();
        concat::set_ui_renderer_info("Slint Software", "CPU rasteriser · OHNativeWindow");
        log::info!("concat-ohos: {fonts}");
        // 首个 surface 交给 presenter 建原生窗口：created/changed/destroyed 走同一条路径，
        // 重建逻辑只有一份。
        update_surface(Some((id, width, height)));

        #[cfg(all(target_os = "linux", target_env = "ohos"))]
        {
            let mut surface: Option<i_slint_backend_ohos::native_window::NativeSurface> = None;
            let mut generation = 0u64;
            backend.set_presenter(move |renderer| {
                let request = SURFACE_REQUEST.lock().map(|slot| *slot).unwrap_or_default();
                if request.generation != generation {
                    generation = request.generation;
                    surface = match request.current {
                        Some((surface_id, surface_width, surface_height)) => {
                            match i_slint_backend_ohos::native_window::NativeSurface::new(
                                surface_id,
                                surface_width,
                                surface_height,
                            ) {
                                Ok(created) => {
                                    let binds = SURFACE_BINDS.fetch_add(1, Ordering::Relaxed) + 1;
                                    log::info!(
                                        "concat-ohos: surface {surface_id} {surface_width}x{surface_height} bound (#{binds})"
                                    );
                                    i_slint_backend_ohos::request_resize(
                                        surface_width,
                                        surface_height,
                                    );
                                    Some(created)
                                }
                                Err(error) => {
                                    set_error(format!("surface: {error}"));
                                    log::warn!("concat-ohos surface: {error}");
                                    None
                                }
                            }
                        }
                        None => None,
                    };
                }
                let Some(surface) = surface.as_mut() else {
                    i_slint_backend_ohos::metrics::record_present_skip();
                    return;
                };
                let started = Instant::now();
                match surface.present(renderer) {
                    Ok(()) => {
                        FRAMES.fetch_add(1, Ordering::Relaxed);
                        let elapsed_us = started.elapsed().as_micros() as u64;
                        FRAME_MS_CENTI.store(elapsed_us / 10, Ordering::Relaxed);
                        i_slint_backend_ohos::metrics::record_frame(elapsed_us);
                        concat::window_drew();
                    }
                    Err(error) => {
                        let fails = PRESENT_FAILS.fetch_add(1, Ordering::Relaxed) + 1;
                        if fails <= 3 {
                            set_error(format!("present: {error}"));
                            log::warn!("concat-ohos present: {error}");
                        }
                    }
                }
            });
        }

        let stats_timer = slint::Timer::default();
        let mut last_frames = 0u64;
        stats_timer.start(
            slint::TimerMode::Repeated,
            Duration::from_millis(500),
            move || {
                let frames = FRAMES.load(Ordering::Relaxed);
                FPS_CENTI.store(
                    (frames.saturating_sub(last_frames) * 200) as u64,
                    Ordering::Relaxed,
                );
                last_frames = frames;
                // 媒体会话（r148）：工程名/播放头/时长每 500ms 采一次，
                // ArkTS 的 AVSession 每秒读一次。窗口线程上直接读 Studio。
                concat::media_session::sample();
            },
        );

        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(concat::run));
        let result = match result {
            Ok(result) => result,
            Err(_) => {
                set_error("official ui panicked (see files/crash)");
                RUNNING.store(false, Ordering::SeqCst);
                return;
            }
        };
        drop(stats_timer);
        if let Err(error) = &result {
            set_error(format!("official ui: {error}"));
            concat::report_startup_failure(error);
        }
        RUNNING.store(false, Ordering::SeqCst);
    });
    format!("已启动官方 UI surface {id} {width}x{height} scale={scale}")
}

/// 设置 surface 的物理/逻辑比例（真实 density，与内部光栅化比例解耦）。
#[napi]
pub fn ui_set_surface_scale(scale: f64) -> String {
    i_slint_backend_ohos::set_surface_scale(scale as f32);
    format!("surface scale {scale}")
}

/// 窗口避让区（刘海/挖孔、状态栏），单位物理像素；开窗前送入，Slint 根组件按它让位。
#[napi]
pub fn ui_set_safe_insets(top: f64, right: f64, bottom: f64, left: f64) -> String {
    i_slint_backend_ohos::set_safe_insets(top as f32, right as f32, bottom as f32, left as f32);
    format!("safe insets top={top} right={right} bottom={bottom} left={left}")
}

/// 挖孔在窗口顶边的位置与宽度，单位逻辑像素（ArkTS 已按 density 换算）。
/// 标题栏只把项目名挪出挖孔，不再把整个界面往下顶（r152）。
#[napi]
pub fn ui_set_notch(left: f64, width: f64) -> String {
    concat::set_notch(left as f32, width as f32);
    format!("notch left={left} width={width}")
}

/// 事件循环已退出（菜单 Quit / 关闭窗口）：ArkTS 轮询到后 terminateSelf。
#[napi]
pub fn ui_quit_requested() -> bool {
    i_slint_backend_ohos::quit_requested()
}

/// 切后台：停止出帧（surface 不可见时不空转、不上屏）。
#[napi]
pub fn ui_pause() -> String {
    input::reset_all_touch();
    input::reset_key_state();
    i_slint_backend_ohos::set_paused(true);
    "paused".to_string()
}

/// 人声分离自检（r131）：素材已由 ArkTS 从 rawfile 拷进 files/selftest 后调用。
#[napi]
pub fn ui_voice_selftest() -> String {
    voice_selftest()
}

/// ORT 库探针（r131）：dlopen、看 `OrtGetApiBase`、读版本并逐档问 API 表。
/// 用来把「库能不能装进进程」与「API 表对不对得上」分开。
#[napi]
pub fn ui_ort_probe() -> String {
    #[cfg(target_env = "ohos")]
    unsafe {
        #[repr(C)]
        struct OrtApiBase {
            get_api: unsafe extern "C" fn(u32) -> *const std::ffi::c_void,
            get_version: unsafe extern "C" fn() -> *const std::ffi::c_char,
        }
        let path = std::ffi::CString::new(
            "/data/storage/el1/bundle/libs/arm64/libonnxruntime.so",
        )
        .expect("no NUL in a literal path");
        let handle = libc::dlopen(path.as_ptr(), libc::RTLD_NOW | libc::RTLD_GLOBAL);
        if handle.is_null() {
            let error = libc::dlerror();
            let text = if error.is_null() {
                "unknown".to_string()
            } else {
                std::ffi::CStr::from_ptr(error).to_string_lossy().into_owned()
            };
            return format!("dlopen failed: {text}");
        }
        let symbol = libc::dlsym(handle, c"OrtGetApiBase".as_ptr());
        if symbol.is_null() {
            return "loaded, OrtGetApiBase missing".to_string();
        }
        let get_base: unsafe extern "C" fn() -> *const OrtApiBase = std::mem::transmute(symbol);
        let base = get_base();
        if base.is_null() {
            return "loaded, OrtGetApiBase returned null".to_string();
        }
        let version = std::ffi::CStr::from_ptr(((*base).get_version)())
            .to_string_lossy()
            .into_owned();
        let mut apis = String::new();
        for api in [17u32, 20, 21, 22, 23, 24] {
            let table = ((*base).get_api)(api);
            apis.push_str(&format!("{api}:{} ", if table.is_null() { "null" } else { "ok" }));
        }
        let path_env = std::env::var("ORT_DYLIB_PATH").unwrap_or_else(|_| "-".to_string());
        format!("loaded version={version} apis[{apis}] env={path_env}")
    }
    #[cfg(not(target_env = "ohos"))]
    {
        "not an OHOS build".to_string()
    }
}

/// ORT 分步探针（r132）：绕开 `ort` crate 的 Session 封装，按 C API 逐步调用并落盘，
/// 把 SIGABRT 定位到 CreateEnv / CreateSessionOptions / CreateSession 的某一步。
#[napi]
pub fn ui_ort_steps() -> String {
    #[cfg(target_env = "ohos")]
    {
        use std::ffi::{CStr, CString};
        use std::ptr;

        let _ = std::fs::write("/data/storage/el2/base/haps/entry/files/ort-steps.log", "");
        ort_steps_log(&format!("== start pid={} ==", std::process::id()));
        let library = "/data/storage/el1/bundle/libs/arm64/libonnxruntime.so";
        match ort::init_from(library) {
            Ok(builder) => ort_steps_log(&format!("1 init_from ok commit={}", builder.commit())),
            Err(error) => {
                ort_steps_log(&format!("1 init_from failed: {error}"));
                return format!("ort steps: init_from failed: {error}");
            }
        }
        unsafe {
            let api = ort::api();
            ort_steps_log("2 ort::api ok");
            let name = CString::new("concat").expect("no NUL");
            let mut env: *mut ort::sys::OrtEnv = ptr::null_mut();
            let status = (api.CreateEnv)(
                ort::sys::OrtLoggingLevel::ORT_LOGGING_LEVEL_WARNING,
                name.as_ptr(),
                &mut env,
            );
            ort_steps_log(&format!(
                "3 CreateEnv status_null={} env_null={}",
                status.0.is_null(),
                env.is_null()
            ));
            if !status.0.is_null() {
                let message = CStr::from_ptr((api.GetErrorMessage)(status.0))
                    .to_string_lossy()
                    .into_owned();
                ort_steps_log(&format!("3 CreateEnv error: {message}"));
                (api.ReleaseStatus)(status.0);
                return format!("ort steps: CreateEnv failed: {message}");
            }
            let mut options: *mut ort::sys::OrtSessionOptions = ptr::null_mut();
            let status = (api.CreateSessionOptions)(&mut options);
            ort_steps_log(&format!(
                "4 CreateSessionOptions status_null={} options_null={}",
                status.0.is_null(),
                options.is_null()
            ));
            if !status.0.is_null() {
                let message = CStr::from_ptr((api.GetErrorMessage)(status.0))
                    .to_string_lossy()
                    .into_owned();
                ort_steps_log(&format!("4 CreateSessionOptions error: {message}"));
                (api.ReleaseStatus)(status.0);
                (api.ReleaseEnv)(env);
                return format!("ort steps: CreateSessionOptions failed: {message}");
            }
            let model_path = "/data/storage/el2/base/haps/entry/files/selftest/spleeter-vocals.onnx";
            let model = CString::new(model_path).expect("no NUL");
            ort_steps_log(&format!(
                "5 model exists={}",
                std::path::Path::new(model_path).is_file()
            ));
            let mut session: *mut ort::sys::OrtSession = ptr::null_mut();
            let status = (api.CreateSession)(env, model.as_ptr(), options, &mut session);
            ort_steps_log(&format!(
                "6 CreateSession status_null={} session_null={}",
                status.0.is_null(),
                session.is_null()
            ));
            if !status.0.is_null() {
                let message = CStr::from_ptr((api.GetErrorMessage)(status.0))
                    .to_string_lossy()
                    .into_owned();
                ort_steps_log(&format!("6 CreateSession error: {message}"));
                (api.ReleaseStatus)(status.0);
                (api.ReleaseSessionOptions)(options);
                (api.ReleaseEnv)(env);
                return format!("ort steps: CreateSession failed: {message}");
            }
            let mut inputs: usize = 0;
            let mut outputs: usize = 0;
            let status = (api.SessionGetInputCount)(session, &mut inputs);
            ort_steps_log(&format!(
                "7 SessionGetInputCount status_null={} inputs={inputs}",
                status.0.is_null()
            ));
            if !status.0.is_null() {
                (api.ReleaseStatus)(status.0);
            }
            let status = (api.SessionGetOutputCount)(session, &mut outputs);
            ort_steps_log(&format!(
                "8 SessionGetOutputCount status_null={} outputs={outputs}",
                status.0.is_null()
            ));
            if !status.0.is_null() {
                (api.ReleaseStatus)(status.0);
            }
            (api.ReleaseSession)(session);
            ort_steps_log("9 ReleaseSession ok");
            (api.ReleaseSessionOptions)(options);
            ort_steps_log("10 ReleaseSessionOptions ok");
            (api.ReleaseEnv)(env);
            ort_steps_log("11 ReleaseEnv ok");
        }
        ort_steps_log("== done ==");
        "ort steps: all ok".to_string()
    }
    #[cfg(not(target_env = "ohos"))]
    {
        "not an OHOS build".to_string()
    }
}

/// 回前台：恢复出帧。
#[napi]
pub fn ui_resume() -> String {
    i_slint_backend_ohos::set_paused(false);
    "resumed".to_string()
}

/// 请求渲染线程退出。
#[napi]
pub fn ui_close() -> String {
    input::detach_ime();
    input::reset_all_touch();
    input::reset_key_state();
    update_surface(None);
    crash::end_session();
    i_slint_backend_ohos::request_quit();
    "已请求退出".to_string()
}

/// 运行时计数与最近一次错误。
#[napi]
pub fn ui_stats() -> String {
    let running = RUNNING.load(Ordering::Relaxed);
    let frames = FRAMES.load(Ordering::Relaxed);
    let fails = PRESENT_FAILS.load(Ordering::Relaxed);
    let fps = FPS_CENTI.load(Ordering::Relaxed) as f64 / 100.0;
    let frame_ms = FRAME_MS_CENTI.load(Ordering::Relaxed) as f64 / 100.0;
    let error = LAST_ERROR
        .lock()
        .ok()
        .and_then(|slot| slot.clone())
        .unwrap_or_else(|| "none".to_string());
    let fonts = FONT_STATUS
        .lock()
        .ok()
        .and_then(|slot| slot.clone())
        .unwrap_or_else(|| "fonts=pending".to_string());
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    let gl = format!(" {}", i_slint_backend_ohos::gl::stats());
    #[cfg(not(all(target_os = "linux", target_env = "ohos")))]
    let gl = String::new();
    format!(
        "running={running} {} frames={frames} fps={fps:.1} frame_ms={frame_ms:.1} present_fails={fails} surface_events={} surface_binds={} surface_id={} last_error={error} log_tail={} {fonts}{gl} {} {}",
        concat::probe::stats(),
        SURFACE_EVENTS.load(Ordering::Relaxed),
        SURFACE_BINDS.load(Ordering::Relaxed),
        SURFACE_ID.load(Ordering::Relaxed),
        log_tail(),
        i_slint_backend_ohos::input::stats(),
        i_slint_backend_ohos::metrics::report()
    )
}

/// 清空输入/帧时间直方图与输入计数（测某一段交互前调用）。
#[napi]
pub fn ui_reset_metrics() -> String {
    i_slint_backend_ohos::input::reset_stats();
    i_slint_backend_ohos::metrics::reset();
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    i_slint_backend_ohos::gl::reset_surface_stats();
    FRAMES.store(0, Ordering::Relaxed);
    PRESENT_FAILS.store(0, Ordering::Relaxed);
    SURFACE_EVENTS.store(0, Ordering::Relaxed);
    SURFACE_BINDS.store(0, Ordering::Relaxed);
    "metrics reset".to_string()
}

/// 清掉运行时错误（下一轮测试前用）。
#[napi]
pub fn ui_clear_error() -> String {
    if let Ok(mut slot) = LAST_ERROR.lock() {
        *slot = None;
    }
    "已清空".to_string()
}

#[allow(dead_code)]
fn write_text(path: &str, text: &str) {
    if let Ok(mut file) = std::fs::File::create(path) {
        let _ = file.write_all(text.as_bytes());
    }
}
