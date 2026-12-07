// concat-harmony NAPI 类型声明（与 Rust #[napi] 导出一一对应）
export interface MediaSummary {
  codec: string
  width: number
  height: number
  frameRate: number
  durationMs: number
}

export interface RenderStats {
  frames: number
  width: number
  height: number
  encoder: string
  elapsedMs: number
  outputBytes: number
  output: string
}

export declare const probeMedia: (path: string) => MediaSummary
export declare const renderClip: (input: string, output: string, frames: number, fade: number) => RenderStats

// 关键：ArkTS 侧必须用【默认导入】`import x from 'libX.so'`——命名导入
// `{ probeMedia }` 会被归一化成 NMM 命名模块查找（只查系统目录）而失败。
// 默认导入走直接绑定，与官方 Native C++ 模板一致。
declare const native: {
  probeMedia: (path: string) => MediaSummary
  renderClip: (input: string, output: string, frames: number, fade: number) => RenderStats
}
export default native
