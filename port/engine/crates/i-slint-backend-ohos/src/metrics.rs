//! 运行时直方图：输入分发延迟、渲染+上屏耗时、帧间隔与 jank。
//!
//! 分位数用固定对数桶统计（O(1) 记录、无分配、无锁竞争以外的开销），桶上界即
//! 保守分位值：报告值不会小于真实值。M0 门禁要的是量级判断（p95 ≤ 16.7ms），
//! 桶粒度足够；需要精确值时按 `max_us` 与 `sum_us` 交叉核对。

use std::sync::atomic::{AtomicU64, Ordering};

/// 桶上界（µs）。最后一桶为 `>= 1s`。
const EDGES_US: [u64; 15] = [
    500, 1_000, 2_000, 4_000, 6_000, 8_000, 10_000, 12_500, 16_700, 25_000, 33_300, 50_000,
    100_000, 250_000, 1_000_000,
];

const BUCKETS: usize = EDGES_US.len() + 1;

/// 一个固定桶直方图。
pub struct Histogram {
    buckets: [AtomicU64; BUCKETS],
    count: AtomicU64,
    sum_us: AtomicU64,
    max_us: AtomicU64,
}

impl Histogram {
    pub const fn new() -> Self {
        Self {
            buckets: [const { AtomicU64::new(0) }; BUCKETS],
            count: AtomicU64::new(0),
            sum_us: AtomicU64::new(0),
            max_us: AtomicU64::new(0),
        }
    }

    pub fn record(&self, us: u64) {
        let index = bucket_of(us);
        self.buckets[index].fetch_add(1, Ordering::Relaxed);
        self.count.fetch_add(1, Ordering::Relaxed);
        self.sum_us.fetch_add(us, Ordering::Relaxed);
        self.max_us.fetch_max(us, Ordering::Relaxed);
    }

    pub fn count(&self) -> u64 {
        self.count.load(Ordering::Relaxed)
    }

    pub fn max(&self) -> u64 {
        self.max_us.load(Ordering::Relaxed)
    }

    pub fn mean(&self) -> u64 {
        let count = self.count();
        if count == 0 {
            return 0;
        }
        self.sum_us.load(Ordering::Relaxed) / count
    }

    /// 分位值（桶上界，末桶返回实测最大值）。
    pub fn percentile(&self, fraction: f64) -> u64 {
        let count = self.count();
        if count == 0 {
            return 0;
        }
        let target = ((count as f64) * fraction.clamp(0.0, 1.0)).ceil().max(1.0) as u64;
        let mut cumulative = 0u64;
        for (index, bucket) in self.buckets.iter().enumerate() {
            cumulative += bucket.load(Ordering::Relaxed);
            if cumulative >= target {
                return if index + 1 == BUCKETS {
                    self.max()
                } else {
                    EDGES_US[index]
                };
            }
        }
        self.max()
    }

    /// 超过 `limit_us` 的样本数（jank 计数）。
    pub fn above(&self, limit_us: u64) -> u64 {
        let mut total = 0u64;
        for (index, bucket) in self.buckets.iter().enumerate() {
            let upper = if index + 1 == BUCKETS {
                u64::MAX
            } else {
                EDGES_US[index]
            };
            if upper > limit_us {
                total += bucket.load(Ordering::Relaxed);
            }
        }
        total
    }

    pub fn reset(&self) {
        for bucket in &self.buckets {
            bucket.store(0, Ordering::Relaxed);
        }
        self.count.store(0, Ordering::Relaxed);
        self.sum_us.store(0, Ordering::Relaxed);
        self.max_us.store(0, Ordering::Relaxed);
    }

    /// 追加到报告串：`<name>_count/_avg_us/_p50_us/_p95_us/_p99_us/_max_us`。
    fn report_into(&self, name: &str, out: &mut String) {
        out.push_str(&format!(
            "{name}_count={} {name}_avg_us={} {name}_p50_us={} {name}_p95_us={} {name}_p99_us={} {name}_max_us={} ",
            self.count(),
            self.mean(),
            self.percentile(0.50),
            self.percentile(0.95),
            self.percentile(0.99),
            self.max()
        ));
    }
}

fn bucket_of(us: u64) -> usize {
    for (index, edge) in EDGES_US.iter().enumerate() {
        if us <= *edge {
            return index;
        }
    }
    BUCKETS - 1
}

pub static INPUT_LATENCY: Histogram = Histogram::new();
/// 回调入队到 Slint 分发（不含 ArkUI 自身投递）。
pub static INPUT_QUEUE: Histogram = Histogram::new();
pub static IME_LATENCY: Histogram = Histogram::new();
/// 渲染 + 上屏耗时（一帧的 CPU 成本）。
pub static FRAME_US: Histogram = Histogram::new();
/// 相邻两帧上屏的间隔（是否按时刷新）。
pub static FRAME_INTERVAL: Histogram = Histogram::new();
/// GL 路径：CPU 侧渲染 + 命令提交（总帧时间减去 swap）。
pub static GL_RENDER_US: Histogram = Histogram::new();
/// GL 路径：`eglSwapBuffers` 阻塞耗时（等合成器/vsync）。
pub static GL_SWAP_US: Histogram = Histogram::new();

