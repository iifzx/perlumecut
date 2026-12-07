# Phase 1 尾声留痕：真机离屏渲染验证（任务 05）

> **任务日期**：2026-11-22
> **目标**：concat-cli release 版在 MatePad Pro 13.2（WEB-W00 / HarmonyOS 7.0.0.111 / Kirin 9020）上完成
>   `probe`（媒体探测）+ `render`（解码→GPU 合成→重编码 端到端切片），
>   采集引擎真机首份性能数据，验证坑 9（bindgen ABI）在真实管线中的正确性
> **测试素材**：Big Buck Bunny 360p 10s 1MB（H.264/avc1，`port/testdata/bbb-360p-10s.mp4`）
> **部署方式**：hdc file send → /data/local/tmp/concat/

## 一、hdc 部署踩坑（Windows Git Bash 特供）

1. `hdc file send` 对 `D:/...` 正斜杠本地路径当**相对路径**拼接 cwd（hdc 的 join bug）→
   本地路径必须反斜杠 `D:\\...`
2. Git Bash 的 MSYS 路径转换把远端 `/data/...` 改写成 `C:/Program Files/Git/data/...` →
   **`export MSYS_NO_PATHCONV=1`**
3. release 构建第 11 坑：孤立的 dlltool.exe 调不动 `as`（CreateProcess）→
   dlltool-bin 补 as.exe/ld.exe（docs/04 轮次表已更新）
4. **`concat-cli` 二进制直跑被 SELinux 拒绝**（`u:r:sh:s0` 域对 `data_local_tmp` 类型
   无 exec 权，chcon 被 deny）——ohos NEXT 对 /data/local/tmp 的执行收紧，与 Android
   不同。**定案：跳过 CLI 直跑，切到架构正解 = 引擎 .so 装进 HAP 进程（NAPI 桥）**，
   即 Phase 3 的壳提前落地；后续预览/音频/XComponent 全部复用。
5. napi-build-ohos 的 `OHOS_NDK_HOME` 约定：指向 **native 目录的父级**
   （openharmony SDK 根），自己拼 `{ndk}/native/sysroot` 与 `{ndk}/native/llvm/lib`
   链接搜索路径 → junction `D:\ohos-sdk`（无空格，同 docs/02 做法）。

## 二、执行记录（进行中，随执行回填）

- [ ] 推送 concat-cli（58.6MB）+ bbb.mp4
- [ ] `probe bbb.mp4` —— FFmpeg 静态库在真机上的第一口呼吸
- [ ] `render bbb.mp4 out.mp4 --frames 90 --fade 15` —— 端到端切片
- [ ] 产物拉回核验（MP4 头 / 尺寸 / 可播放性）
- [ ] 性能数据采集（Kirin 9020：解码/合成/编码耗时）

## 三、性能基线（待填）

| 阶段 | 数据 |
|---|---|
| probe | ___ |
| render 90 帧（360p，GPU 合成 + 淡入） | ___ |
| 导出文件大小 | ___ |

## 二、执行记录（更新）

- [x] HAP 构建/签名/安装/拉起全链路命令行自动化（hvigorw + JBR + hdc）
- [x] **probe 真机通过**：`codec=h264 640x360 fr=30 dur=10000` —— FFmpeg 静态库（LGPL 8.1）在 Kirin 9020 上正常工作
- [x] **render 端到端通过**：H.264 软解 → wgpu GPU 合成（90 帧含淡入）→ MPEG-4 编码 → MP4 封装
- [x] 产物拉回宿主核验：`device-out.mp4` 1,113,932 字节，ftyp isom 头有效
- [ ] 性能基线（第二次渲染 hilog 采集，见下）

## 二.5、真机调试踩坑（HarmonyOS NEXT 特供）

