// 拷贝与进度的小工具：@Concurrent 函数只允许使用 import 进来的变量或局部变量，
// 所以把分块读写的公共部分放在这里，由 CopyTask 的并发任务 import 使用。
// AGPL-3.0-or-later。

import { fileIo as fs } from '@kit.CoreFileKit'
import { taskpool } from '@kit.ArkTS'

export interface CopyJob {
  base: string
  dest: string
  assets: string[]
}

export interface PickedFilesJob {
  sources: string[]
  dest: string
  names: string[]
}

export interface CopyProgress {
  done: number
  total: number
  bytes: number
  copied: number
  failed: number
  fraction: number
}

export interface CopyResult {
  copied: number
  bytes: number
  failed: string[]
  dest: string
  ms: number
}

const CHUNK = 8 * 1024 * 1024

export function sendProgress(
  fraction: number,
  done: number,
  total: number,
  bytes: number,
  copied: number,
  failed: number,
): void {
  try {
    const progress: CopyProgress = {
      done: done,
      total: total,
      bytes: bytes,
      copied: copied,
      failed: failed,
      fraction: fraction,
    }
    taskpool.Task.sendData(progress)
  } catch (err) {
    // 主线程没注册 onReceiveData 时 sendData 会抛；进度丢了不影响拷贝。
  }
}

/// 拷一个文件，返回字节数；失败返回 -1。每 8 MB 报一次整体进度。
export function copyFileWithProgress(
  src: string,
  dst: string,
  index: number,
  total: number,
  bytesBefore: number,
  copied: number,
  failed: number,
): number {
  let size = 0
  try {
    const cut = dst.lastIndexOf('/')
    const parent = dst.substring(0, cut)
    if (!fs.accessSync(parent)) {
      fs.mkdirSync(parent, true)
    }
    const from = fs.openSync(src, fs.OpenMode.READ_ONLY)
    try {
      size = fs.statSync(from.fd).size
      const to = fs.openSync(dst, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
      try {
        let offset = 0
        while (offset < size) {
          const length = Math.min(CHUNK, size - offset)
          const buffer = new ArrayBuffer(length)
          fs.readSync(from.fd, buffer, { offset: offset, length: length })
          fs.writeSync(to.fd, buffer, { offset: offset, length: length })
          offset += length
          const fraction = total > 0 ? (index + offset / Math.max(1, size)) / total : 1
          sendProgress(fraction, index + 1, total, bytesBefore + offset, copied, failed)
        }
      } finally {
        fs.closeSync(to)
      }
    } finally {
      fs.closeSync(from)
    }
    return size
  } catch (err) {
    sendProgress((index + 1) / Math.max(1, total), index + 1, total, bytesBefore, copied, failed + 1)
    return -1
  }
}
