// concat-harmony NAPI 类型声明（与 Rust #[napi] 导出一一对应，Phase 2 基准面）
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
  hardware: boolean
  elapsedMs: number
  decodeMs: number
  compositeMs: number
  // 合成拆段（docs/23）：交帧（submit）与等读回（collect），以及交帧里
  // 的上传（write_texture + upload pass）与错误域解析。
  compositeSubmitMs: number
  compositeWaitMs: number
  compositePollMs: number
  compositeCopyMs: number
  // 外部纹理通路里"提"的两段（docs/28 §三）：等编码器给出空闲输入槽
  // （query_input）与取该槽 native buffer 的累计；其余通路为 0。
  compositeSlotMs: number
  compositeSlotNativeMs: number
  uploadMs: number
  scopeMs: number
  encodeMs: number
  outputBytes: number
  output: string
  // 这一趟的通路（docs/21）：gpu-nv12 / gpu-rgba / cpu-sws-nv12。
  path: string
}

export interface CodecCapability {
  encodeH264: boolean
  encodeHevc: boolean
  decodeH264: boolean
  decodeHevc: boolean
  encoderName: string
  maxInstances: number
  annexbFilter: boolean
  width: number
  height: number
}

export interface DecodeStats {
  decoder: string
  hardware: boolean
  frames: number
  elapsedMs: number
  perFrameMs: number
  trace: string
}

// 硬解/软解像素一致性（Phase 3 P0-1）
export interface DecodeCompareStats {
  hardDecoder: string
  softDecoder: string
  frames: number
  width: number
  height: number
  hardMs: number
  softMs: number
  meanDiff: number
  maxDiff: number
  largePct: number
  trace: string
  note: string
}

// Phase 3 预览状态（docs/07）：status 为 playing/paused/ended/error/stopped/idle，
// mode 为 direct（解码帧直传）或 gpu（合成器出图）。
export interface PreviewStatus {
  status: string
  playing: boolean
  width: number
  height: number
  positionMs: number
  durationMs: number
  frames: number
  fps: number
  decodeMs: number
  compositeMs: number
  presentMs: number
  adapter: string
  backend: string
  mode: string
  layers: number
  // 当前帧交给合成器的效果 pass 数（多 pass 包展开计数）。
  effects: number
  // 当前帧是否有蒙版裁剪（wipe / 形状画中画）。
  masked: boolean
  // 本轮效果包试编译摘要，空串表示没有效果。
  trial: string
  // 时间线是否带可播音轨（PCM 已混好、OH_AudioRenderer 已建）。
  audio: boolean
  // 设备采样时钟换算的播放位置（毫秒）。
  audioPositionMs: number
  // 音频时钟与画面位置差（毫秒）；正=声音领先。
  audioDriftMs: number
  // 音频回调欠载次数。
  audioUnderflows: number
  // 设备报告的输出延迟（毫秒）。
  audioLatencyMs: number
  // 混音说明（48kHz/2ch 时长 · 混音耗时）。
  audioNote: string
  // 流式音频环里已备好的时长（毫秒）与环容量（毫秒），docs/14。
  audioBufferedMs: number
  audioRingMs: number
  // 音频窗口（2048 帧）的平均解码耗时。
  audioDecodeMs: number
  // 音频窗口的峰值解码耗时（切点打开解码器时抬高，docs/15）。
  audioDecodeMaxMs: number
  // 画面单帧解码峰值与"超过帧预算 1.5 倍"的帧数（docs/16）。
  videoDecodeMaxMs: number
  videoDecodeSpikes: number
  // 时间轴推进的帧数（frames）之外：真正上屏的帧数与被丢弃的展示帧数。
  presentedFrames: number
  framesDropped: number
  // 音频领先画面的峰值（毫秒，绝对值；seek 后重置）。
  audioDriftMaxMs: number
  // 起播/跳转后 1s 内的 A/V 峰值（毫秒）：设备 preroll 只在这一段出现（docs/17）。
  audioDriftStartupMaxMs: number
  // 画面解码策略一行：信号/位深/软硬解/抽帧/实测 ms/帧（docs/14）。
  videoNote: string
  error: string
}

