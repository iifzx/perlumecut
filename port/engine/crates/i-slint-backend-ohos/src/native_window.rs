//! 原生窗口（XComponent surface）上的 CPU 缓冲呈现。
//!
//! 走 NDK 的 graphic buffer 路径：
//! `OH_NativeWindow_NativeWindowRequestBuffer` → `OH_NativeBuffer_Map` → 写像素 →
//! `OH_NativeBuffer_Unmap` → `OH_NativeWindow_NativeWindowFlushBuffer`。
//! 库函数全部 dlopen 取指针（NDK 的 .so 是链接桩，直链会让 HAP 在某些版本加载失败，
//! 与预览通路同一做法，见 docs/07）。

use core::ffi::{c_char, c_int, c_void};
use std::ffi::CString;
use std::ptr::null_mut;

use i_slint_renderer_software::SoftwareRenderer;

/// `OH_NativeBuffer_Config`（native_buffer.h）：宽、高、格式、用途、行距（字节）。
#[repr(C)]
#[derive(Clone, Copy, Default)]
struct NativeBufferConfig {
    width: i32,
    height: i32,
    format: i32,
    usage: i32,
    stride: i32,
}

#[repr(C)]
struct Rect {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
}

#[repr(C)]
struct Region {
    rects: *mut Rect,
    rect_number: i32,
}

type CreateWindow = unsafe extern "C" fn(u64, *mut *mut c_void) -> i32;
type DestroyWindow = unsafe extern "C" fn(*mut c_void);
type RequestBuffer = unsafe extern "C" fn(*mut c_void, *mut *mut c_void, *mut c_int) -> i32;
type FlushBuffer = unsafe extern "C" fn(*mut c_void, *mut c_void, c_int, Region) -> i32;
type HandleOpt = unsafe extern "C" fn(*mut c_void, c_int, ...) -> i32;
type FromWindowBuffer = unsafe extern "C" fn(*mut c_void, *mut *mut c_void) -> i32;
type MapBuffer = unsafe extern "C" fn(*mut c_void, *mut *mut c_void) -> i32;
type UnmapBuffer = unsafe extern "C" fn(*mut c_void) -> i32;
type GetConfig = unsafe extern "C" fn(*mut c_void, *mut NativeBufferConfig);

