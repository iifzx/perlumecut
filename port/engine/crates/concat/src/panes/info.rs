// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah and Concat contributors

//! The two pages that travel with the app: the guide, and where to report a
//! problem.
//!
//! The launch screen's Documentation and Report a problem cards used to
//! open the upstream website. On this build they open pages of their own,
//! compiled into the app and readable with no network - the guide is
//! rewritten for what this HarmonyOS port can do, and the report page carries
//! this project's own address, not the upstream one.
//!
//! The pages are data: a chapter list, each chapter a handful of titled
//! paragraphs. Slint draws them; nothing here reads the project.

use slint::{ModelRc, VecModel};

use crate::i18n::{self, t};
use crate::panes::start::REPOSITORY;
use crate::studio::Studio;
use crate::ui::{InfoData, InfoSection};

/// The guide's page.
pub const DOCS: i32 = 0;
/// The feedback page: this project's repository and email.
pub const FEEDBACK: i32 = 1;

/// Where a bug report or a feature request goes.
pub const EMAIL: &str = "iifzx@outlook.com";

/// Everything that can happen to the pages.
#[derive(Clone, Debug)]
pub enum InfoMsg {
    /// A card on the launch screen asked for a page; [`DOCS`] or [`FEEDBACK`].
    Open(i32),
    Close,
    /// The guide's chapter picker: an index into the chapters.
    Chapter(i32),
}

/// The pages' state: whether they are up, which page, and which chapter.
pub struct InfoPane {
    pub open: bool,
    pub page: i32,
    pub chapter: i32,
}

impl Default for InfoPane {
    fn default() -> Self {
        Self {
            open: false,
            page: DOCS,
            chapter: 0,
        }
    }
}

impl InfoPane {
    pub fn update(&mut self, msg: InfoMsg, _studio: &mut Studio) {
        match msg {
            InfoMsg::Open(page) => {
                self.page = if page == FEEDBACK { FEEDBACK } else { DOCS };
                self.chapter = 0;
                // The native shell draws the guide and the report from M1
                // on; Slint keeps them for `slint` mode.
                if !crate::shell::open_info(self.page) {
                    self.open = true;
                }
                log::info!(
                    "info: {} opened",
                    if self.page == FEEDBACK { "feedback" } else { "docs" }
                );
            }
            InfoMsg::Close => {
                log::info!("info: closed");
                crate::shell::close_info();
                self.open = false;
            }
            InfoMsg::Chapter(index) => {
                let count = chapters().len() as i32;
                if count > 0 {
                    self.chapter = index.clamp(0, count - 1);
                    crate::shell::info_chapter(self.chapter);
                }
            }
        }
    }

    /// The pages as Slint shows them.
    pub fn data(&self, _studio: &Studio) -> InfoData {
        let chapters = chapters();
        let chapter = if chapters.is_empty() {
            0
        } else {
            self.chapter.clamp(0, chapters.len() as i32 - 1) as usize
        };
        let sections: Vec<InfoSection> = if self.page == DOCS {
            chapters
                .get(chapter)
                .map(|chapter| {
                    chapter
                        .sections
                        .iter()
                        .map(|(title, body)| InfoSection {
                            title: (*title).into(),
                            body: (*body).into(),
                        })
                        .collect()
                })
                .unwrap_or_default()
        } else {
            Vec::new()
        };
        InfoData {
            open: self.open,
            page: self.page,
            title: if self.page == FEEDBACK {
                t("info.feedback")
            } else {
                t("info.docs")
            }
            .into(),
            chapters: ModelRc::from(std::rc::Rc::new(VecModel::from(
                chapters
                    .iter()
                    .map(|chapter| slint::SharedString::from(chapter.title))
                    .collect::<Vec<slint::SharedString>>(),
            ))),
            chapter: chapter as i32,
            sections: ModelRc::from(std::rc::Rc::new(VecModel::from(sections))),
            repo: REPOSITORY.into(),
            email: EMAIL.into(),
            version: env!("CARGO_PKG_VERSION").into(),
        }
    }
}

/// One chapter of the guide: its name in the picker, and its paragraphs.
struct Chapter {
    title: &'static str,
    sections: &'static [(&'static str, &'static str)],
}

/// The guide's chapters, in the interface's language. The content is written
/// for this build: what a HarmonyOS tablet can do, in the order a person
/// meets it. A Chinese interface gets the Chinese guide; every other
/// language gets the English one.
fn chapters() -> &'static [Chapter] {
    if i18n::current().starts_with("zh") {
        ZH
    } else {
        EN
    }
}