// 带音频导出（docs/12）：视频三段计时 + 混音/编码/封装 + 回读校验。
export interface AudioRenderStats {
  frames: number
  width: number
  height: number
  encoder: string
  hardware: boolean
  elapsedMs: number
  decodeMs: number
  compositeMs: number
  encodeMs: number
  videoBytes: number
  outputBytes: number
  output: string
  audioEncoder: string
  audioHardware: boolean
  audioMixMs: number
  audioEncodeMs: number
  audioBytes: number
  audioPackets: number
  audioAdts: boolean
  audioDelayMs: number
  audioCodec: string
  audioChannels: number
  audioRate: number
  audioDurationMs: number
  audioSamples: number
  audioPeak: number
  audioRmsDbfs: number
  muxMs: number
  note: string
}

// AAC 编码器对照（docs/12）：平台 vs FFmpeg，同一 10s 音轨。
export interface AacBenchStats {
  platformEncoder: string
  platformHardware: boolean
  platformMixMs: number
  platformEncodeMs: number
  platformBytes: number
  platformPackets: number
  platformAdts: boolean
  platformDelayMs: number
  platformPeak: number
  platformRmsDbfs: number
  platformDurationMs: number
  platformSamples: number
  ffmpegMixMs: number
  // FFmpeg 编码器打开时声明的目标码率（kbps），docs/13 用来区分
  // 「设置没传到」与「内容不需要那些比特」。
  ffmpegTargetKbps: number
  platformKbps: number
  ffmpegKbps: number
  noisePlatformKbps: number
  noiseFfmpegKbps: number
  ffmpegBytes: number
  ffmpegPackets: number
  ffmpegPeak: number
  ffmpegRmsDbfs: number
  ffmpegDurationMs: number
  ffmpegSamples: number
  note: string
}

// 10-bit 编码出口实测（docs/20）：深帧 RGBA64 → RGBA1010102 → HEVC Main 10，
// 再从平台解码器回读前两张色卡，验证通道顺序与十位样本。
export interface DepthEncodeStats {
  frames: number
  width: number
  height: number
  decodeMs: number
  packMs: number
  encodeMs: number
  encodePerFrameMs: number
  bytes: number
  measuredKbps: number
  askedKbps: number
  profileIdc: number
  sourceMax: number
  redWord: string
  blueWord: string
  layoutOk: boolean
  note: string
  output: string
}

// 编码器输入口 A/B（docs/21）：同一段源，NV12+swscale 对 RGBA 直喂。
export interface InputBenchStats {
  width: number
  height: number
  frames: number
  nv12PerFrameMs: number
  rgbaPerFrameMs: number
  nv12Bytes: number
  rgbaBytes: number
  report: string
}

