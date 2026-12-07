//! OHOS 上的 EGL + GLES 上下文，供 Slint 的 femtovg（OpenGL）渲染器使用。
//!
//! 与软件渲染路径的区别：这里不做 CPU 光栅化，也没有 22MB 后备缓冲与整块拷贝，
//! Slint 直接把场景画到 EGL surface，`eglSwapBuffers` 交给合成器。
//!
//! surface 可代际重建：XComponent 的 surface 尺寸变化/销毁重建时，`EglControl::rebind`
//! 丢掉旧 `EGLSurface`、在同一个 `EGLDisplay`/`EGLContext` 上绑新的原生窗口。
//! `swap_buffers` 单独计时，供帧时间拆账（render = 总时间 - swap）。
//!
//! 全部符号走 `dlopen`，与 `native_window.rs` 同一策略（NDK 的 `.so` 在部分版本是链接桩）。

use core::ffi::{c_char, c_int, c_void};
use std::cell::Cell;
use std::ffi::{CStr, CString};
use std::num::NonZeroU32;
use std::ptr::null_mut;
use std::rc::Rc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Instant;

use i_slint_renderer_femtovg::opengl::OpenGLInterface;

type EGLDisplay = *mut c_void;
type EGLConfig = *mut c_void;
type EGLSurface = *mut c_void;
type EGLContext = *mut c_void;
type EGLBoolean = u32;
type EGLint = i32;
type EGLenum = u32;

const EGL_NONE: EGLint = 0x3038;
const EGL_SURFACE_TYPE: EGLint = 0x3033;
const EGL_WINDOW_BIT: EGLint = 0x0004;
const EGL_RENDERABLE_TYPE: EGLint = 0x3040;
const EGL_OPENGL_ES2_BIT: EGLint = 0x0004;
const EGL_RED_SIZE: EGLint = 0x3024;
const EGL_GREEN_SIZE: EGLint = 0x3023;
const EGL_BLUE_SIZE: EGLint = 0x3022;
const EGL_ALPHA_SIZE: EGLint = 0x3021;
const EGL_CONTEXT_CLIENT_VERSION: EGLint = 0x3098;
const EGL_PLATFORM_OHOS_KHR: EGLenum = 0x34E0;
const RTLD_NOW: c_int = 2;

type GetPlatformDisplay = unsafe extern "C" fn(EGLenum, *mut c_void, *const EGLint) -> EGLDisplay;
type GetDisplay = unsafe extern "C" fn(*mut c_void) -> EGLDisplay;
type Initialize = unsafe extern "C" fn(EGLDisplay, *mut EGLint, *mut EGLint) -> EGLBoolean;
type ChooseConfig =
    unsafe extern "C" fn(EGLDisplay, *const EGLint, *mut EGLConfig, EGLint, *mut EGLint) -> EGLBoolean;
type CreateWindowSurface =
    unsafe extern "C" fn(EGLDisplay, EGLConfig, *mut c_void, *const EGLint) -> EGLSurface;
type CreateContext = unsafe extern "C" fn(EGLDisplay, EGLConfig, EGLContext, *const EGLint) -> EGLContext;
type MakeCurrent = unsafe extern "C" fn(EGLDisplay, EGLSurface, EGLSurface, EGLContext) -> EGLBoolean;
type SwapBuffers = unsafe extern "C" fn(EGLDisplay, EGLSurface) -> EGLBoolean;
type GetProcAddress = unsafe extern "C" fn(*const c_char) -> *const c_void;
type GetError = unsafe extern "C" fn() -> EGLint;
type QueryString = unsafe extern "C" fn(EGLDisplay, EGLint) -> *const c_char;
type DestroySurface = unsafe extern "C" fn(EGLDisplay, EGLSurface) -> EGLBoolean;
type DestroyContext = unsafe extern "C" fn(EGLDisplay, EGLContext) -> EGLBoolean;
type Terminate = unsafe extern "C" fn(EGLDisplay) -> EGLBoolean;
const EGL_VENDOR: EGLint = 0x3053;
const EGL_VERSION: EGLint = 0x3054;

