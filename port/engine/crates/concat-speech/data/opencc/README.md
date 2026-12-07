# OpenCC tables

`TSCharacters.txt` and `TSPhrases.txt` are copied unmodified from OpenCC
1.1.9 (`dictionary/`), the traditional-to-simplified tables the `t2s`
configuration uses. OpenCC is Apache-2.0; see
<https://github.com/BYVoid/OpenCC>.

`concat-speech/src/t2s.rs` reads them with `include_str!` and converts with
the longest match, the way OpenCC's own maximum matching does. They are here
rather than generated into Rust so the tables stay exactly the upstream
files - a correction is a copy, not an edit.
