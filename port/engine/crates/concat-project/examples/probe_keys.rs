fn main() {
    let path = std::env::args().nth(1).expect("path");
    let text = std::fs::read_to_string(&path).unwrap();
    let value: serde_json::Value = serde_json::from_str(&text).unwrap();
    let editor = concat_project::Editor::from_document(&value).expect("loads");
    for clip in &editor.project().active().clips {
        println!("clip {} keys={} {:?}", clip.id, clip.keys.len(), clip.keys);
    }
}