unsafe extern "C" {
    fn dlopen(filename: *const c_char, flag: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
}

struct EglApi {
    get_platform_display: Option<GetPlatformDisplay>,
    get_display: GetDisplay,
    initialize: Initialize,
    choose_config: ChooseConfig,
    create_window_surface: CreateWindowSurface,
    create_context: CreateContext,
    make_current: MakeCurrent,
    swap_buffers: SwapBuffers,
    get_proc_address: GetProcAddress,
    get_error: GetError,
    query_string: QueryString,
    destroy_surface: DestroySurface,
    destroy_context: DestroyContext,
    terminate: Terminate,
    egl_library: *mut c_void,
    gles_library: *mut c_void,
}

// EGL 句柄只在创建它的线程（Slint UI 线程）使用，函数指针本身不可变。
unsafe impl Send for EglApi {}
unsafe impl Sync for EglApi {}

impl EglApi {
    fn load() -> Result<Self, String> {
        let egl_name = CString::new("libEGL.so").unwrap();
        let egl_library = unsafe { dlopen(egl_name.as_ptr(), RTLD_NOW) };
        if egl_library.is_null() {
            return Err("dlopen libEGL.so 失败".to_string());
        }
        let gles_name = CString::new("libGLESv3.so").unwrap();
        let gles_library = unsafe { dlopen(gles_name.as_ptr(), RTLD_NOW) };
        if gles_library.is_null() {
            return Err("dlopen libGLESv3.so 失败".to_string());
        }

        macro_rules! require {
            ($name:literal, $ty:ty) => {{
                let symbol = CString::new($name).unwrap();
                let pointer = unsafe { dlsym(egl_library, symbol.as_ptr()) };
                if pointer.is_null() {
                    return Err(concat!("libEGL.so 缺 ", $name).to_string());
                }
                unsafe { std::mem::transmute::<*mut c_void, $ty>(pointer) }
            }};
        }
        macro_rules! optional {
            ($name:literal, $ty:ty) => {{
                let symbol = CString::new($name).unwrap();
                let pointer = unsafe { dlsym(egl_library, symbol.as_ptr()) };
                if pointer.is_null() {
                    None
                } else {
                    Some(unsafe { std::mem::transmute::<*mut c_void, $ty>(pointer) })
                }
            }};
        }

        Ok(Self {
            get_platform_display: optional!(
                "eglGetPlatformDisplay",
                GetPlatformDisplay
            ),
            get_display: require!("eglGetDisplay", GetDisplay),
            initialize: require!("eglInitialize", Initialize),
            choose_config: require!("eglChooseConfig", ChooseConfig),
            create_window_surface: require!("eglCreateWindowSurface", CreateWindowSurface),
            create_context: require!("eglCreateContext", CreateContext),
            make_current: require!("eglMakeCurrent", MakeCurrent),
            swap_buffers: require!("eglSwapBuffers", SwapBuffers),
            get_proc_address: require!("eglGetProcAddress", GetProcAddress),
            get_error: require!("eglGetError", GetError),
            query_string: require!("eglQueryString", QueryString),
            destroy_surface: require!("eglDestroySurface", DestroySurface),
            destroy_context: require!("eglDestroyContext", DestroyContext),
            terminate: require!("eglTerminate", Terminate),
            egl_library,
            gles_library,
        })
    }

    fn address(&self, name: &CStr) -> *const c_void {
        let from_egl = unsafe { (self.get_proc_address)(name.as_ptr()) };
        if !from_egl.is_null() {
            return from_egl;
        }
        unsafe { dlsym(self.gles_library, name.as_ptr()) }
    }
}

/// 与窗口生命周期解耦的 EGL 核心：display / config / context 常驻，
/// 只有 `EGLSurface` 随 XComponent surface 代际替换。
struct EglCore {
    api: EglApi,
    display: EGLDisplay,
    config: EGLConfig,
    context: EGLContext,
    surface: Cell<EGLSurface>,
    surface_size: Cell<(u32, u32)>,
    vendor: String,
    version: String,
    /// 最近一次 `eglSwapBuffers` 的耗时（µs），由帧循环取走做拆账。
    swap_us: AtomicU64,
    binds: AtomicU64,
}

impl EglCore {
    fn make_current(&self, surface: EGLSurface) -> Result<(), String> {
        let current =
            unsafe { (self.api.make_current)(self.display, surface, surface, self.context) };
        if current == 0 {
            return Err(format!("eglMakeCurrent 失败（0x{:x}）", unsafe {
                (self.api.get_error)()
            }));
        }
        Ok(())
    }

    /// 解绑并销毁当前 surface，保留 display 与 context。
    fn release_surface(&self) {
        unsafe {
            (self.api.make_current)(self.display, null_mut(), null_mut(), null_mut());
        }
        let previous = self.surface.replace(null_mut());
        if !previous.is_null() {
            unsafe {
                (self.api.destroy_surface)(self.display, previous);
            }
        }
        self.surface_size.set((0, 0));
    }

    fn ensure_current(&self) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        if self.surface.get().is_null() {
            return Err("EGL surface 未绑定".to_string().into());
        }
        self.make_current(self.surface.get()).map_err(|error| error.into())
    }

    /// 重新绑定一块原生窗口：尺寸变化或 destroyed→created 都走这里。
    fn rebind(&self, window: *mut c_void, width: u32, height: u32) -> Result<(), String> {
        if window.is_null() {
            return Err("原生窗口为空".to_string());
        }
        self.release_surface();
        let surface = unsafe {
            (self.api.create_window_surface)(
                self.display,
                self.config,
                window,
                [EGL_NONE].as_ptr(),
            )
        };
        if surface.is_null() {
            return Err(format!("eglCreateWindowSurface 失败（0x{:x}）", unsafe {
                (self.api.get_error)()
            }));
        }
        if let Err(error) = self.make_current(surface) {
            unsafe {
                (self.api.destroy_surface)(self.display, surface);
            }
            return Err(error);
        }
        self.surface.set(surface);
        self.surface_size.set((width, height));
        self.binds.fetch_add(1, Ordering::Relaxed);
        Ok(())
    }

    fn has_surface(&self) -> bool {
        !self.surface.get().is_null()
    }

    fn swap_buffers(&self) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        let surface = self.surface.get();
        if surface.is_null() {
            return Err("EGL surface 未绑定".to_string().into());
        }
        let started = Instant::now();
        let swapped = unsafe { (self.api.swap_buffers)(self.display, surface) };
        let elapsed_us = started.elapsed().as_micros() as u64;
        if swapped == 0 {
            return Err(format!("eglSwapBuffers 失败（0x{:x}）", unsafe {
                (self.api.get_error)()
            })
            .into());
        }
        self.swap_us.store(elapsed_us, Ordering::Relaxed);
        Ok(())
    }

    fn take_swap_us(&self) -> u64 {
        self.swap_us.swap(0, Ordering::Relaxed)
    }

    fn query_gl_string(&self, name: u32) -> String {
        type GetString = unsafe extern "C" fn(u32) -> *const u8;
        let symbol = CString::new("glGetString").unwrap();
        let pointer = self.api.address(&symbol);
        if pointer.is_null() {
            return "unknown".to_string();
        }
        let get_string: GetString = unsafe { std::mem::transmute(pointer) };
        let value = unsafe { get_string(name) };
        if value.is_null() {
            return "unknown".to_string();
        }
        unsafe { CStr::from_ptr(value as *const c_char) }
            .to_string_lossy()
            .into_owned()
    }
}