static ZH: &[Chapter] = &[
    Chapter {
        title: "开始",
        sections: &[
            (
                "新建与打开",
                "启动页上点「新建项目」，填名称、保存位置、画幅和帧率即可开始；已有工程在最近列表里点开，或点「打开项目」选工程文件夹。\n工程就存在你选的那个文件夹里，编辑时自动保存，关窗前也会保存一次。",
            ),
            (
                "素材",
                "媒体库的「导入」调起系统文件选择器，视频、音频、图片都能进来。选中的文件会拷一份进工程的素材目录，原文件随后移动或删除都不影响工程。",
            ),
            (
                "剪映草稿",
                "启动页的「导入剪映草稿」会把剪映的工程读成这里的时间线，素材一并带过来；读不懂的部分会列出来，不会假装读懂了。",
            ),
        ],
    },
    Chapter {
        title: "时间线",
        sections: &[
            (
                "摆放与修剪",
                "把素材从媒体库拖到轨道上；片段的头尾可以拖长拖短，右键或长按能分割、复制、删除。开了磁吸时间线时，片段之间不留缝，删掉一段后面的会补上来。",
            ),
            (
                "多轨与多时间线",
                "一条时间线可以有视频轨、声音轨和字幕轨，轨道能加能删，也能改高度。一个工程可以放多条时间线，适合分章节剪。",
            ),
            (
                "速度",
                "片段可以整体变速，也可以画速度曲线：在检查器的「速度」页上打点，快慢随意。变速后的声音默认跟着变调，也可以保持音高。",
            ),
            (
                "触控",
                "平板上直接用手：单指拖动片段，双指捏合缩放时间线，长按出菜单。外接键盘和鼠标时，快捷键与桌面版一致。",
            ),
        ],
    },
    Chapter {
        title: "字幕",
        sections: &[
            (
                "识别成字幕",
                "选中带人声的片段或整条声音轨，点「字幕」，选语言后开始。识别在本机进行，逐段出结果，识别完就是一串可编辑的字幕片段。",
            ),
            (
                "词表",
                "人名、地名、专有名词老是认错时，在字幕面板里导入一份词表（一行一个词），下一次识别会优先按词表写。",
            ),
            (
                "改字幕",
                "字幕就是时间线上的文本片段：改文字、拖时间、换样式、挪位置，都和普通文本片段一样。样式可以存成预设，下次直接用。",
            ),
        ],
    },
    Chapter {
        title: "声音",
        sections: &[
            (
                "旁白",
                "插上耳机或直接用平板麦克风，点「旁白」开始录，录完自动对齐到当前时间点。录坏了可以重录，旧的一条会留在素材库里。",
            ),
            (
                "人声分离",
                "选一段声音，点「分离」，人声和背景会拆成两条轨，各自可以单独调音量或替换。处理在本机完成。",
            ),
            (
                "音量与音效",
                "片段有音量包络和淡入淡出；音效库里有 25 条现成的声音，拖进轨道就能用。",
            ),
        ],
    },
    Chapter {
        title: "画面",
        sections: &[
            (
                "变换与调色",
                "检查器的「基本」页管位置、缩放、旋转、裁剪和不透明度；「颜色」页管曝光、对比、饱和度、色轮和曲线。每个参数都能打关键帧，随时间变化。",
            ),
            (
                "效果、滤镜与转场",
                "效果库按分类列出，拖到片段上即可；滤镜 57 种、转场 22 种。LUT 可以自己导入（.cube），存成模板下次复用。",
            ),
            (
                "蒙版与抠像",
                "蒙版有六种形状，可以做羽化和反转；抠像支持纯色键和边缘分割，绿幕和没有绿幕的素材都能试。",
            ),
            (
                "增强与稳定",
                "「增强」把画面放大并补细节，「稳定」把抖动压平。两者都按片段处理，处理时时间线上会显示进度。",
            ),
            (
                "代理",
                "4K 或更长的大素材，可以让应用生成一份小代理来播放；导出仍然用原素材，画质不受影响。",
            ),
        ],
    },
    Chapter {
        title: "模型",
        sections: &[
            (
                "本应用不提供模型文件",
                "语音识别、人声分离、抠像与增强要用到的模型文件都不随安装包分发，应用也没有预置任何下载源。只有当你在设置里粘贴一个地址并点「从这个地址下载」之后，应用才会从你给的地址取回文件；你不点，它不会去取任何东西。谁提供模型、模型从哪来，由你自己决定。",
            ),
            (
                "导入",
                "在「设置」的「语音识别」页，找到要用的那一项，点「导入」：可以直接选一个已经下载到设备上的文件，也可以粘贴一个下载地址，由应用把文件取回来存好。",
            ),
            (
                "校验",
                "每个模型都有固定的文件名和校验值，装错文件会被认出来并拒绝，不会在识别到一半时才出错。",
            ),
            (
                "许可",
                "语音识别使用 whisper.cpp，按 MIT 许可证分发；许可证文本随安装包提供（licenses/whisper-mit.txt），仓库中也有副本。人声分离、抠像与增强所用组件的许可信息见仓库。",
            ),
            (
                "只在本机",
                "模型只在这台设备上运行；识别、分离、增强的内容都不会上传。",
            ),
        ],
    },
    Chapter {
        title: "导出",
        sections: &[
            (
                "导出成片",
                "点右上角「导出」：选分辨率（最高 4K）、帧率、编码和码率。H.264 最通用，H.265 同画质更小，设备支持时也可以选 AV1。",
            ),
            (
                "导出时继续编辑",
                "导出在后台跑，进度在导出面板里；这段时间可以继续剪，导出完成后再保存工程。",
            ),
            (
                "成片去哪了",
                "导出可以先写进应用目录，再保存到图库或通过系统分享发出去；导出面板里能看到最终路径。",
            ),
        ],
    },
    Chapter {
        title: "设置与快捷键",
        sections: &[
            (
                "设置页",
                "设置分七页：通用、外观、快捷键、语音识别、自动化、版本、关于。模型、语言、界面缩放、主题色都在这里换。",
            ),
            (
                "快捷键",
                "「快捷键」页列出所有动作现在的按键，点一下再按新键就能改；改坏了可以单条还原，也可以全部还原。平板上没有键盘时，这一页可以跳过。",
            ),
            (
                "界面",
                "界面语言默认跟随设备；在「通用」里换过之后，以你选的为准。缩放和主题同样随选随生效。",
            ),
        ],
    },
    Chapter {
        title: "这台设备上",
        sections: &[
            (
                "全屏与挖孔",
                "窗口是整屏的，顶部不空出一条。屏幕顶边有挖孔时，标题栏里的工程名会自动挪到挖孔左边或右边，不会被挡住。",
            ),
            (
                "文件从系统选择器进出",
                "素材、工程、导出都走系统选择器；应用只动自己沙箱里的副本，不碰你没选的文件。",
            ),
            (
                "崩溃之后",
                "应用异常退出后，下次启动会说一声，并把这次的日志留在「关于」页，方便贴进问题报告。",
            ),
        ],
    },
];

