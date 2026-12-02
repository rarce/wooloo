use super::*;
use std::io::Read;

pub const PATH: &str = ".claude/skills/wooloo-crew/SKILL.md";
const TEMPLATE: &str = include_str!("wooloo-crew-SKILL.md");

pub fn installed(root: &Path) -> bool {
    files::validate(root, &root.join(PATH), files::Kind::File).is_ok_and(|path| path.is_file())
}

pub fn manage(root: &Path, install: bool, expected: Option<&str>) -> Result<Value, String> {
    let path = files::validate(root, &root.join(PATH), files::Kind::File)?;
    let mut existing = match std::fs::File::open(&path) {
        Ok(file) => {
            let mut text = String::new();
            file.take(65537)
                .read_to_string(&mut text)
                .map_err(|e| e.to_string())?;
            if text.len() > 65536 {
                return Err("Existing skill exceeds 64 KiB; review it manually.".into());
            }
            Some(text)
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e.to_string()),
    };
    let revision = existing
        .as_deref()
        .map(edit::revision)
        .unwrap_or_else(|| "missing".into());
    if install {
        if expected != Some(&revision) {
            return Err("The skill changed. Review the current copy before installing.".into());
        }
        if existing.as_deref() != Some(TEMPLATE) {
            files::write(root, &path, TEMPLATE)?;
            existing = Some(TEMPLATE.into());
        }
    }
    Ok(
        json!({"existing":existing,"template":TEMPLATE,"revision":if install {edit::revision(TEMPLATE)} else {revision}}),
    )
}
