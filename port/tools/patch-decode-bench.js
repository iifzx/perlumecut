// 一次性补丁：解码基准在 1080p 文件缺失时回落 360p 源（跑完即删）。
const fs = require('fs');
const p = 'D:/MyData/Mywork_Files/concutharmony/projects/entry/src/main/ets/pages/Index.ets';
let s = fs.readFileSync(p, 'utf8');
const marker = "const input = `${context.filesDir}/bench-1080p-h264.mp4`";
if (!s.includes(marker)) {
  console.log('marker not found');
  process.exit(1);
}
const replacement = [
  "const full = `${context.filesDir}/bench-1080p-h264.mp4`",
  "      let input = full",
  "      let tagFull = '1080p'",
  "      try {",
  "        fs.accessSync(full)",
  "      } catch {",
  "        input = `${context.filesDir}/bbb.mp4`",
  "        tagFull = '360p'",
  "      }",
  "      const stats: DecodeStats = await concatNative.decodeBench(input, 300, hardware)",
].join('\n      ');
s = s.replace(marker, replacement);
s = s.replace('[1080p ${tag}] decoder=', '[${tagFull} ${tag}] decoder=');
fs.writeFileSync(p, s);
console.log('patched');