1. **CLI 二进制直跑**：SELinux 类型强制（sh 域无 data_local_tmp exec 权）→ 死路，切 HAP。
2. **命名导入陷阱**：`import { f } from 'libX.so'` 被归一化为 `@normalized:Y&&&...` 走 NMM
   **命名模块查找**（只查 /system/lib64/module/），HAP 内 .so 永远不会被 dlopen。
   **必须用默认导入** `import x from 'libX.so'`（官方模板即此形式）。
3. **napi-ohos 对象字段 camelCase**：#[napi(object)] 的字段到 JS 侧是 frameRate/durationMs
   （Rust 侧 snake_case → JS camelCase）。类型声明 .d.ts 也要同步 camel。
4. **异步惯用法**：napi-ohos 1.2 = `#[napi(ts_return_type="Promise<T>")] fn f() -> Result<AsyncTask<T>>`
   （Task 改名 ScopedTask，resolve 收 &Env；AsyncTask 在 bindgen_prelude，不在根导出）。
5. **c_char = u8**：AArch64 ABI 的 char 是 unsigned，C FFI 一律用 core::ffi::c_char。
6. **hilog 直通**：Rust 侧 OH_LOG_Print（libhilog_ndk.z.so，domain 0xC0C0，tag ConcutHarmony）
   —— 原生错误不再依赖 JS 转发。
7. **预构建 .so 接入**：entry/libs/arm64 + oh-package 依赖声明即可进 HAP；
   externalNativeOptions+CMake（file COPY）为可选强化。hvigor DoNativeStrip 会剥离
   调试信息（32.5MB → 28.3MB），缓存判定注意 libs/ 文件时间戳。

## 三、性能基线（第二次渲染，hilog 采集）

（回填中）

## 三、性能基线 ✅（2026-11-22，MatePad Pro 13.2 / Kirin 9020 / HarmonyOS 7.0.0.111）

| 项 | 数据 |
|---|---|
| probe（H.264/360p/10s） | 即时（<1s，含 rawfile 拷贝沙箱） |
| **render 90 帧 640x360**（H.264 软解 → wgpu GPU 合成含 15 帧淡入 → MPEG-4 编码 → MP4 封装） | **0.96s 总耗时，10.7 ms/帧 ≈ 93 fps 吞吐** |
| 输出 | 1088 KB / 1113932 字节（宿主回读核验 ftyp isom 有效） |
| 编码器 | mpeg4（FFmpeg 原生 LGPL 编码器，Phase 2 换 OH_AVCodec 硬编） |

**解读**：Phase 1 基线是"软解 + CPU 侧编码"的最差情形下仍达 93fps 吞吐（360p）。
Phase 2 接 OH_AVCodec 硬编硬解后，1080p/4K 路径才有真正压力；届时基准测试升级为
1080p/4K 全套（解码/合成/编码分段计时）。

## 四、Phase 1 收官清单

- [x] 工具链（docs/02）、FFmpeg ohos（docs/03）、引擎编译（docs/04）
- [x] HAP 壳：DevEco 工程 + concat-harmony NAPI 桥（cdylib 32.5MB）
- [x] 真机 probe + render 端到端验证 + 产物核验
- [x] 全命令行闭环：cargo → hvigorw（JBR）→ sign → hdc install → uitest 驱动 → hilog/layout 读取
- [x] 调试基建：hilog 直通（OH_LOG_Print）、uitest dumpLayout 驱动/读取、Node 解析流水线
- [ ] UI 显示清理（keys= 探针行还原为正式格式，下次部署顺带）
- [ ] 性能放大测试（1080p/4K，待 Phase 2 硬编解码接入后）

## 五、变更留痕

- 新增：`projects/`（DevEco 工程，含注入物）、`port/hap-integration/`（集成暂存区）
- 新增：`port/engine/crates/concat-harmony`（NAPI 桥 crate：probe_media/render_clip）
- 新增：junction `D:\ohos-sdk`（napi-build-ohos 的 OHOS_NDK_HOME 要求）
- 新增：本文档、testdata/layout*.json l*.json hilog.txt device-out.mp4（真机证据链）