export declare const probeMedia: (path: string) => MediaSummary
export declare const codecCapability: (width: number, height: number) => CodecCapability
export declare const renderClip: (
  input: string,
  output: string,
  frames: number,
  fade: number,
  codec: string,
  scaleWidth: number,
  scaleHeight: number,
) => RenderStats
export declare const renderClipWithAudio: (
  input: string,
  audio: string,
  output: string,
  frames: number,
  fade: number,
  codec: string,
  scaleWidth: number,
  scaleHeight: number,
  audioEncoder: string,
  withAudio: boolean,
  decodeAhead: boolean,
) => Promise<AudioRenderStats>
export declare const renderProjectWithAudio: (
  timelineJson: string,
  output: string,
  codec: string,
  scaleWidth: number,
  scaleHeight: number,
  withAudio: boolean,
  bitrateKbps: number,
  cbr: boolean,
  quality: number,
) => Promise<AudioRenderStats>
export declare const audioAacBench: (tone: string, dir: string) => Promise<AacBenchStats>
// 读回直写编码器输入缓冲的切片渲染（docs/24）：与 renderClipRate 同一条
// GPU NV12 管线，只把读回换成"映射的字节直接写进 OH 输入缓冲"。
export declare const renderClipDirect: (
  input: string,
  output: string,
  frames: number,
  fade: number,
  codec: string,
  scaleWidth: number,
  scaleHeight: number,
  kbps: number,
  cbr: boolean,
) => Promise<RenderStats>
// 零拷贝外部纹理的切片渲染（docs/26、docs/28）：`pipeline` 为 true 时留一帧
// 在飞、下一帧提交后再 poll，false 即提交后当场等（同轮 A/B 的对照）。
export declare const renderClipExternal: (
  input: string,
  output: string,
  frames: number,
  fade: number,
  codec: string,
  scaleWidth: number,
  scaleHeight: number,
  kbps: number,
  cbr: boolean,
  pipeline: boolean,
) => Promise<RenderStats>
// GPU 直出 YUV 到编码器的 native buffer（docs/29）：合成目标换成编码器那块
// NV12 输入缓冲（按行跨距导入成一块 R8 图），编码器不再做 RGBA→NV12；
// drainEvery=1 为旧行为，4 为每四帧批量取尽可用输出。
export declare const renderClipExternalNv12: (
  input: string,
  output: string,
  frames: number,
  fade: number,
  codec: string,
  scaleWidth: number,
  scaleHeight: number,
  kbps: number,
  cbr: boolean,
  pipeline: boolean,
  drainEvery: number,
) => Promise<RenderStats>
// 自动出口（docs/30）：按输出尺寸选直出或读回，调用方只给尺寸与码率。
// forceCompute 让 NV12 走单次 compute dispatch（docs/37 的同机 A/B）；
// decodeAhead 把解码搬到独立线程（docs/38）；hashInput 记录编码前逐帧
// NV12 摘要（docs/40）；tailPace 让最后 N 帧按编码器消费速率喂（docs/42）；
// quality 是 CQ 固定质量（0 关，-1/-2/-3 取平台质量范围的 min/mid/max）。
export declare const renderClipAuto: (
  input: string,
  output: string,
  frames: number,
  fade: number,
  codec: string,
  scaleWidth: number,
  scaleHeight: number,
  kbps: number,
  cbr: boolean,
  pipeline: boolean,
  drainEvery: number,
  forceCompute: boolean,
  decodeAhead: boolean,
  hashInput: boolean,
  tailPace: number,
  quality: number,
) => Promise<RenderStats>
// Vulkan 驱动扩展探测（docs/24 §二）：看有没有 VK_OHOS_external_memory
// 这类把 OH_NativeBuffer 当外部显存的口子。
export declare const vulkanExtProbe: () => string
// surface / input buffer → Vulkan 导入探针（docs/25、docs/25 §九）：35 整幅写，
// 36 只导入，37 局部写，38/39 external-memory，40 DeviceWaitIdle，
// 41 输入 buffer，42 导入期间持续持有 native-buffer 引用；43 与 42 精确
// 只差引用生命周期，用于判断崩溃是否由引用提前释放造成。
export declare const vulkanSurfaceProbe: (dir: string, write: boolean, probeId: number) => string
// wgpu 合成直接渲染进 OH 输入 buffer 的外部纹理（docs/25 §十）。
export declare const wgpuInputProbe: (dir: string, frames: number) => string
// 外部 NV12 槽 push 拆账探针（docs/30 §三）：by_capacity=true 推槽容量，
// false 推画面字节；drainEvery 控制查询间隔，报告与码流按间隔分开命名。
export declare const nv12PushBench: (dir: string, frames: number, byCapacity: boolean, drainEvery: number) => Promise<string>

