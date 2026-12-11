# 翻译 PerlumeCut

界面上的每一句话都按 key 查表。一个语言就是一个 JSON 文件，放在
`port/engine/crates/concat/locales/`，文件名就是语言代码：`de.json`、`pt-BR.json`、
`zh-Hans.json`。

语言包来自上游 [Concat](https://github.com/jub0t/Concat)，两个项目共用同一套 key。
如果一处修正对桌面版同样成立，欢迎也提给上游，避免下次同步时冲突。

## 一个语言文件长什么样

```json
{
  "_": { "name": "Deutsch" },
  "common.settings": "Einstellungen",
  "mediaBin.importedFiles": "{0} Dateien importiert",
  "tray.splitAtPlayhead": "Am Abspielkopf teilen ({0})"
}
```

- `_` 里的 `name` 是这门语言自己的写法。语言列表显示的就是它，所以一个看不懂当前
  界面的人也能找到自己的语言。
- 其余每个 key 都必须能在 [`en.json`](port/engine/crates/concat/locales/en.json) 里找到。
  `en.json` 是完整清单，也是所有语言的英文回落。
- key 是点分 lowerCamelCase：前面是界面区域（`common` 表示多处共用），后面是这条文案的名字。
- `{0}`、`{1}` 是运行时填进去的计数、文件名、快捷键等。保留占位符，位置可以按语言习惯调整。
- 某个 key 没翻译，界面读英文，不会露出 key，也不会崩。
- 只翻译应用自己的界面。特效、滤镜、转场、文字预设的名字与参数是数据，始终按 manifest
  里的英文显示，不进入语言包。

## 改现有语言

直接改对应的 JSON，值改成你的语言，key 不要动。改完跑：

```sh
python scripts/check_locales.py
```

脚本会检查 JSON 是否合法、key 是否重复、占位符是否与英文一致、有没有空值；缺 key 只告警，
因为缺失会回落英文。

## 新增一门语言

1. 复制 `en.json` 为 `<code>.json`，例如 `sv.json`。
2. 把 `_` 的 `name` 改成这门语言自己的写法，再逐条替换值；先不翻的可以保留英文。
3. 在 [`i18n.rs`](port/engine/crates/concat/src/i18n.rs) 的 `BUILT_IN` 表里加一行：
   `("sv", include_str!("../locales/sv.json")),`，并把表长度从 `26` 改成 `27`。
4. 再跑一次 `python scripts/check_locales.py`，确认没有多余 key、占位符或空值。
5. 开 PR。新语言不需要额外的 README；如果你愿意加，也可以只改本文件的语言列表。

语言代码按系统 locale 匹配：`zh-Hans` / `zh-TW` 按脚本和地区判断，`pt` 统一落到
`pt-BR`，其余按基础语言匹配，匹配不到就用英文。

## 不构建也能试

应用支持用户语言包：把 `<code>.json` 放进应用配置目录的 `locales/` 下，重启后在
设置 → 语言里就会出现。和已内置语言同代码的文件会覆盖内置的同名 key，所以只写改动的行
也可以。平板上应用沙箱的配置目录需要调试权限才能写入；更简单的办法是改仓库里的文件后
重新构建。

## 给开发者

新增界面文案时，在 `.slint` 里用 `I18n.t("area.name")`，在 Rust 里用
`i18n::t("area.name")` 或 `i18n::tf(...)`。key 按所在界面命名，英文写进 `en.json`，
源码里只留 key。不要给特效、滤镜、转场、预设加 key。

CI 会跑 `scripts/check_locales.py`：重复 key、`en.json` 里不存在的 key、占位符不一致、
空值都会失败；缺翻译只告警。
