// 界面材质（r166）：设置 → 外观里由用户选，AppStorage 键 `shellMaterial`，
// 由 EntryAbility 用 PersistentStorage 持久化。原生外壳的每一块面板都从这里取
// 同一档模糊，避免各处各写一个 BlurStyle 而对不上。
// AGPL-3.0-or-later。

export const MATERIAL_NONE: number = 0
export const MATERIAL_THIN: number = 1
export const MATERIAL_REGULAR: number = 2
export const MATERIAL_THICK: number = 3

/// 材质档位的文案（设置页分段控件；语言键在 common.* 里找不到就直接用中文）。
export function materialLabels(): string[] {
  return ['无', '薄', '常规', '厚']
}

export function materialIndex(value: number): number {
  return value >= MATERIAL_NONE && value <= MATERIAL_THICK ? value : MATERIAL_REGULAR
}

/// 面板背后的模糊档位。
export function blurOf(material: number): BlurStyle {
  const index = materialIndex(material)
  if (index === MATERIAL_NONE) {
    return BlurStyle.NONE
  }
  if (index === MATERIAL_THIN) {
    return BlurStyle.Thin
  }
  if (index === MATERIAL_THICK) {
    return BlurStyle.Thick
  }
  return BlurStyle.Regular
}

/// 材质越厚，面板底色越透（让背后的画面透上来）。进来的是 `#AARRGGBB`
/// 或 `#RRGGBB`，只换 alpha，不碰色相。
export function veil(material: number, colour: string): string {
  const index = materialIndex(material)
  const alpha = index === MATERIAL_NONE ? 'FF' : (index === MATERIAL_THIN ? 'E6' : (index === MATERIAL_REGULAR ? 'C9' : 'AD'))
  if (colour.length === 9 && colour.startsWith('#')) {
    return '#' + alpha + colour.substring(3)
  }
  if (colour.length === 7 && colour.startsWith('#')) {
    return '#' + alpha + colour.substring(1)
  }
  return colour
}

/// 系统材质（BlurStyle.Thin/Regular/Thick）自带一层**跟随系统深浅**的底色。
/// 应用自己的主题和系统不一致时（系统浅色、应用选了深色），那层底会把深色
/// 面板刷成浅灰（r166 真机踩到）。把 colorMode 钉到应用自己的明暗即可。
export function blurMode(dark: boolean): BackgroundBlurStyleOptions {
  const options: BackgroundBlurStyleOptions = {
    colorMode: dark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT,
    adaptiveColor: AdaptiveColor.DEFAULT,
    scale: 1
  }
  return options
}

/// 玻璃面板顶边的一道高光：沉浸光效靠这条 1px 亮边立起来，不然只是一块半透明色。
export function rimLight(material: number, dark: boolean): string {
  if (materialIndex(material) === MATERIAL_NONE) {
    return '#00000000'
  }
  return dark ? '#1FFFFFFF' : '#14FFFFFF'
}

/// 按钮/胶囊用的底：比面板更透一档，让背后的画面和柔光透上来（r167）。
/// 面板是「厚玻璃」，按钮是「薄玻璃」，这样一排按钮压在面板上仍有层次。
export function glassFill(material: number, colour: string): string {
  const index = materialIndex(material)
  const alpha = index === MATERIAL_NONE ? 'FF'
    : (index === MATERIAL_THIN ? 'D9' : (index === MATERIAL_REGULAR ? 'B3' : '99'))
  if (colour.length === 9 && colour.startsWith('#')) {
    return '#' + alpha + colour.substring(3)
  }
  if (colour.length === 7 && colour.startsWith('#')) {
    return '#' + alpha + colour.substring(1)
  }
  return colour
}

/// 浮在最上面那一层玻璃（r170）：设置 / 文档 / 报告浮层，以及首页顶栏上的圆钮。
/// 比面板（veil）再透一档——浮层后面是压暗的首页，透得不够就只是一块浅灰饼，
/// 模糊和透光都看不见；这一档能让背后的画面隔着磨砂透上来。
export function glassSheet(material: number, colour: string): string {
  const index = materialIndex(material)
  const alpha = index === MATERIAL_NONE ? 'FF'
    : (index === MATERIAL_THIN ? 'D9' : (index === MATERIAL_REGULAR ? 'B3' : '8C'))
  if (colour.length === 9 && colour.startsWith('#')) {
    return '#' + alpha + colour.substring(3)
  }
  if (colour.length === 7 && colour.startsWith('#')) {
    return '#' + alpha + colour.substring(1)
  }
  return colour
}

