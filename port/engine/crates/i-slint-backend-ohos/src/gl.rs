//! Slint 的 OHOS GPU 窗口：femtovg（OpenGL ES）渲染器 + EGL surface。
//!
//! 这是 docs/50 §4.3 的 R1-GL 路线：场景直接画到 EGL surface，`eglSwapBuffers` 上屏，
//! 没有 CPU 光栅化、没有后备缓冲整块拷贝。软件路径（`lib.rs` 的 `OhosWindow`）保持不动，
//! 两条路径用 `init_gl` / `init` 区分，便于真机 A/B。
//!
//! surface 生命周期与 CPU 路径同一套语义：`SURFACE_REQUEST` 的代际变化由
//! `surface_source` 闭包送进来，`GlWindow::apply_surface` 重建原生窗口并重绑 EGLSurface，
//! `None` 时解绑并停止上屏（docs/55 §2.3、docs/57 §六第 2 条）。

use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::rc::{Rc, Weak};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use i_slint_core::InternalToken;
use i_slint_core::api::{LogicalSize, PhysicalSize, Window};
use i_slint_core::item_tree::ItemRc;
use i_slint_core::platform::{Platform, PlatformError, Renderer, WindowEvent};
use i_slint_core::window::{
    InputMethodProperties, InputMethodRequest, WindowAdapter, WindowAdapterInternal,
};
use i_slint_renderer_femtovg::{FemtoVGRenderer, opengl::OpenGLBackend};

use crate::egl::EglControl;
use crate::native_window::NativeWindowHandle;
use crate::{OhosEventLoopProxy, PAUSED, QUIT, dispatch_events, refresh_ime, window_input_scale};

type Pending = Arc<Mutex<VecDeque<Box<dyn FnOnce() + Send>>>>;
type FrameCallback = Rc<RefCell<Option<Box<dyn FnMut(u64)>>>>;
type SurfaceSource = Box<dyn Fn() -> (u64, Option<(u64, u32, u32)>)>;

/// 当前绑定的原生窗口。`handle` 为 `None` 表示 surface 已销毁，等待下一次 created。
struct GlSurface {
    handle: Option<NativeWindowHandle>,
    width: u32,
    height: u32,
}

/// EGL 重绑次数与最近一次 surface 错误（`uiStats` 读取）。
static SURFACE_BINDS: AtomicU64 = AtomicU64::new(0);
static SURFACE_SIZE: Mutex<(u32, u32)> = Mutex::new((0, 0));
static SURFACE_ERROR: Mutex<Option<String>> = Mutex::new(None);

/// GL 侧 surface 统计：绑定次数、当前尺寸、最近一次错误。
pub fn stats() -> String {
    let (width, height) = SURFACE_SIZE.lock().map(|slot| *slot).unwrap_or((0, 0));
    let error = SURFACE_ERROR
        .lock()
        .ok()
        .and_then(|slot| slot.clone())
        .unwrap_or_else(|| "none".to_string());
    format!(
        "gl_binds={} gl_surface={}x{} gl_surface_error={}",
        SURFACE_BINDS.load(Ordering::Relaxed),
        width,
        height,
        error
    )
}

/// 清零 GL 侧计数（新一轮测量前）；保留当前 surface 尺寸，便于识别仍在上屏。
pub fn reset_surface_stats() {
    SURFACE_BINDS.store(0, Ordering::Relaxed);
    if let Ok(mut slot) = SURFACE_ERROR.lock() {
        *slot = None;
    }
}

fn record_surface_error(error: impl Into<String>) {
    if let Ok(mut slot) = SURFACE_ERROR.lock() {
        *slot = Some(error.into());
    }
}

pub struct GlWindow {
    pub(crate) window: Window,
    // 必须先于 `surface` 释放：renderer 内部持有 EGL 上下文，Drop 时还会用到 GL。
    renderer: FemtoVGRenderer<OpenGLBackend>,
    egl: EglControl,
    surface: RefCell<GlSurface>,
    generation: Cell<u64>,
    needs_redraw: Cell<bool>,
    pub(crate) size: Cell<PhysicalSize>,
    pub(crate) active_ime: RefCell<Option<InputMethodProperties>>,
    ime_handler: crate::input::ImeRequestHandler,
}

impl GlWindow {
    fn has_surface(&self) -> bool {
        self.surface.borrow().handle.is_some() && self.egl.has_surface()
    }

    /// 画一帧；返回「渲染 + swap」的总耗时（µs）。失败时保留重绘请求。
    fn draw_if_needed(&self) -> Option<u64> {
        if !self.needs_redraw.replace(false) || !self.has_surface() {
            return None;
        }
        let started = Instant::now();
        match self.renderer.render() {
            Ok(()) => Some(started.elapsed().as_micros() as u64),
            Err(error) => {
                self.needs_redraw.set(true);
                crate::input::record_error();
                record_surface_error(format!("gl render: {error}"));
                None
            }
        }
    }

