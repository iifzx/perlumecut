// Copyright 2024 the Parley Authors
// SPDX-License-Identifier: Apache-2.0 OR MIT
//
// ohos 移植：鸿蒙没有 fontconfig，系统字体以文件形式放在 /system/fonts。
// 本后端与 fontique 的 android 后端同形：扫目录、建家族表、给通用家族与文字系统
// 选回退家族；不读 XML（鸿蒙没有 fonts.xml，字体家族名就在 TTF 的 name 表里）。

use alloc::{
    boxed::Box,
    string::{String, ToString},
    sync::Arc,
    vec,
    vec::Vec,
};
use std::path::Path;

use hashbrown::HashMap;

use super::{
    FallbackKey, FamilyId, FamilyInfo, FamilyNameMap, GenericFamily, GenericFamilyMap, Language,
    Script, scan,
};

/// 鸿蒙自带字体（HarmonyOS Sans 家族）覆盖拉丁、简体、繁体、阿拉伯、数字；
/// 通用家族先取这些，取不到再退到扫描到的第一个无衬线家族。
const DEFAULT_GENERIC_FAMILIES: &[(GenericFamily, &[&str])] = &[
    (
        GenericFamily::SansSerif,
        &["HarmonyOS Sans", "HarmonyOS Sans SC", "HarmonyOS Sans TC"],
    ),
    (GenericFamily::Serif, &["HarmonyOS Sans SC", "HarmonyOS Sans"]),
    (
        GenericFamily::Monospace,
        &["HarmonyOS Sans Digit", "HarmonyOS Sans"],
    ),
    (GenericFamily::Cursive, &["HarmonyOS Sans"]),
    (GenericFamily::Fantasy, &["HarmonyOS Sans"]),
    (
        GenericFamily::SystemUi,
        &["HarmonyOS Sans", "HarmonyOS Sans SC", "HarmonyOS Sans TC"],
    ),
    (
        GenericFamily::Emoji,
        &["HMOSColorEmojiCompat", "HMOSColorEmojiFlags"],
    ),
    (
        GenericFamily::Math,
        &["DejaVuMathTeXGyre", "HarmonyOS Sans"],
    ),
];

/// 每个文字系统的回退家族。CJK 分简繁两档；其余按设备上真实存在的字体名。
const SCRIPT_FALLBACKS: &[(&str, &[&str])] = &[
    ("Hani", &["HarmonyOS Sans SC", "HarmonyOS Sans TC", "HYQiHeiL3"]),
    ("Hans", &["HarmonyOS Sans SC", "HarmonyOS Sans"]),
    ("Hant", &["HarmonyOS Sans TC", "HarmonyOS Sans"]),
    ("Jpan", &["HarmonyOS Sans", "HarmonyOS Sans SC"]),
    ("Kore", &["HarmonyOS Sans", "HarmonyOS Sans SC"]),
    ("Arab", &["HarmonyOS Sans Naskh Arabic", "NotoNaskhArabicUI"]),
    ("Zsye", &["HMOSColorEmojiCompat", "HMOSColorEmojiFlags"]),
];

/// 语言到家族的显式回退（中文简繁与阿拉伯语最常用）。
const LOCALE_FALLBACKS: &[(&str, &str)] = &[
    ("zh-Hans", "HarmonyOS Sans SC"),
    ("zh-Hant", "HarmonyOS Sans TC"),
    ("zh", "HarmonyOS Sans SC"),
    ("ar", "HarmonyOS Sans Naskh Arabic"),
];

pub(crate) struct SystemFonts {
    pub(crate) name_map: Arc<FamilyNameMap>,
    pub(crate) generic_families: Arc<GenericFamilyMap>,
    family_map: HashMap<FamilyId, FamilyInfo>,
    locale_fallback: Box<[(Language, FamilyId)]>,
    script_fallback: Box<[(Script, FamilyId)]>,
}

impl SystemFonts {
    pub(crate) fn new() -> Self {
        let root: String = std::env::var("OHOS_ROOT").unwrap_or_else(|_| "/system".to_string());

        let scan::ScannedCollection {
            family_names: mut name_map,
            families: family_map,
            ..
        } = scan::ScannedCollection::from_paths(
            Some(Path::new(&root).join("fonts")),
            2,
        );

        let mut generic_families = GenericFamilyMap::default();
        for (family, names) in DEFAULT_GENERIC_FAMILIES {
            generic_families.set(
                *family,
                names
                    .iter()
                    .filter_map(|name| name_map.get(name))
                    .map(|name| name.id()),
            );
        }
        // 扫描结果里没有通用家族名时，至少给无衬线一个落点，避免全空。
        if generic_families
            .get(GenericFamily::SansSerif)
            .first()
            .is_none()
        {
            if let Some(first) = family_map.keys().next().copied() {
                generic_families.set(GenericFamily::SansSerif, [first].into_iter());
            }
        }

        let mut locale_fallback = vec![];
        for (tag, family) in LOCALE_FALLBACKS {
            let (Ok(locale), Some(family)) = (tag.parse::<Language>(), name_map.get(family))
            else {
                continue;
            };
            locale_fallback.push((locale, family.id()));
        }

        let mut script_fallback = vec![];
        for (tag, families) in SCRIPT_FALLBACKS {
            let Ok(script) = tag.parse::<Script>() else {
                continue;
            };
            for family in *families {
                if let Some(family) = name_map.get(family) {
                    script_fallback.push((script, family.id()));
                    break;
                }
            }
        }

        Self {
            name_map: Arc::new(name_map),
            generic_families: Arc::new(generic_families),
            family_map,
            locale_fallback: locale_fallback.into(),
            script_fallback: script_fallback.into(),
        }
    }

    pub(crate) fn family(&self, id: FamilyId) -> Option<FamilyInfo> {
        self.family_map.get(&id).cloned()
    }

    pub(crate) fn fallback(&self, key: impl Into<FallbackKey>) -> Option<FamilyId> {
        let key: FallbackKey = key.into();
        let script = key.script();

        key.locale()
            .and_then(|locale| {
                self.locale_fallback
                    .iter()
                    .find(|(other, _)| locale == *other)
                    .map(|(_, fid)| *fid)
            })
            .or_else(|| {
                self.script_fallback
                    .iter()
                    .find(|(s, _)| script == *s)
                    .map(|(_, fid)| *fid)
            })
            .or_else(|| {
                self.generic_families
                    .get(GenericFamily::SansSerif)
                    .first()
                    .copied()
            })
    }
}