/// 无材质时的实底（r171）：`backgroundEffect` 在 radius 为 0 时**整层不画**
/// （不是画一层不透明的 color），真机上设置浮层、卡片、首页齿轮钮全部变成
/// 透明，首页从浮层里透上来看不清字。所以「无」这一档必须用 backgroundColor
/// 另补一块实色；材质开着时这块底保持全透明，底色仍由 effect 的 color 给。
export function glassBase(material: number, colour: string): string {
  return materialIndex(material) === MATERIAL_NONE ? veil(material, colour) : '#00000000'
}

/// 染色滑块上的字（r171）：材质开着时滑块是半透染色，字用普通前景色即可；
/// 关材质时滑块退成**实色**强调色，字必须换成 onAccent，否则深色字压在
/// 深蓝（浅色主题的强调色）上几乎读不出来。
export function tintInk(material: number, fg: string, onAccent: string): string {
  return materialIndex(material) === MATERIAL_NONE ? onAccent : fg
}

/// 浮层里的卡片（r170）：比浮层本身实一档、比自己身上的按钮透一档，
/// 三层叠起来才有「玻璃摞玻璃」的层次。
export function glassCardFill(material: number, colour: string): string {
  const index = materialIndex(material)
  const alpha = index === MATERIAL_NONE ? 'FF'
    : (index === MATERIAL_THIN ? 'E6' : (index === MATERIAL_REGULAR ? 'CC' : 'B3'))
  if (colour.length === 9 && colour.startsWith('#')) {
    return '#' + alpha + colour.substring(3)
  }
  if (colour.length === 7 && colour.startsWith('#')) {
    return '#' + alpha + colour.substring(1)
  }
  return colour
}

/// 原生背景效果（r170）：比 BlurStyle 多两样东西——饱和度和自己的底色。
/// BlurStyle（Thin/Regular/Thick）自带一层几乎不透明的材质底，alpha 调得再低，
/// 背后也透不出什么；backgroundEffect 用自己的半透明色当底，模糊半径、饱和度、
/// 亮度都能给，背后的画面才真的隔着一层磨砂透上来。
export function glassEffect(material: number, dark: boolean, colour: string): BackgroundEffectOptions {
  const index = materialIndex(material)
  if (index === MATERIAL_NONE) {
    return { radius: 0, saturation: 1, brightness: 1, color: colour }
  }
  const radius = index === MATERIAL_THIN ? 20 : (index === MATERIAL_REGULAR ? 30 : 44)
  return {
    radius: radius,
    saturation: index === MATERIAL_THIN ? 1.25 : 1.5,
    brightness: dark ? 0.92 : 1.04,
    color: glassSheet(material, colour)
  }
}

/// 浮层里卡片的背景效果：同 glassEffect，只把底色换成卡片那一档。
export function glassCardEffect(material: number, dark: boolean, colour: string): BackgroundEffectOptions {
  const effect = glassEffect(material, dark, colour)
  if (materialIndex(material) !== MATERIAL_NONE) {
    effect.color = glassCardFill(material, colour)
  }
  return effect
}

/// 选中态的染色玻璃（r170）：分段控件的滑块、页签的选中条用这一档。
/// 比 glassFill 再透一档——强调色只当一层染色，背后的画面照样透上来，
/// 所以上面的字仍用 fg，不必换成 onAccent。
export function glassTint(material: number, colour: string): string {
  const index = materialIndex(material)
  const alpha = index === MATERIAL_NONE ? 'FF'
    : (index === MATERIAL_THIN ? '8C' : (index === MATERIAL_REGULAR ? '66' : '4D'))
  if (colour.length === 9 && colour.startsWith('#')) {
    return '#' + alpha + colour.substring(3)
  }
  if (colour.length === 7 && colour.startsWith('#')) {
    return '#' + alpha + colour.substring(1)
  }
  return colour
}