    /// 取走本帧 `eglSwapBuffers` 的耗时（µs）。
    fn take_swap_us(&self) -> u64 {
        self.egl.take_swap_us()
    }

    /// 按代际应用 surface 变化：重建原生窗口 + 重绑 EGLSurface，或解绑等待重建。
    fn apply_surface(&self, generation: u64, current: Option<(u64, u32, u32)>) {
        if generation == self.generation.get() {
            return;
        }
        self.generation.set(generation);
        match current {
            Some((surface_id, width, height)) => {
                let native = match NativeWindowHandle::new(surface_id, width, height) {
                    Ok(native) => native,
                    Err(error) => {
                        record_surface_error(format!("surface {surface_id}: {error}"));
                        return;
                    }
                };
                if let Err(error) = self.egl.rebind(native.ptr(), width, height) {
                    record_surface_error(format!("surface {surface_id}: {error}"));
                    return;
                }
                SURFACE_BINDS.fetch_add(1, Ordering::Relaxed);
                if let Ok(mut slot) = SURFACE_SIZE.lock() {
                    *slot = (width, height);
                }
                *self.surface.borrow_mut() = GlSurface {
                    handle: Some(native),
                    width,
                    height,
                };
                let size = PhysicalSize::new(width, height);
                let changed = self.size.get() != size;
                self.size.set(size);
                if changed {
                    let scale_factor = self.window.scale_factor();
                    self.window.dispatch_event(WindowEvent::Resized {
                        size: LogicalSize::new(
                            width as f32 / scale_factor,
                            height as f32 / scale_factor,
                        ),
                    });
                }
                self.window.request_redraw();
            }
            None => {
                self.egl.detach();
                if let Ok(mut slot) = SURFACE_SIZE.lock() {
                    *slot = (0, 0);
                }
                *self.surface.borrow_mut() = GlSurface {
                    handle: None,
                    width: 0,
                    height: 0,
                };
                self.needs_redraw.set(false);
            }
        }
    }
}

impl WindowAdapter for GlWindow {
    fn window(&self) -> &Window {
        &self.window
    }

    fn renderer(&self) -> &dyn Renderer {
        &self.renderer
    }

    fn size(&self) -> PhysicalSize {
        self.size.get()
    }

    fn set_size(&self, size: i_slint_core::api::WindowSize) {
        let scale_factor = self.window.scale_factor();
        self.size.set(size.to_physical(scale_factor));
        self.window.dispatch_event(WindowEvent::Resized {
            size: size.to_logical(scale_factor),
        });
    }

    fn request_redraw(&self) {
        self.needs_redraw.set(true);
    }

    fn internal(&self, _: InternalToken) -> Option<&dyn WindowAdapterInternal> {
        Some(self)
    }
}

impl WindowAdapterInternal for GlWindow {
    fn input_method_request(&self, request: InputMethodRequest) {
        refresh_ime(
            &self.active_ime,
            &self.ime_handler,
            window_input_scale(self.window.scale_factor()),
            request,
        );
    }

    fn handle_focus_change(&self, _old: Option<ItemRc>, new: Option<ItemRc>) {
        crate::clear_ime_on_blur(&self.active_ime, &self.ime_handler, new.is_some());
    }

    fn safe_area_inset(&self) -> i_slint_core::lengths::PhysicalEdges {
        crate::safe_area_insets()
    }
}

struct GlPlatform {
    window: Rc<GlWindow>,
    pending: Pending,
    surface_source: SurfaceSource,
    on_frame: FrameCallback,
}

impl Platform for GlPlatform {
    fn create_window_adapter(&self) -> Result<Rc<dyn WindowAdapter>, PlatformError> {
        Ok(self.window.clone())
    }

    fn run_event_loop(&self) -> Result<(), PlatformError> {
        QUIT.store(false, Ordering::Relaxed);
        loop {
            let (generation, current) = (self.surface_source)();
            self.window.apply_surface(generation, current);
            crate::apply_pending_resize_gl(&self.window);
            if crate::take_safe_area_dirty() {
                crate::apply_safe_area_insets(&self.window.window);
            }
            let input_scale = window_input_scale(self.window.window.scale_factor());
            dispatch_events(&self.window.window, input_scale, &self.window.active_ime);
            i_slint_core::platform::update_timers_and_animations();
            let callbacks: Vec<_> = self
                .pending
                .lock()
                .ok()
                .map(|mut queue| queue.drain(..).collect())
                .unwrap_or_default();
            for callback in callbacks {
                callback();
            }
            if QUIT.load(Ordering::Relaxed) {
                break;
            }
            if PAUSED.load(Ordering::Relaxed) {
                crate::input::wait_for_work(Duration::from_millis(50));
                continue;
            }
            if self.window.needs_redraw.get() {
                if !self.window.has_surface() {
                    self.window.needs_redraw.set(false);
                    crate::metrics::record_present_skip();
                } else if let Some(total_us) = self.window.draw_if_needed() {
                    let swap_us = self.window.take_swap_us().min(total_us);
                    crate::metrics::record_gl_frame(total_us, swap_us);
                    if let Some(callback) = self.on_frame.borrow_mut().as_mut() {
                        callback(total_us);
                    }
                }
            }
            let timeout = i_slint_core::platform::duration_until_next_timer_update()
                .unwrap_or(Duration::from_millis(16))
                .min(Duration::from_millis(16))
                .max(Duration::from_millis(4));
            crate::input::wait_for_work(timeout);
        }
        Ok(())
    }