impl Drop for EglCore {
    fn drop(&mut self) {
        self.release_surface();
        unsafe {
            (self.api.destroy_context)(self.display, self.context);
            (self.api.terminate)(self.display);
        }
    }
}

/// 窗口侧持有的 EGL 控制柄：只做代际重绑/解绑与 swap 计时读取。
#[derive(Clone)]
pub struct EglControl {
    core: Rc<EglCore>,
}

impl EglControl {
    pub fn rebind(&self, window: *mut c_void, width: u32, height: u32) -> Result<(), String> {
        self.core.rebind(window, width, height)
    }

    pub fn detach(&self) {
        self.core.release_surface();
    }

    pub fn has_surface(&self) -> bool {
        self.core.has_surface()
    }

    /// 取走最近一帧的 swap 耗时（µs），取后清零。
    pub fn take_swap_us(&self) -> u64 {
        self.core.take_swap_us()
    }

    pub fn bind_count(&self) -> u64 {
        self.core.binds.load(Ordering::Relaxed)
    }

    pub fn surface_size(&self) -> (u32, u32) {
        self.core.surface_size.get()
    }
}

/// 绑在 OHNativeWindow 上的 EGL surface + GLES2 上下文。
pub struct OhosEgl {
    core: Rc<EglCore>,
}

