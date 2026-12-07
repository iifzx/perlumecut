// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah and Concat contributors

//! The words that ship with the app: a small Chinese glossary the captions
//! sheet can offer without a keyboard. The tablet's IME cannot type every
//! name (docs/115: `璃` is not in its `li` page), so the sheet carries
//! ready-made groups a person can tick - brands, people, jargon - and the
//! words go to whisper's initial prompt the same way the typed `Words`
//! field does.
//!
//! The file is read at compile time: one asset, no runtime path to find on
//! a phone. Its format is a heading in square brackets, then one word a
//! line, `#` for comments. Group order is the sheet's order.

use std::sync::OnceLock;

/// The headings the sheet draws a chip for, in the file's order: brands,
/// people, jargon. A fourth group in the file would need a chip and a
/// locale string, so only these three are read.
pub const COUNT: usize = 3;

/// One group's words, in the file's order, duplicates and blanks dropped.
fn groups() -> &'static [Vec<&'static str>] {
    static GROUPS: OnceLock<Vec<Vec<&'static str>>> = OnceLock::new();
    GROUPS.get_or_init(|| {
        let mut groups: Vec<Vec<&'static str>> = Vec::new();
        for line in include_str!("../../../../assets/glossary/zh.txt").lines() {
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            if line.starts_with('[') && line.ends_with(']') {
                groups.push(Vec::new());
            } else if let Some(group) = groups.last_mut() {
                if !group.contains(&line) {
                    group.push(line);
                }
            }
        }
        groups
    })
}

/// The words of every group `mask` selects - bit 0 brands, bit 1 people,
/// bit 2 jargon - one to a line. Lines, because `initial_prompt` joins
/// them the way the sound's language writes a list; blank when no group is
/// ticked.
pub fn words(mask: i32) -> String {
    let mut words = String::new();
    for (index, group) in groups().iter().enumerate().take(COUNT) {
        if mask & (1 << index) == 0 {
            continue;
        }
        for word in group {
            if !words.is_empty() {
                words.push('\n');
            }
            words.push_str(word);
        }
    }
    words
}
