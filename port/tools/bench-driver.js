#!/usr/bin/env node
// 真机基准驱动：按按钮文本定位（结果文本会改变布局，坐标定位会漂移）。
// 用法：node bench-driver.js click "按钮文本前缀" [超时秒]
//       node bench-driver.js read "文本前缀"
// 依赖：hdc 在 PATH 或默认路径；设备已装 com.concutharmony.editor。
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const HDC = 'D:\\Program Files\\DevEco Studio\\sdk\\default\\openharmony\\toolchains\\hdc.exe';
const TMP = '/data/local/tmp/concutharmony/bench-l.json';
const LOCAL = path.join(__dirname, '..', 'testdata', 'bench-l.json');

function sh(args) {
  return execFileSync(HDC, args, { encoding: 'utf8' });
}

function dump() {
  sh(['shell', 'uitest', 'dumpLayout', '-p', TMP]);
  sh(['file', 'recv', TMP, LOCAL]);
  return JSON.parse(fs.readFileSync(LOCAL, 'utf8'));
}

function walk(node, out) {
  const t = node.attributes && node.attributes.text;
  if (typeof t === 'string') out.push({ text: t, bounds: node.attributes.bounds });
  (node.children || []).forEach((c) => walk(c, out));
}

function texts() {
  const out = [];
  walk(dump(), out);
  return out;
}

function find(prefix) {
  const hit = texts().find((x) => x.text.startsWith(prefix));
  if (!hit) throw new Error(`text not found: ${prefix}`);
  return hit;
}

function center(bounds) {
  const m = bounds.match(/\[(\d+),(\d+)\]\[(\d+),(\d+)\]/);
  return [
    Math.round((Number(m[1]) + Number(m[3])) / 2),
    Math.round((Number(m[2]) + Number(m[4])) / 2),
  ];
}

const [cmd, prefix, waitArg] = process.argv.slice(2);
if (cmd === 'click') {
  const [x, y] = center(find(prefix).bounds);
  sh(['shell', 'uitest', 'uiInput', 'click', String(x), String(y)]);
  const wait = Number(waitArg || 3);
  execFileSync('sleep', [String(wait)]);
  // 等待结束：轮询直到按钮重新可用或超时
  const deadline = Date.now() + wait * 1000 + 120000;
  for (;;) {
    const busy = texts().some((x) => x.text.endsWith('…'));
    if (!busy || Date.now() > deadline) break;
    execFileSync('sleep', ['2']);
  }
  const result = texts().filter(
    (x) => x.text.startsWith('[') && (x.text.includes('总 ') || x.text.includes('ms/帧') || x.text.includes('失败') || x.text.includes('帧(')),
  );
  console.log(result.map((x) => x.text.slice(0, 240)).join('\n') || '(no result text)');
} else if (cmd === 'read') {
  console.log(find(prefix).text.slice(0, 240));
} else {
  console.log('usage: bench-driver click|read <text-prefix> [wait]');
}