impl OhosEgl {
    /// `window` 是 `OH_NativeWindow_CreateNativeWindowFromSurfaceId` 得到的指针。
    pub fn new(window: *mut c_void) -> Result<Self, String> {
        let api = EglApi::load()?;
        let display = match api.get_platform_display {
            Some(get_platform_display) => unsafe {
                get_platform_display(EGL_PLATFORM_OHOS_KHR, null_mut(), null_mut())
            },
            None => unsafe { (api.get_display)(null_mut()) },
        };
        if display.is_null() {
            return Err(format!("eglGetPlatformDisplay 为空（0x{:x}）", unsafe {
                (api.get_error)()
            }));
        }
        let mut major: EGLint = 0;
        let mut minor: EGLint = 0;
        let initialized = unsafe { (api.initialize)(display, &mut major, &mut minor) };
        if initialized == 0 {
            return Err(format!("eglInitialize 失败（0x{:x}）", unsafe {
                (api.get_error)()
            }));
        }

        let config_attributes = [
            EGL_SURFACE_TYPE,
            EGL_WINDOW_BIT,
            EGL_RENDERABLE_TYPE,
            EGL_OPENGL_ES2_BIT,
            EGL_RED_SIZE,
            8,
            EGL_GREEN_SIZE,
            8,
            EGL_BLUE_SIZE,
            8,
            EGL_ALPHA_SIZE,
            8,
            EGL_NONE,
        ];
        let mut config: EGLConfig = null_mut();
        let mut config_count: EGLint = 0;
        let chosen = unsafe {
            (api.choose_config)(
                display,
                config_attributes.as_ptr(),
                &mut config,
                1,
                &mut config_count,
            )
        };
        if chosen == 0 || config_count < 1 || config.is_null() {
            return Err(format!("eglChooseConfig 失败（0x{:x}）", unsafe {
                (api.get_error)()
            }));
        }

        let surface_attributes = [EGL_NONE];
        let surface = unsafe {
            (api.create_window_surface)(display, config, window, surface_attributes.as_ptr())
        };
        if surface.is_null() {
            return Err(format!("eglCreateWindowSurface 失败（0x{:x}）", unsafe {
                (api.get_error)()
            }));
        }

        let context_attributes = [EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE];
        let context =
            unsafe { (api.create_context)(display, config, null_mut(), context_attributes.as_ptr()) };
        if context.is_null() {
            unsafe { (api.destroy_surface)(display, surface) };
            return Err(format!("eglCreateContext 失败（0x{:x}）", unsafe {
                (api.get_error)()
            }));
        }

        let current = unsafe { (api.make_current)(display, surface, surface, context) };
        if current == 0 {
            unsafe {
                (api.destroy_context)(display, context);
                (api.destroy_surface)(display, surface);
            }
            return Err(format!("eglMakeCurrent 失败（0x{:x}）", unsafe {
                (api.get_error)()
            }));
        }

        let vendor = read_string(&api, display, EGL_VENDOR);
        let version = read_string(&api, display, EGL_VERSION);

        Ok(Self {
            core: Rc::new(EglCore {
                api,
                display,
                config,
                context,
                surface: Cell::new(surface),
                surface_size: Cell::new((0, 0)),
                vendor,
                version,
                swap_us: AtomicU64::new(0),
                binds: AtomicU64::new(1),
            }),
        })
    }

    /// 供窗口层做 surface 代际重建的控制柄。
    pub fn control(&self) -> EglControl {
        EglControl {
            core: self.core.clone(),
        }
    }

    pub fn info(&self) -> String {
        format!("EGL {} / {}", self.core.vendor, self.core.version)
    }

    pub fn graphics_api_info(&self) -> String {
        let renderer = self.core.query_gl_string(0x1F01);
        let version = self.core.query_gl_string(0x1F02);
        format!("{renderer} / GL {version}")
    }
}

fn read_string(api: &EglApi, display: EGLDisplay, name: EGLint) -> String {
    let value = unsafe { (api.query_string)(display, name) };
    if value.is_null() {
        return "unknown".to_string();
    }
    unsafe { CStr::from_ptr(value) }
        .to_string_lossy()
        .into_owned()
}

unsafe impl OpenGLInterface for OhosEgl {
    fn ensure_current(&self) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        self.core.ensure_current()
    }

    fn swap_buffers(&self) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        self.core.swap_buffers()
    }

    fn resize(
        &self,
        _width: NonZeroU32,
        _height: NonZeroU32,
    ) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        // 几何由 native window 的 buffer geometry 决定；尺寸变化走 `rebind`。
        Ok(())
    }

    fn get_proc_address(&self, name: &CStr) -> *const c_void {
        self.core.api.address(name)
    }
}