// 10-bit / HDR 解码评估（docs/13）：能力清单 + RGBA1010102/NV12 两路实测。
export interface HdrDecodeStats {
  hevcProfiles: string
  hevcPixelFormats: string
  h264Profiles: string
  h264PixelFormats: string
  rgbaFrames: number
  rgbaMs: number
  rgbaPerFrameMs: number
  rgbaBytes: number
  rgbaOk: boolean
  rgbaNote: string
  nv12Frames: number
  nv12Ms: number
  nv12PerFrameMs: number
  nv12Bytes: number
  nv12Ok: boolean
  nv12Note: string
  width: number
  height: number
  note: string
}
export declare const decodeHdrBench: (input: string, frames: number) => Promise<HdrDecodeStats>
export declare const decodeBench: (
  input: string,
  frames: number,
  hardware: boolean,
) => DecodeStats
export declare const decodeCompare: (input: string, frames: number) => DecodeCompareStats
export declare const previewOpen: (
  surfaceId: string,
  path: string,
  width: number,
  height: number,
  hardware: boolean,
  compose: boolean,
  audio: boolean,
) => PreviewStatus
// 多片段/多轨预览：clipsJson 见 docs/09/10（每片段一条视频轨，含淡入淡出/变换/effects/mask）。
export declare const previewOpenTimeline: (
  surfaceId: string,
  clipsJson: string,
  width: number,
  height: number,
  hardware: boolean,
  compose: boolean,
  audio: boolean,
) => PreviewStatus
export declare const previewPlay: () => PreviewStatus
export declare const previewPause: () => PreviewStatus
export declare const previewSeek: (positionMs: number) => PreviewStatus
export declare const previewStop: () => PreviewStatus
export declare const previewStatus: () => PreviewStatus
// HDR/宽色域源是否走 16 位深帧（docs/14）：true = 合成器 BT.2390 色调映射，
// false = 旧的 8 位 swscale 转换（画面发灰，用于 A/B）。下一次打开生效。
export declare const previewHdrDeep: (deep: boolean) => void
// 非 1080p 表面的深帧代理（docs/15）：true = 解码端缩到表面（swscale rgba64），
// false = 全尺寸解码、GPU 缩（1080p 深帧每帧 16MB 上传）。下一次打开生效。
export declare const previewDeepProxy: (enabled: boolean) => void
// 深帧代理五态（docs/16/19）：0 全尺寸 / 1 缩到表面 / 2 小代理（1280x720）
// / 3 半代理（960x540）/ 4 中代理（1600x900）。
export declare const previewDeepProxyMode: (mode: number) => void
// 解码跟不上音频时钟时是否丢展示帧（顺序解码、不上屏）。默认开。
export declare const previewDropLate: (enabled: boolean) => void
// 预览线程诊断轨迹（最近 120 行，换行分隔）。
export declare const previewTrace: () => string