/// 玻璃顶面的一层反光（r170）：从上往下淡出的一道白，玻璃才不像一块半透明色。
/// 浅色主题下要更重一点，白玻璃在白底上全靠这道反光立住轮廓。
export function glassSheen(material: number, dark: boolean): string {
  if (materialIndex(material) === MATERIAL_NONE) {
    return '#00000000'
  }
  return dark ? '#26FFFFFF' : '#59FFFFFF'
}

/// 小控件的模糊：比面板收一档，44vp 的圆钮背后不需要厚磨砂，
/// 也避免一排按钮各自开一层重模糊把 GPU 拖住。
export function buttonBlur(material: number): BlurStyle {
  const index = materialIndex(material)
  if (index === MATERIAL_NONE) {
    return BlurStyle.NONE
  }
  if (index === MATERIAL_THICK) {
    return BlurStyle.Regular
  }
  return BlurStyle.Thin
}

/// 小控件的高光边：深色下亮一点（3D 玻璃的顶棱），浅色下压成一道
/// 极淡的冷灰线，不然白玻璃在白底上没有轮廓。
export function glassEdge(material: number, dark: boolean): string {
  if (materialIndex(material) === MATERIAL_NONE) {
    return '#00000000'
  }
  return dark ? '#33FFFFFF' : '#1FFFFFFF'
}

/// 玻璃控件的落影：浅色下轻、深色下重，给「浮在内容上」一点重量。
export function glassShadow(dark: boolean): ShadowOptions {
  return {
    radius: 12,
    color: dark ? '#40000000' : '#14000000',
    offsetX: 0,
    offsetY: 4
  }
}

/// 主按钮（强调色胶囊）的辉光：让强调色像一块发光的玻璃，而不是一张色卡。
export function accentGlow(accent: string): ShadowOptions {
  const glow = accent.length === 7 ? '#33' + accent.substring(1) : accent
  return { radius: 16, color: glow, offsetX: 0, offsetY: 6 }
}


// ── 空态播放三角（r173）─────────────────────────────────────────────
// 原来是 `launchWell` 实色圆 + `Text('▶')`；那个字符在鸿蒙上会被当 emoji 渲染成
// 「蓝底圆角方块 + 白三角」，就是空态里最扎眼的那块方砖。
// 现在外面什么都不包，只留一枚三角形，三角本身做成玻璃：半透渐变（白顶 + 冷蓝底）
// + 顶面反光 + 一道斜向高光带 + 内棱 + 外圈高光边。平色面板上没有东西可折射，
// 玻璃感只能靠这四样撑起来，尺寸不够大就会糊成一团白。

/// 玻璃体上缘：受光面，最亮的一层。
export function playGlassTop(dark: boolean): string {
  return dark ? '#4DFFFFFF' : '#B8F7FAFF'
}

/// 玻璃体中段：让上下两道渐变之间有过渡，不然中间会断成两块。
export function playGlassMid(dark: boolean): string {
  return dark ? '#38FFFFFF' : '#A6ECF1FA'
}

/// 玻璃体下缘：压一点冷蓝，玻璃才有厚度、才不像一块白色贴纸。
export function playGlassBottom(dark: boolean): string {
  return dark ? '#33708096' : '#80D9E2F0'
}

/// 顶面反光：从顶边往下 46% 淡出。
export function playSheen(dark: boolean): string {
  return dark ? '#59FFFFFF' : '#99FFFFFF'
}

/// 斜向高光带：玻璃最典型的那道 specular，缺了它就只是一块磨砂塑料。
export function playStreak(dark: boolean): string {
  return dark ? '#4DFFFFFF' : '#99FFFFFF'
}

/// 三角外圈的高光边。
export function playRim(dark: boolean): string {
  return dark ? '#80FFFFFF' : '#E6FFFFFF'
}

/// 三角内侧的受光棱（左上那条亮边）。
export function playInnerLight(dark: boolean): string {
  return dark ? '#4DFFFFFF' : '#B3FFFFFF'
}

/// 三角内侧背光的暗棱（右下那条）：很淡，只负责把厚度压出来。
export function playInnerShade(dark: boolean): string {
  return dark ? '#2E000000' : '#170B1220'
}

/// 贴边的暗晕。不用 `.shadow()`（按方框投，会露方块），也不用同形状大偏移的
/// 假影子（小尺寸下会糊成「第二个三角」），只在轮廓上压一圈极淡的边。
export function playContact(dark: boolean): string {
  return dark ? '#40000000' : '#140B1220'
}
