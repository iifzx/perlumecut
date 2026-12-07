// 最近工程卡片（r149，docs/50 §九 #12）：桌面服务卡片读取应用的工程库，
// 点一条直接打开那个工程。卡片进程与主进程同一个应用沙箱，recents.json 就在
// files/app.concat.editor/ 下；这里把它的前三条整理成卡片绑定数据，并记住
// 桌面上的卡片 id，主进程改完工程库后可以主动刷新卡片。

import { fileIo as fs } from '@kit.CoreFileKit'
import { formBindingData, formProvider } from '@kit.FormKit'
import { common, Configuration, ConfigurationConstant } from '@kit.AbilityKit'
import { hilog } from '@kit.PerformanceAnalysisKit'

const TAG = 'recentForms'
// Rust 侧 AppDirs：XDG_CONFIG_HOME 指向 filesDir，配置目录是 filesDir/app.concat.editor。
const CONFIG_DIR = 'app.concat.editor'
const RECENTS_FILE = 'recents.json'
const FORM_IDS_FILE = 'recent-form-ids.json'
// 卡片一行一条；2*4 卡片只有两行的高度，再多的工程留给应用里的欢迎页。
const MAX_ROWS = 2

// recents.json 的一行（官方 ProjectInfo，camelCase）。
export interface RecentProject {
  path: string
  name: string
  width: number
  height: number
  rateNum: number
  rateDen: number
  openedAt: number
}

// 卡片的绑定数据：字段名与 RecentProjectsCard.ets 的 @LocalStorageProp 一一对应。
interface RecentProjectsFormValues {
  bg: string
  fg: string
  muted: string
  accent: string
  divider: string
  heading: string
  subheading: string
  empty: string
  emptyHint: string
  footer: string
  count: number
  name1: string
  meta1: string
  path1: string
  name2: string
  meta2: string
  path2: string
}

function configDir(context: common.Context): string {
  return `${context.filesDir}/${CONFIG_DIR}`
}

function joinPath(dir: string, name: string): string {
  return dir.endsWith('/') ? `${dir}${name}` : `${dir}/${name}`
}

/// 工程库的前几条，只留文件夹还在的；读不到就是空表（还没打开过工程）。
export function readRecentProjects(context: common.Context): RecentProject[] {
  let parsed: RecentProject[] = []
  try {
    const text = fs.readTextSync(joinPath(configDir(context), RECENTS_FILE))
    const value = JSON.parse(text) as RecentProject[]
    if (Array.isArray(value)) {
      parsed = value
    }
  } catch (err) {
    return []
  }
  const present: RecentProject[] = []
  for (const entry of parsed) {
    if (entry === null || entry === undefined || typeof entry.path !== 'string' || entry.path.length === 0) {
      continue
    }
    try {
      fs.accessSync(entry.path)
    } catch (err) {
      // 盘拔了/文件夹删了：欢迎页会标成 missing，卡片不占一行。
      continue
    }
    present.push(entry)
    if (present.length >= MAX_ROWS) {
      break
    }
  }
  return present
}

function rateLabel(project: RecentProject): string {
  const denominator = project.rateDen > 0 ? project.rateDen : 1
  const value = Math.round((project.rateNum / denominator) * 100) / 100
  return `${value} fps`
}

function metaLabel(project: RecentProject): string {
  return `${project.width}×${project.height} · ${rateLabel(project)}`
}

function folderName(path: string): string {
  const parts = path.split('/')
  return parts.length > 0 ? parts[parts.length - 1] : path
}

/// 卡片的样子：跟随系统深浅色，文案按系统语言（中文/其余英文）。
export function buildRecentProjectsFormData(context: common.Context,
  config: Configuration): formBindingData.FormBindingData {
  const dark = config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK
  const language = String(config.language ?? '').toLowerCase()
  const chinese = language.startsWith('zh')
  const projects = readRecentProjects(context)

  const values: RecentProjectsFormValues = {
    bg: dark ? '#212123' : '#FFFFFF',
    fg: dark ? '#F2F2F2' : '#1A1A1C',
    muted: dark ? '#9A9A9E' : '#6B6B70',
    accent: dark ? '#CBF53F' : '#3D5A00',
    divider: dark ? '#33FFFFFF' : '#1F000000',
    heading: 'ConcutHarmony',
    subheading: chinese ? '最近工程' : 'Recent projects',
    empty: chinese ? '还没有工程' : 'No projects yet',
    emptyHint: chinese ? '打开应用新建一个' : 'Open the app to start one',
    footer: chinese ? '打开编辑器' : 'Open editor',
    count: projects.length,
    name1: '', meta1: '', path1: '',
    name2: '', meta2: '', path2: ''
  }
  if (projects.length > 0) {
    const first = projects[0]
    values.name1 = first.name.length > 0 ? first.name : folderName(first.path)
    values.meta1 = metaLabel(first)
    values.path1 = first.path
  }
  if (projects.length > 1) {
    const second = projects[1]
    values.name2 = second.name.length > 0 ? second.name : folderName(second.path)
    values.meta2 = metaLabel(second)
    values.path2 = second.path
  }
  return formBindingData.createFormBindingData(values)
}

/// 桌面上的卡片 id（onAddForm 记下、onRemoveForm 删掉）。
export function recentFormIds(context: common.Context): string[] {
  try {
    const text = fs.readTextSync(joinPath(configDir(context), FORM_IDS_FILE))
    const value = JSON.parse(text) as string[]
    return Array.isArray(value) ? value : []
  } catch (err) {
    return []
  }
}

function writeFormIds(context: common.Context, ids: string[]): void {
  try {
    const dir = configDir(context)
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true)
    }
    const file = fs.openSync(joinPath(dir, FORM_IDS_FILE),
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC)
    try {
      fs.writeSync(file.fd, JSON.stringify(ids))
    } finally {
      fs.closeSync(file)
    }
  } catch (err) {
    hilog.warn(0x0000, TAG, '%{public}s', `form ids write failed: ${String(err)}`)
  }
}

export function rememberRecentForm(context: common.Context, formId: string): void {
  if (formId.length === 0) {
    return
  }
  const ids = recentFormIds(context)
  if (ids.indexOf(formId) < 0) {
    ids.push(formId)
    writeFormIds(context, ids)
    hilog.info(0x0000, TAG, '%{public}s', `card added ${formId} (${ids.length} on the desktop)`)
  }
}

export function forgetRecentForm(context: common.Context, formId: string): void {
  const ids = recentFormIds(context)
  const kept = ids.filter((id: string): boolean => id !== formId)
  if (kept.length !== ids.length) {
    writeFormIds(context, kept)
    hilog.info(0x0000, TAG, '%{public}s', `card removed ${formId} (${kept.length} left)`)
  }
}

/// 把最新工程库推给桌面上的每一张卡片；应用内打开/新建工程后由 UiProbe 调用。
export function refreshRecentProjectForms(context: common.Context, config: Configuration): void {
  const ids = recentFormIds(context)
  if (ids.length === 0) {
    return
  }
  const data = buildRecentProjectsFormData(context, config)
  for (const id of ids) {
    formProvider.updateForm(id, data).then(() => {
      hilog.info(0x0000, TAG, '%{public}s', `card refreshed ${id}`)
    }).catch((err: Error) => {
      hilog.warn(0x0000, TAG, '%{public}s', `card refresh failed ${id}: ${err.message}`)
    })
  }
}
