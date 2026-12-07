// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah and Concat contributors

//! Traditional characters turned simplified, for Chinese captions.
//!
//! whisper writes Mandarin in traditional characters whatever the audio
//! and whatever the interface language: measured on the tablet with tiny,
//! base and small, `鸿蒙/转写/测试` came back as `紅盟/專寫/課式` at best
//! (docs/110). A mainland reader wants simplified, and the words whisper
//! mangles are the ones a vocabulary is for. So a Chinese run is converted
//! here, after whisper and before the captions are made.
//!
//! The tables are OpenCC's (`t2s`: [`CHARACTERS`] and [`PHRASES`], copied
//! whole into `data/opencc/`, Apache-2.0) and are applied the way OpenCC
//! applies them: at each place in the text the longest key either table has
//! wins, so `乾隆` stays `乾隆` while a lone `乾` becomes `干`, and
//! `頭髮` becomes `头发` while `發現` becomes `发现`. Characters in no table
//! are left as they are, which is most of them.

use std::collections::HashMap;
use std::sync::OnceLock;

/// One `key<TAB>value` a line; several candidates for a value are separated
/// by spaces, and the first is the one `t2s` writes.
const CHARACTERS: &str = include_str!("../data/opencc/TSCharacters.txt");
const PHRASES: &str = include_str!("../data/opencc/TSPhrases.txt");

/// Both tables as one lookup: a phrase and a character are told apart by
/// their length alone, which is what the longest match needs.
struct Tables {
    entries: HashMap<&'static str, &'static str>,
    /// The longest key, in characters: the most a match may take.
    longest: usize,
}

/// The tables, parsed once for the life of the process. Some four thousand
/// lines, read at the first Chinese caption and never again.
fn tables() -> &'static Tables {
    static TABLES: OnceLock<Tables> = OnceLock::new();
    TABLES.get_or_init(|| {
        let mut entries: HashMap<&'static str, &'static str> = HashMap::new();
        let mut longest = 1;
        for table in [PHRASES, CHARACTERS] {
            for line in table.lines() {
                let Some((key, value)) = line.split_once('\t') else {
                    continue;
                };
                // The first of the candidates, as OpenCC's t2s writes it.
                let Some(value) = value.split_whitespace().next() else {
                    continue;
                };
                // A single character that converts to itself says nothing;
                // a phrase that does - `乾隆` - is OpenCC's way of holding
                // its characters against the character table, and is kept.
                if key.is_empty() || (key == value && key.chars().count() == 1) {
                    continue;
                }
                longest = longest.max(key.chars().count());
                entries.insert(key, value);
            }
        }
        Tables { entries, longest }
    })
}

/// `text` with its traditional characters written simplified. Text with
/// nothing to convert comes back as it was, so a call costs a scan and no
/// allocation beyond the answer itself.
pub fn to_simplified(text: &str) -> String {
    let tables = tables();
    // Where each character starts, and the end of the text after them:
    // everything below is slicing by these, so no candidate costs a String.
    let starts: Vec<usize> = text
        .char_indices()
        .map(|(at, _)| at)
        .chain(std::iter::once(text.len()))
        .collect();
    let mut out = String::with_capacity(text.len());
    let mut at = 0;
    while at + 1 < starts.len() {
        // The longest key that fits in what is left, and down from there.
        let room = (starts.len() - 1 - at).min(tables.longest);
        let mut taken = None;
        for length in (1..=room).rev() {
            let candidate = &text[starts[at]..starts[at + length]];
            if let Some(simplified) = tables.entries.get(candidate) {
                out.push_str(simplified);
                taken = Some(length);
                break;
            }
        }
        // Nothing matched: the character goes through as it is.
        let length = taken.unwrap_or(1);
        if taken.is_none() {
            out.push_str(&text[starts[at]..starts[at + 1]]);
        }
        at += length;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::to_simplified;

    #[test]
    fn a_sentence_in_traditional_comes_back_simplified() {
        assert_eq!(
            to_simplified("你好，這是鴻蒙平板上的語音轉寫測試。"),
            "你好，这是鸿蒙平板上的语音转写测试。"
        );
    }

    /// The pairs that make a character table wrong on its own: the longest
    /// match keeps the names that are proper nouns, and the words whose
    /// traditional and simplified forms share a character.
    #[test]
    fn phrases_hold_their_own_against_a_character() {
        assert_eq!(to_simplified("乾隆與乾坤"), "乾隆与乾坤");
        assert_eq!(to_simplified("著名著作"), "著名著作");
        assert_eq!(to_simplified("頭髮和發現"), "头发和发现");
        assert_eq!(to_simplified("乾杯"), "干杯");
    }

    #[test]
    fn text_with_nothing_traditional_is_unchanged() {
        assert_eq!(to_simplified("这是简体，English 和 123。"), "这是简体，English 和 123。");
        assert_eq!(to_simplified(""), "");
    }
}
