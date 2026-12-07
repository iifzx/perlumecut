// 一次性补丁：基准页结果文本压行（6/7 按钮被挤出屏幕）。跑完即删。
const fs = require('fs');
const p = 'D:/MyData/Mywork_Files/concutharmony/projects/entry/src/main/ets/pages/Index.ets';
let s = fs.readFileSync(p, 'utf8');
let changed = 0;

// 1. capability 三行 → 一行
const capOld = [
  "        `4K 硬编: h264=${cap.encodeH264} hevc=${cap.encodeHevc}\\n` +",
  "        `4K 硬解: h264=${cap.decodeH264} hevc=${cap.decodeHevc}\\n` +",
  "        `encoder=${cap.encoderName} instances=${cap.maxInstances} annexb=${cap.annexbFilter}`",
].join('\n');
const capNew = "        `4K 硬编 h264=${cap.encodeH264} hevc=${cap.encodeHevc} · 硬解 h264=${cap.decodeH264} hevc=${cap.decodeHevc} · ${cap.encoderName} x${cap.maxInstances}`";
if (s.includes(capOld)) { s = s.replace(capOld, capNew); changed++; }

// 2. 渲染结果四行 → 两行
const renderOld = [
  "        `[${name}] encoder=${stats.encoder} hw=${stats.hardware} ${stats.frames}帧 ${stats.width}x${stats.height}\\n` +",
  "        `总 ${stats.elapsedMs.toFixed(0)}ms（${perFrame} ms/帧） | ` +",
  "        `解码 ${stats.decodeMs.toFixed(0)} · 合成 ${stats.compositeMs.toFixed(0)} · 编码 ${stats.encodeMs.toFixed(0)} ms\\n` +",
  "        `输出 ${(stats.outputBytes / 1024).toFixed(0)} KB`",
].join('\n');
const renderNew = [
  "        `[${name}] ${stats.encoder} hw=${stats.hardware} ${stats.frames}帧 ${stats.width}x${stats.height} ${(stats.outputBytes / 1024).toFixed(0)}KB\\n` +",
  "        `总 ${stats.elapsedMs.toFixed(0)}ms（${perFrame} ms/帧）| 解 ${stats.decodeMs.toFixed(0)} 合 ${stats.compositeMs.toFixed(0)} 编 ${stats.encodeMs.toFixed(0)} ms`",
].join('\n');
if (s.includes(renderOld)) { s = s.replace(renderOld, renderNew); changed++; }

// 3. 解码结果两行 → 一行
const decodeOld = [
  "        `[${tagFull} ${tag}] decoder=${stats.decoder} hw=${stats.hardware}\\n` +",
  "        `${stats.frames}帧 ${stats.elapsedMs.toFixed(0)}ms（${stats.perFrameMs.toFixed(2)} ms/帧）`",
].join('\n');
const decodeNew = "        `[${tagFull} ${tag}] decoder=${stats.decoder} hw=${stats.hardware} ${stats.frames}帧 ${stats.elapsedMs.toFixed(0)}ms（${stats.perFrameMs.toFixed(2)} ms/帧）`";
if (s.includes(decodeOld)) { s = s.replace(decodeOld, decodeNew); changed++; }

fs.writeFileSync(p, s);
console.log('patches applied:', changed);