static EN: &[Chapter] = &[
    Chapter {
        title: "Start",
        sections: &[
            (
                "New and open",
                "On the launch screen, New Project asks for a name, a folder, a frame and a rate. A project you already have opens from the recent list, or from Open Project. The project lives in the folder you chose, saves as you edit, and saves once more when the window closes.",
            ),
            (
                "Media",
                "Import in the media library opens the system file picker: video, audio and pictures. Chosen files are copied into the project's own media folder, so moving or deleting the originals afterwards does not break the project.",
            ),
            (
                "CapCut drafts",
                "Import CapCut draft reads a CapCut project into a timeline here, media included. What it cannot read is listed rather than quietly dropped.",
            ),
        ],
    },
    Chapter {
        title: "Timeline",
        sections: &[
            (
                "Placing and trimming",
                "Drag media from the library onto a track. A clip's ends can be pulled in or out; a right-click or a long press splits, duplicates and deletes. With the magnetic timeline on, clips close the gaps behind a delete.",
            ),
            (
                "Tracks and timelines",
                "A timeline holds video, sound and caption tracks; tracks can be added, removed and made taller. A project can hold several timelines, one per chapter if you like.",
            ),
            (
                "Speed",
                "A clip can be sped up or slowed down as a whole, or with a speed curve drawn in the inspector's Speed page. The sound follows the change by default and can keep its pitch.",
            ),
            (
                "Touch",
                "On the tablet, drag with one finger, pinch the timeline to zoom, long-press for a menu. With a keyboard and mouse attached, the shortcuts are the desktop's.",
            ),
        ],
    },
    Chapter {
        title: "Captions",
        sections: &[
            (
                "Speech to captions",
                "Select a clip or a whole sound track with speech, open Captions and pick the language. Recognition runs on this device, a few seconds at a time, and the result is a row of editable caption clips.",
            ),
            (
                "Word lists",
                "When names and places keep coming out wrong, import a word list in the captions panel, one word per line; the next run prefers those spellings.",
            ),
            (
                "Editing",
                "A caption is a text clip on the timeline: retype it, move its time, change its style and place as any other text clip. Styles can be saved as presets.",
            ),
        ],
    },
    Chapter {
        title: "Sound",
        sections: &[
            (
                "Voiceover",
                "With headphones or the tablet's microphone, Voiceover records onto the current time; a take you did not like can be redone and the old one stays in the library.",
            ),
            (
                "Separation",
                "Select a sound and Separate splits it into a voice track and a background track, each with its own volume. It runs on this device.",
            ),
            (
                "Levels and effects",
                "Clips carry a volume envelope and fades; the sound library holds 25 ready-made effects to drag onto a track.",
            ),
        ],
    },
    Chapter {
        title: "Picture",
        sections: &[
            (
                "Transform and grade",
                "The inspector's Basic page holds position, scale, rotation, crop and opacity; Color holds exposure, contrast, saturation, wheels and curves. Every parameter takes keyframes and can change over time.",
            ),
            (
                "Effects, filters and transitions",
                "The effects shelves go by category and take a drop onto a clip; 57 filters and 22 transitions ship. A LUT can be imported (.cube) and saved as a template.",
            ),
            (
                "Masks and cutout",
                "Six mask shapes, with feathering and invert. Cutout offers a colour key and an edge cut, for green screens and for footage without one.",
            ),
            (
                "Enhance and stabilise",
                "Enhance scales a picture up and rebuilds detail; Stabilise takes the shake out. Both run per clip, with progress on the timeline.",
            ),
            (
                "Proxies",
                "A 4K or a very long clip can play through a smaller proxy the app builds; the export still reads the original, so the picture does not lose anything.",
            ),
        ],
    },
    Chapter {
        title: "Models",
        sections: &[
            (
                "No model files ship with this app",
                "The models behind speech recognition, separation, cutout and enhance are not part of the installation, and the app has no built-in download source. A file is fetched only after you paste an address and press Download from this address; nothing is fetched until you ask. Where a model comes from, and which one, is yours to decide.",
            ),
            (
                "Importing",
                "In Settings, under Speech recognition, find the entry you need and press Import: choose a file already on the device, or paste a download address and let the app fetch and store it.",
            ),
            (
                "Checking",
                "Every model has a fixed file name and a digest; a wrong file is refused at import rather than halfway through a job.",
            ),
            (
                "Licences",
                "Speech recognition uses whisper.cpp under the MIT licence; its text ships in the package (licenses/whisper-mit.txt) and is also kept in the repository. Licence details for the separation, cutout and enhance components are in the repository.",
            ),
            (
                "On this device only",
                "Models run here. What is recognised, separated or enhanced is never uploaded.",
            ),
        ],
    },
    Chapter {
        title: "Export",
        sections: &[
            (
                "Writing the file",
                "Export in the top right asks for a resolution (up to 4K), a rate, a codec and a bitrate. H.264 plays everywhere, H.265 is smaller at the same quality, and AV1 is offered where the device can encode it.",
            ),
            (
                "Editing during an export",
                "The export runs in the background, with its progress in the export sheet; you can keep editing and save the project when it is done.",
            ),
            (
                "Where it went",
                "An export can be written into the app's folder and then saved to the gallery or shared through the system; the sheet shows the final path.",
            ),
        ],
    },
    Chapter {
        title: "Settings and keys",
        sections: &[
            (
                "The pages",
                "Settings has seven pages: General, Appearance, Shortcuts, Speech recognition, Automation, Version, About. Models, language, interface scale and accent live here.",
            ),
            (
                "Shortcuts",
                "The Shortcuts page lists every action's key; press a row, then the new key. A row can be put back, or all of them. A tablet with no keyboard can skip the page.",
            ),
            (
                "Interface",
                "The interface follows the device's language until you pick one in General; after that it is yours. Scale and theme apply as you choose them.",
            ),
        ],
    },
    Chapter {
        title: "On this device",
        sections: &[
            (
                "Full screen and the cutout",
                "The window is the whole screen, with no band held empty at the top. Where the top edge has a cutout, the project name in the strip moves to its left or right rather than being covered.",
            ),
            (
                "Files through the system picker",
                "Media, projects and exports all go through the system's pickers; the app only touches the copies in its own sandbox.",
            ),
            (
                "After a crash",
                "If the app dies, the next launch says so and keeps the log on the About page, ready to paste into a report.",
            ),
        ],
    },
];
