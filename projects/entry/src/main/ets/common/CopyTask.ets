// 工程导入 / 媒体导入的素材拷贝：taskpool 并发任务。
// AGPL-3.0-or-later。
//
// picker 的授权是进程级的，file://docs 前缀在任务线程里同样能 open；
// 大文件不能一次 copyFileSync（几 GB 会把 worker 占满且没有进度），
// 所以逐块 read/write（见 CopyIo.copyFileWithProgress），每块用
// taskpool.Task.sendData 把整体 fraction 送回主线程。

import { copyFileWithProgress, CopyJob, CopyResult, PickedFilesJob } from './CopyIo'

@Concurrent
export function copyProjectAssets(jobJson: string): string {
  const job = JSON.parse(jobJson) as CopyJob
  const started = Date.now()
  const total = job.assets.length
  let copied = 0
  let bytes = 0
  const failed: string[] = []
  for (let index = 0; index < total; index++) {
    const rel = job.assets[index]
    const size = copyFileWithProgress(`${job.base}/${rel}`, `${job.dest}/${rel}`, index, total, bytes, copied, failed.length)
    if (size >= 0) {
      copied++
      bytes += size
    } else {
      failed.push(rel)
    }
  }
  const result: CopyResult = {
    copied: copied,
    bytes: bytes,
    failed: failed,
    dest: job.dest,
    ms: Date.now() - started,
  }
  return JSON.stringify(result)
}

@Concurrent
export function copyPickedFiles(jobJson: string): string {
  const job = JSON.parse(jobJson) as PickedFilesJob
  const started = Date.now()
  const total = job.sources.length
  let copied = 0
  let bytes = 0
  const failed: string[] = []
  for (let index = 0; index < total; index++) {
    const name = job.names[index]
    const size = copyFileWithProgress(job.sources[index], `${job.dest}/${name}`, index, total, bytes, copied, failed.length)
    if (size >= 0) {
      copied++
      bytes += size
    } else {
      failed.push(name)
    }
  }
  const result: CopyResult = {
    copied: copied,
    bytes: bytes,
    failed: failed,
    dest: job.dest,
    ms: Date.now() - started,
  }
  return JSON.stringify(result)
}