/// 通用 dlopen/dlsym：还没进 libc 稳定 API 的部分自己声明。
unsafe extern "C" {
    fn dlopen(filename: *const c_char, flag: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
}

const RTLD_NOW: c_int = 2;

fn open(names: &[&str], symbols: &[&str]) -> Result<(*mut c_void, Vec<*mut c_void>), String> {
    let mut tried = String::new();
    for name in names {
        let Ok(name_c) = CString::new(*name) else {
            continue;
        };
        let handle = unsafe { dlopen(name_c.as_ptr(), RTLD_NOW) };
        if handle.is_null() {
            tried.push_str(&format!("{name}: 打开失败; "));
            continue;
        }
        let mut pointers = Vec::with_capacity(symbols.len());
        let mut missing = false;
        for symbol in symbols {
            let Ok(symbol_c) = CString::new(*symbol) else {
                missing = true;
                break;
            };
            let pointer = unsafe { dlsym(handle, symbol_c.as_ptr()) };
            if pointer.is_null() {
                tried.push_str(&format!("{name}: 缺 {symbol}; "));
                missing = true;
                break;
            }
            pointers.push(pointer);
        }
        if !missing {
            return Ok((handle, pointers));
        }
    }
    Err(format!("原生窗口库不可用（{tried}）"))
}

/// 一块 XComponent surface 的原生窗口，负责 Request/Flush 一帧。
pub struct NativeSurface {
    window: *mut c_void,
    create_destroy: DestroyWindow,
    request: RequestBuffer,
    flush: FlushBuffer,
    handle_opt: HandleOpt,
    from_window_buffer: FromWindowBuffer,
    map: MapBuffer,
    unmap: UnmapBuffer,
    get_config: GetConfig,
    _window_lib: *mut c_void,
    _buffer_lib: *mut c_void,
    width: u32,
    height: u32,
    /// 常驻 CPU 后备缓冲：Slint 用 ReusedBuffer 只重绘脏矩形到这里，
    /// 每帧再把整块拷进原生缓冲（22MB @2880×1920，约 2–4ms）。
    back: Vec<u8>,
    back_width: usize,
    back_height: usize,
}

impl NativeSurface {
    /// 由 `XComponentController.getXComponentSurfaceId()` 的十进制串建窗口。
    pub fn new(surface_id: u64, width: u32, height: u32) -> Result<Self, String> {
        let (window_lib, window_symbols) = open(
            &[
                "libnative_window.so",
                "libnative_window_manager.so",
                "libnative_window_adapter.so",
                "libnative_window.z.so",
            ],
            &[
                "OH_NativeWindow_CreateNativeWindowFromSurfaceId",
                "OH_NativeWindow_DestroyNativeWindow",
                "OH_NativeWindow_NativeWindowRequestBuffer",
                "OH_NativeWindow_NativeWindowFlushBuffer",
                "OH_NativeWindow_NativeWindowHandleOpt",
            ],
        )?;
        let (buffer_lib, buffer_symbols) = open(
            &["libnative_buffer.so", "libnative_buffer.z.so"],
            &[
                "OH_NativeBuffer_FromNativeWindowBuffer",
                "OH_NativeBuffer_Map",
                "OH_NativeBuffer_Unmap",
                "OH_NativeBuffer_GetConfig",
            ],
        )?;

        let create: CreateWindow = unsafe { std::mem::transmute(window_symbols[0]) };
        let destroy: DestroyWindow = unsafe { std::mem::transmute(window_symbols[1]) };
        let request: RequestBuffer = unsafe { std::mem::transmute(window_symbols[2]) };
        let flush: FlushBuffer = unsafe { std::mem::transmute(window_symbols[3]) };
        let handle_opt: HandleOpt = unsafe { std::mem::transmute(window_symbols[4]) };
        let from_window_buffer: FromWindowBuffer =
            unsafe { std::mem::transmute(buffer_symbols[0]) };
        let map: MapBuffer = unsafe { std::mem::transmute(buffer_symbols[1]) };
        let unmap: UnmapBuffer = unsafe { std::mem::transmute(buffer_symbols[2]) };
        let get_config: GetConfig = unsafe { std::mem::transmute(buffer_symbols[3]) };

        let mut window: *mut c_void = null_mut();
        let created = unsafe { create(surface_id, &mut window) };
        if created != 0 || window.is_null() {
            return Err(format!("CreateNativeWindowFromSurfaceId 失败：{created}"));
        }

        // SET_BUFFER_GEOMETRY = 0；SET_FORMAT = 3，RGBA_8888 = 12（buffer_common.h）。
        unsafe {
            handle_opt(window, 0, width as c_int, height as c_int);
            handle_opt(window, 3, 12 as c_int);
        }

        Ok(Self {
            window,
            create_destroy: destroy,
            request,
            flush,
            handle_opt,
            from_window_buffer,
            map,
            unmap,
            get_config,
            _window_lib: window_lib,
            _buffer_lib: buffer_lib,
            width,
            height,
            back: Vec::new(),
            back_width: 0,
            back_height: 0,
        })
    }

    pub fn size(&self) -> (u32, u32) {
        (self.width, self.height)
    }

    /// 请求一块缓冲、把当前 UI 画进去、刷给合成器。
    pub fn present(&mut self, renderer: &SoftwareRenderer) -> Result<(), String> {
        unsafe {
            let mut window_buffer: *mut c_void = null_mut();
            let mut fence: c_int = -1;
            let requested = (self.request)(self.window, &mut window_buffer, &mut fence);
            if requested != 0 || window_buffer.is_null() {
                return Err(format!("RequestBuffer 失败：{requested}"));
            }

            let mut native_buffer: *mut c_void = null_mut();
            let converted = (self.from_window_buffer)(window_buffer, &mut native_buffer);
            if converted != 0 || native_buffer.is_null() {
                return Err(format!("FromNativeWindowBuffer 失败：{converted}"));
            }

            let mut address: *mut c_void = null_mut();
            let mapped = (self.map)(native_buffer, &mut address);
            if mapped != 0 || address.is_null() {
                return Err(format!("OH_NativeBuffer_Map 失败：{mapped}"));
            }

            let mut config = NativeBufferConfig::default();
            (self.get_config)(native_buffer, &mut config);
            let width = config.width.max(0) as usize;
            let height = config.height.max(0) as usize;
            let stride = config.stride.max(0) as usize;
            if width == 0 || height == 0 || stride < width * 4 {
                (self.unmap)(native_buffer);
                return Err(format!(
                    "原生缓冲尺寸异常：{width}×{height} stride {stride}"
                ));
            }

            let base = std::slice::from_raw_parts_mut(address as *mut u8, stride * height);
            // 目标缓冲尺寸变了：重建后备缓冲并整屏清黑，等 Slint 全量重绘。
            if self.back_width != width || self.back_height != height {
                self.back = vec![0u8; width * height * 4];
                self.back_width = width;
                self.back_height = height;
            }
            let back_stride = width * 4;
            crate::render_to_strided(renderer, &mut self.back, back_stride, width);
            if stride == back_stride {
                base.copy_from_slice(&self.back);
            } else {
                for line in 0..height {
                    let source = line * back_stride;
                    let destination = line * stride;
                    base[destination..destination + back_stride]
                        .copy_from_slice(&self.back[source..source + back_stride]);
                }
            }
            (self.unmap)(native_buffer);

            let region = Region {
                rects: null_mut(),
                rect_number: 0,
            };
            let flushed = (self.flush)(self.window, window_buffer, fence, region);
            if flushed != 0 {
                return Err(format!("FlushBuffer 失败：{flushed}"));
            }
            Ok(())
        }
    }
}

impl Drop for NativeSurface {
    fn drop(&mut self) {
        unsafe { (self.create_destroy)(self.window) };
    }
}

/// 只持有 `OHNativeWindow*` 的句柄：给 EGL 用，不做 CPU 上屏。
pub struct NativeWindowHandle {
    window: *mut c_void,
    destroy: DestroyWindow,
    _window_lib: *mut c_void,
}

impl NativeWindowHandle {
    /// 由 surfaceId 建原生窗口，并把 buffer 几何/格式设成 RGBA8888。
    pub fn new(surface_id: u64, width: u32, height: u32) -> Result<Self, String> {
        let (window_lib, symbols) = open(
            &[
                "libnative_window.so",
                "libnative_window_manager.so",
                "libnative_window_adapter.so",
                "libnative_window.z.so",
            ],
            &[
                "OH_NativeWindow_CreateNativeWindowFromSurfaceId",
                "OH_NativeWindow_DestroyNativeWindow",
                "OH_NativeWindow_NativeWindowHandleOpt",
            ],
        )?;
        let create: CreateWindow = unsafe { std::mem::transmute(symbols[0]) };
        let destroy: DestroyWindow = unsafe { std::mem::transmute(symbols[1]) };
        let handle_opt: HandleOpt = unsafe { std::mem::transmute(symbols[2]) };

        let mut window: *mut c_void = null_mut();
        let created = unsafe { create(surface_id, &mut window) };
        if created != 0 || window.is_null() {
            return Err(format!("CreateNativeWindowFromSurfaceId 失败：{created}"));
        }
        unsafe {
            handle_opt(window, 0, width as c_int, height as c_int);
            handle_opt(window, 3, 12 as c_int);
        }
        Ok(Self {
            window,
            destroy,
            _window_lib: window_lib,
        })
    }

    pub fn ptr(&self) -> *mut c_void {
        self.window
    }
}

impl Drop for NativeWindowHandle {
    fn drop(&mut self) {
        unsafe { (self.destroy)(self.window) };
    }
}
