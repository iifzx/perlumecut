// 最近工程卡片（r149，docs/50 §九 #12）：桌面上的一张 2*4 服务卡片，
// 列出工程库的前三条；点一条直接拉起 EntryAbility 并带上工程路径，
// 点标题/页脚只把应用叫到前台。卡片进程与主进程同沙箱，数据直接读
// files/app.concat.editor/recents.json，不经过网络也不复制工程。

import { Configuration, Want } from '@kit.AbilityKit'
import { formBindingData, FormExtensionAbility, formInfo } from '@kit.FormKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { buildRecentProjectsFormData, forgetRecentForm, refreshRecentProjectForms, rememberRecentForm } from '../common/RecentProjects'

const TAG = 'recentFormAbility'

export default class RecentProjectsFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const raw = want.parameters?.[formInfo.FormParam.IDENTITY_KEY]
    const formId = raw === undefined || raw === null ? '' : String(raw)
    hilog.info(0x0000, TAG, '%{public}s', `onAddForm ${formId}`)
    rememberRecentForm(this.context, formId)
    return buildRecentProjectsFormData(this.context, this.context.config)
  }

  // 系统定时更新（form_config 的 updateDuration）与卡片自己的 next refresh。
  onUpdateForm(formId: string): void {
    hilog.info(0x0000, TAG, '%{public}s', `onUpdateForm ${formId}`)
    refreshRecentProjectForms(this.context, this.context.config)
  }

  onFormEvent(formId: string, message: string): void {
    hilog.info(0x0000, TAG, '%{public}s', `onFormEvent ${formId} ${message}`)
    refreshRecentProjectForms(this.context, this.context.config)
  }

  onRemoveForm(formId: string): void {
    hilog.info(0x0000, TAG, '%{public}s', `onRemoveForm ${formId}`)
    forgetRecentForm(this.context, formId)
  }

  // 系统深浅色/语言变化时把新配色和文案推给卡片。
  onConfigurationUpdate(newConfig: Configuration): void {
    hilog.info(0x0000, TAG, '%{public}s',
      `onConfigurationUpdate dark=${newConfig.colorMode} lang=${newConfig.language}`)
    refreshRecentProjectForms(this.context, newConfig)
  }
}