static PRESENT_SKIPS: AtomicU64 = AtomicU64::new(0);
static FRAME_LAST_NS: AtomicU64 = AtomicU64::new(0);
/// GL 路径慢帧归因计数：render 超预算 / swap 超预算 / 两者都超。
static GL_RENDER_OVER: AtomicU64 = AtomicU64::new(0);
static GL_SWAP_OVER: AtomicU64 = AtomicU64::new(0);
static GL_BOTH_OVER: AtomicU64 = AtomicU64::new(0);

/// 记录一帧：`render_us` 为本帧渲染+上屏耗时，内部按上次记录算帧间隔。
pub fn record_frame(render_us: u64) {
    FRAME_US.record(render_us);
    let now = monotonic_ns();
    if now == 0 {
        return;
    }
    let last = FRAME_LAST_NS.swap(now, Ordering::Relaxed);
    if last != 0 && last < now {
        FRAME_INTERVAL.record((now - last) / 1_000);
    }
}

pub fn record_present_skip() {
    PRESENT_SKIPS.fetch_add(1, Ordering::Relaxed);
}

/// 记录一帧 GL：`total_us` 为 render+swap，`swap_us` 为其中 `eglSwapBuffers` 的阻塞时间。
/// 两者相减即 CPU 侧渲染与命令提交成本；慢帧按两段分别归因。
pub fn record_gl_frame(total_us: u64, swap_us: u64) {
    record_frame(total_us);
    let swap = swap_us.min(total_us);
    let render = total_us - swap;
    GL_RENDER_US.record(render);
    GL_SWAP_US.record(swap);
    let render_over = render > 16_700;
    let swap_over = swap > 16_700;
    if render_over {
        GL_RENDER_OVER.fetch_add(1, Ordering::Relaxed);
    }
    if swap_over {
        GL_SWAP_OVER.fetch_add(1, Ordering::Relaxed);
    }
    if render_over && swap_over {
        GL_BOTH_OVER.fetch_add(1, Ordering::Relaxed);
    }
}

pub fn present_skips() -> u64 {
    PRESENT_SKIPS.load(Ordering::Relaxed)
}

/// 一帧超过 16.7ms 的帧数（UI 帧预算），`frame_jank_pct` = 计数 / 帧数。
pub fn jank_frames() -> u64 {
    FRAME_US.above(16_700)
}

pub fn jank_percent() -> f64 {
    let count = FRAME_US.count();
    if count == 0 {
        return 0.0;
    }
    jank_frames() as f64 * 100.0 / count as f64
}

pub fn reset() {
    INPUT_LATENCY.reset();
    INPUT_QUEUE.reset();
    IME_LATENCY.reset();
    FRAME_US.reset();
    FRAME_INTERVAL.reset();
    GL_RENDER_US.reset();
    GL_SWAP_US.reset();
    GL_RENDER_OVER.store(0, Ordering::Relaxed);
    GL_SWAP_OVER.store(0, Ordering::Relaxed);
    GL_BOTH_OVER.store(0, Ordering::Relaxed);
    PRESENT_SKIPS.store(0, Ordering::Relaxed);
    FRAME_LAST_NS.store(0, Ordering::Relaxed);
}

pub fn report() -> String {
    let mut out = String::new();
    INPUT_LATENCY.report_into("input_latency", &mut out);
    INPUT_QUEUE.report_into("input_queue", &mut out);
    IME_LATENCY.report_into("ime_latency", &mut out);
    FRAME_US.report_into("frame", &mut out);
    FRAME_INTERVAL.report_into("frame_gap", &mut out);
    GL_RENDER_US.report_into("gl_render", &mut out);
    GL_SWAP_US.report_into("gl_swap", &mut out);
    out.push_str(&format!(
        "frame_jank={} frame_jank_pct={:.2} present_skips={} gl_render_over={} gl_swap_over={} gl_both_over={}",
        jank_frames(),
        jank_percent(),
        present_skips(),
        GL_RENDER_OVER.load(Ordering::Relaxed),
        GL_SWAP_OVER.load(Ordering::Relaxed),
        GL_BOTH_OVER.load(Ordering::Relaxed)
    ));
    out
}

fn monotonic_ns() -> u64 {
    let mut value = Timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    if unsafe { clock_gettime(1, &mut value) } != 0 {
        return 0;
    }
    (value.tv_sec * 1_000_000_000 + value.tv_nsec).max(0) as u64
}

#[repr(C)]
struct Timespec {
    tv_sec: i64,
    tv_nsec: i64,
}

unsafe extern "C" {
    fn clock_gettime(clock_id: i32, value: *mut Timespec) -> i32;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn percentiles_are_conservative_bucket_bounds() {
        let histogram = Histogram::new();
        for us in [100u64, 200, 300, 400, 5_000, 9_000, 20_000, 120_000] {
            histogram.record(us);
        }
        assert_eq!(histogram.count(), 8);
        assert_eq!(histogram.percentile(0.50), 500);
        assert_eq!(histogram.percentile(0.95), 250_000);
        assert_eq!(histogram.percentile(1.0), 250_000);
        assert_eq!(histogram.max(), 120_000);
        assert_eq!(histogram.above(16_700), 2);
    }

    #[test]
    fn empty_histogram_reports_zero() {
        let histogram = Histogram::new();
        assert_eq!(histogram.percentile(0.95), 0);
        assert_eq!(histogram.mean(), 0);
    }
}