// 关键：ArkTS 侧必须用【默认导入】`import x from 'libX.so'`——命名导入
// `{ probeMedia }` 会被归一化成 NMM 命名模块查找（只查系统目录）而失败。
// 默认导入走直接绑定，与官方 Native C++ 模板一致。
declare const native: {
  probeMedia: (path: string) => MediaSummary
  codecCapability: (width: number, height: number) => CodecCapability
  // 能力全枚举（docs/19）：GetCapabilityList 摊开每个 MIME 的所有实例，
  // 含尺寸/帧率范围、profile→level、输出格式与 4K/1440p/1080p 探针。
  capabilityDump: () => string
  // 解码器开箱探针（docs/19）：4K/1080p × 按 MIME/按名字，逐步骤报错误码。
  decoderProbe: () => string
  // 编码器开箱探针（docs/20）：avc/hevc × 1080p/4K × NV12/RGBA/RGBA1010102。
  encoderProbe: () => string
  // 编码器吃数据探针（docs/20）：每档推三帧合成画面，看输入口真收不收。
  encoderPushProbe: () => string
  // 编码器 surface 输入口探针（docs/21 §八.1）：读 BufferHandle 的
  // format/stride/size，看平台实际要 NV12、P010 还是 RGBA1010102。
  encoderSurfaceProbe: () => string
  // surface 十位出口（docs/22）：configure 与 buffer 同口径四档对照，
  // 码流写进 dir 下的 surface-*.h265，桌面 ffprobe 校验 profile 与位深。
  encoderSurface10Bit: (dir: string) => string
  // 指定码率的切片渲染（docs/20）：kbps 目标 + cbr 恒定/可变。
  renderClipRate: (
    input: string,
    output: string,
    frames: number,
    fade: number,
    codec: string,
    scaleWidth: number,
    scaleHeight: number,
    kbps: number,
    cbr: boolean,
  ) => RenderStats
  // 10-bit 编码出口实测（docs/20）：10-bit 源 → HEVC Main 10（RGBA1010102）。
  encode10BitBench: (
    input: string,
    output: string,
    frames: number,
    kbps: number,
    cbr: boolean,
  ) => Promise<DepthEncodeStats>
  // 合成/输入口 A/B 的切片渲染（docs/21）：planar 让 GPU 直接出 NV12，
  // inputFormat 选编码器输入（"rgba" 直喂，其余 NV12）。
  renderClipEx: (
    input: string,
    output: string,
    frames: number,
    fade: number,
    codec: string,
    scaleWidth: number,
    scaleHeight: number,
    kbps: number,
    cbr: boolean,
    planar: boolean,
    inputFormat: string,
  ) => Promise<RenderStats>
  // 编码器输入口 A/B（docs/21）：NV12+swscale 对 RGBA 直喂，回读比色。
  encodeInputBench: (
    input: string,
    dir: string,
    frames: number,
    kbps: number,
    cbr: boolean,
  ) => Promise<InputBenchStats>
  renderClip: (
    input: string,
    output: string,
    frames: number,
    fade: number,
    codec: string,
    scaleWidth: number,
    scaleHeight: number,
  ) => RenderStats
  renderClipWithAudio: (
    input: string,
    audio: string,
    output: string,
    frames: number,
    fade: number,
    codec: string,
    scaleWidth: number,
    scaleHeight: number,
    audioEncoder: string,
    withAudio: boolean,
    decodeAhead: boolean,
  ) => Promise<AudioRenderStats>
  renderProjectWithAudio: (
    timelineJson: string,
    output: string,
    codec: string,
    scaleWidth: number,
    scaleHeight: number,
    withAudio: boolean,
    bitrateKbps: number,
    cbr: boolean,
    quality: number,
  ) => Promise<AudioRenderStats>
  audioAacBench: (tone: string, dir: string) => Promise<AacBenchStats>
  // 读回直写编码器输入缓冲（docs/24）。
  renderClipDirect: (
    input: string,
    output: string,
    frames: number,
    fade: number,
    codec: string,
    scaleWidth: number,
    scaleHeight: number,
    kbps: number,
    cbr: boolean,
  ) => Promise<RenderStats>
  renderClipExternal: (
    input: string,
    output: string,
    frames: number,
    fade: number,
    codec: string,
    scaleWidth: number,
    scaleHeight: number,
    kbps: number,
    cbr: boolean,
    pipeline: boolean,
  ) => Promise<RenderStats>
  // GPU 直出 YUV 到编码器的 native buffer（docs/29）。
  renderClipExternalNv12: (
    input: string,
    output: string,
    frames: number,
    fade: number,
    codec: string,
    scaleWidth: number,
    scaleHeight: number,
    kbps: number,
    cbr: boolean,
    pipeline: boolean,
    drainEvery: number,
  ) => Promise<RenderStats>
  // 自动出口（docs/30）：按尺寸选直出/读回。forceCompute 走单次 compute。
  // decodeAhead 把解码搬到独立线程（docs/38）；hashInput 记录编码前摘要（docs/40）；
  // tailPace 让最后 N 帧按编码器消费速率喂（docs/42）；quality 是 CQ 质量点。
  renderClipAuto: (
    input: string,
    output: string,
    frames: number,
    fade: number,
    codec: string,
    scaleWidth: number,
    scaleHeight: number,
    kbps: number,
    cbr: boolean,
    pipeline: boolean,
    drainEvery: number,
    forceCompute: boolean,
    decodeAhead: boolean,
    hashInput: boolean,
    tailPace: number,
    quality: number,
  ) => Promise<RenderStats>
  // Vulkan 扩展探测（docs/24 §二）。
  vulkanExtProbe: () => string
  // surface / input buffer → Vulkan 导入探针（docs/25、docs/25 §九）。
  vulkanSurfaceProbe: (dir: string, write: boolean, probeId: number) => string
  wgpuInputProbe: (dir: string, frames: number) => string
  // 外部 NV12 槽 push 拆账探针（docs/30 §三）。
  nv12PushBench: (dir: string, frames: number, byCapacity: boolean, drainEvery: number) => Promise<string>
  decodeHdrBench: (input: string, frames: number) => Promise<HdrDecodeStats>
  decodeBench: (input: string, frames: number, hardware: boolean) => DecodeStats
  decodeCompare: (input: string, frames: number) => DecodeCompareStats
  previewOpen: (
    surfaceId: string,
    path: string,
    width: number,
    height: number,
    hardware: boolean,
    compose: boolean,
    audio: boolean,
  ) => PreviewStatus
  previewOpenTimeline: (
    surfaceId: string,
    clipsJson: string,
    width: number,
    height: number,
    hardware: boolean,
    compose: boolean,
    audio: boolean,
  ) => PreviewStatus
  previewPlay: () => PreviewStatus
  previewPause: () => PreviewStatus
  previewSeek: (positionMs: number) => PreviewStatus
  previewStop: () => PreviewStatus
  previewStatus: () => PreviewStatus
  previewHdrDeep: (deep: boolean) => void
  previewDeepProxy: (enabled: boolean) => void
  previewDeepProxyMode: (mode: number) => void
  previewDropLate: (enabled: boolean) => void
  previewTrace: () => string
}
export default native
