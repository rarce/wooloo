use super::*;
use rustix::fs::{AtFlags, Mode, OFlags, RenameFlags, openat, renameat_with, unlinkat};
use std::io::{Read, Write};

pub const PATH: &str = ".claude/skills/wooloo-crew/SKILL.md";
const TEMPLATE: &str = include_str!("wooloo-crew-SKILL.md");

pub fn installed(root: &Path) -> bool {
    files::validate(root, &root.join(PATH), files::Kind::File).is_ok_and(|path| path.is_file())
}

/// Publish without clobbering a newly created file. For updates, the same atomic
/// operation that installs the template retains the exact inode it displaced.
fn publish(root: &Path, path: &Path, reviewed: Option<&str>) -> Result<(), String> {
    let dir = files::open_parent(root, path).map_err(|e| e.to_string())?;
    let name = path.file_name().ok_or("Missing skill filename")?;
    let backup = format!(
        "SKILL.md.previous-{}",
        files::random_hex(12).map_err(|e| e.to_string())?
    );
    let fd = openat(
        &dir,
        &backup,
        OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::CLOEXEC,
        Mode::from_raw_mode(0o644),
    )
    .map_err(|e| e.to_string())?;
    let mut file = std::fs::File::from(fd);
    let flags = if reviewed.is_some() {
        RenameFlags::EXCHANGE
    } else {
        RenameFlags::NOREPLACE
    };
    if let Err(e) = file
        .write_all(TEMPLATE.as_bytes())
        .and_then(|()| file.sync_all())
        .and_then(|()| Ok(renameat_with(&dir, &backup, &dir, name, flags)?))
    {
        let _ = unlinkat(&dir, &backup, AtFlags::empty());
        return Err(format!(
            "Could not install the skill ({e}). Review the current copy before installing."
        ));
    }
    if let Some(original) = reviewed {
        let matches = (|| -> std::io::Result<bool> {
            let fd = openat(
                &dir,
                &backup,
                OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
                Mode::empty(),
            )?;
            let file = std::fs::File::from(fd);
            if !file.metadata()?.is_file() {
                return Ok(false);
            }
            let mut bytes = Vec::new();
            file.take(original.len() as u64 + 1)
                .read_to_end(&mut bytes)?;
            Ok(bytes == original.as_bytes())
        })();
        if !matches.unwrap_or(false) {
            let saved = path.with_file_name(backup);
            return Err(format!(
                "The skill changed during installation. The template is installed; your displaced copy was preserved at {}. Review both files.",
                saved.display()
            ));
        }
        // Keep the old inode even on success: an editor may still have it open for writing.
    }
    Ok(())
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
            publish(root, &path, existing.as_deref())?;
            existing = Some(TEMPLATE.into());
        }
    }
    Ok(
        json!({"existing":existing,"template":TEMPLATE,"revision":if install {edit::revision(TEMPLATE)} else {revision}}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn publish_preserves_an_edit_or_creation_after_review() {
        let root = std::env::temp_dir()
            .canonicalize()
            .unwrap()
            .join(files::random_hex(16).unwrap());
        let path = root.join(PATH);
        let parent = path.parent().unwrap();
        std::fs::create_dir_all(parent).unwrap();
        std::fs::write(&path, "editor's new copy").unwrap();
        assert!(publish(&root, &path, None).is_err());
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "editor's new copy");
        let conflict = publish(&root, &path, Some("reviewed text")).unwrap_err();
        let backup = std::fs::read_dir(parent)
            .unwrap()
            .map(|e| e.unwrap().path())
            .find(|p| p != &path)
            .unwrap();
        assert!(conflict.contains(backup.to_str().unwrap()));
        assert_eq!(
            std::fs::read_to_string(&backup).unwrap(),
            "editor's new copy"
        );
        assert_eq!(std::fs::read_to_string(&path).unwrap(), TEMPLATE);
        std::fs::remove_dir_all(root).unwrap();
    }
}