    fn new_event_loop_proxy(&self) -> Option<Box<dyn i_slint_core::platform::EventLoopProxy>> {
        Some(Box::new(OhosEventLoopProxy {
            pending: self.pending.clone(),
        }))
    }
}

/// 建 GL 窗口并安装 Slint 平台。
///
/// - `native`：首个 surface 的原生窗口，由本窗口持有（EGLSurface 引用它）。
/// - `generation`：`SURFACE_REQUEST` 的当前代际，与 `surface_source` 对齐。
/// - `surface_source`：每轮事件循环取一次 `(generation, Option<(id,w,h)>)`，
///   变化时重建原生窗口并重绑 EGLSurface。
/// - `on_frame`：每成功呈现一帧回调一次（微秒）。
pub fn init(
    native: NativeWindowHandle,
    width: u32,
    height: u32,
    scale_factor: f32,
    generation: u64,
    surface_source: impl Fn() -> (u64, Option<(u64, u32, u32)>) + 'static,
    on_frame: impl FnMut(u64) + 'static,
) -> Result<(Rc<GlWindow>, String), String> {
    let egl = crate::egl::OhosEgl::new(native.ptr())?;
    let control = egl.control();
    let info = format!("{} | {}", egl.info(), egl.graphics_api_info());
    let renderer = FemtoVGRenderer::new(egl).map_err(|error| format!("femtovg: {error}"))?;
    let ime_handler = Arc::new(Mutex::new(None));
    let window = Rc::new_cyclic(|window: &Weak<GlWindow>| GlWindow {
        window: Window::new(window.clone()),
        renderer,
        egl: control,
        surface: RefCell::new(GlSurface {
            handle: Some(native),
            width,
            height,
        }),
        generation: Cell::new(generation),
        needs_redraw: Cell::new(true),
        size: Cell::new(PhysicalSize::new(width, height)),
        active_ime: RefCell::new(None),
        ime_handler: ime_handler.clone(),
    });
    let pending = Arc::new(Mutex::new(VecDeque::new()));
    let on_frame: FrameCallback = Rc::new(RefCell::new(Some(Box::new(on_frame))));
    crate::note_initial_scale(scale_factor);
    SURFACE_BINDS.store(1, Ordering::Relaxed);
    if let Ok(mut slot) = SURFACE_SIZE.lock() {
        *slot = (width, height);
    }
    slint::platform::set_platform(Box::new(GlPlatform {
        window: window.clone(),
        pending,
        surface_source: Box::new(surface_source),
        on_frame,
    }))
    .map_err(|error| format!("set_platform: {error}"))?;
    window
        .window
        .dispatch_event(WindowEvent::ScaleFactorChanged { scale_factor });
    window
        .window
        .set_size(i_slint_core::api::WindowSize::from(LogicalSize::new(
            width as f32 / scale_factor,
            height as f32 / scale_factor,
        )));
    Ok((window, info))
}

impl GlWindow {
    pub fn set_ime_handler(&self, handler: impl FnMut(crate::input::ImeRequest) + Send + 'static) {
        if let Ok(mut slot) = self.ime_handler.lock() {
            *slot = Some(Box::new(handler));
        }
    }

    /// GL 侧的 surface 绑定计数（CPU 路径有自己的一套）。
    pub fn surface_binds(&self) -> u64 {
        SURFACE_BINDS.load(Ordering::Relaxed)
    }

    /// 最近一次 surface 错误，便于 `uiStats` 排查黑屏。
    pub fn surface_error(&self) -> String {
        SURFACE_ERROR
            .lock()
            .ok()
            .and_then(|slot| slot.clone())
            .unwrap_or_else(|| "none".to_string())
    }

    pub fn surface_size(&self) -> (u32, u32) {
        let surface = self.surface.borrow();
        (surface.width, surface.height)
    }

    /// 清零 GL 侧计数（新一轮测量前）。
    pub fn reset_surface_stats() {
        SURFACE_BINDS.store(0, Ordering::Relaxed);
        if let Ok(mut slot) = SURFACE_ERROR.lock() {
            *slot = None;
        }
    }
}
