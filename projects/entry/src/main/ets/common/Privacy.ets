// 上架合规：隐私政策同意状态的读写。
// 用 preferences 而不是 PersistentStorage：后者把字符串写成带引号的 JSON，
// 重启后读回来的值带引号，布尔/字符串判断都会失真（2026-12-10 真机复现）。
// AGPL-3.0-or-later。

import { preferences } from '@kit.ArkData'
import { common } from '@kit.AbilityKit'

const STORE = 'perlumecut'
const KEY = 'privacyAccepted'

/// 是否已同意隐私政策；读失败按未同意处理。
export function readPrivacyAccepted(context: common.Context): boolean {
  try {
    const store = preferences.getPreferencesSync(context, { name: STORE })
    return String(store.getSync(KEY, 'false')) === 'true'
  } catch (err) {
    return false
  }
}

/// 记下同意。flush 异步落盘；调用方不必等，下一次启动前足够写完。
export function writePrivacyAccepted(context: common.Context): void {
  try {
    const store = preferences.getPreferencesSync(context, { name: STORE })
    store.putSync(KEY, 'true')
    store.flush()
  } catch (err) {
    // 落盘失败不阻断本次使用；下次启动会再问一次。
  }
}
