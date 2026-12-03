//! Manifest editing shared by the native Space form and the packaged CLI editor.
use super::*;
use toml_edit::{ArrayOfTables, DocumentMut, Item, Table, TableLike, value};

#[derive(Deserialize)]
pub struct Draft {
    writer: String,
    roles: Vec<DraftRole>,
}

#[derive(Deserialize)]
struct DraftRole {
    original: Option<String>,
    name: String,
    prompt: String,
}

pub fn lock(root: &Path) -> Result<ProjectLock, String> {
    ProjectLock::acquire(root, LOCK_WAIT, || {}).map_err(|err| match err {
        Busy::Held => "Another Crew command is still editing this project.".into(),
        Busy::Error(message) => message,
    })
}

pub fn source(root: &Path) -> Result<Option<String>, String> {
    let path = files::validate(root, &root.join(config::CONFIG_FILE), files::Kind::File)?;
    match std::fs::read_to_string(path) {
        Ok(text) => Ok(Some(text)),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err.to_string()),
    }
}

pub fn revision(text: &str) -> String {
    format!("{:016x}", files::fnv64(0xcbf29ce484222325, text.as_bytes()))
}

pub fn compare_write(root: &Path, expected: Option<&str>, text: &str) -> Result<(), String> {
    if source(root)?.as_deref() != expected {
        return Err("The manifest changed. Reload it before saving.".into());
    }
    files::write(root, &root.join(config::CONFIG_FILE), text)
}

fn set_text(table: &mut dyn TableLike, key: &str, text: &str) {
    if table.get(key).and_then(Item::as_str) == Some(text) {
        return;
    }
    let mut replacement = toml_edit::Value::from(text);
    if let Some(old) = table.get(key).and_then(Item::as_value) {
        *replacement.decor_mut() = old.decor().clone();
    }
    table.insert(key, Item::Value(replacement));
}

// The TOML printer orders tables by their original positions. Keep a role's nested
// provider tables beside it when its array element changes position.
fn grouped_position(table: &mut Table) {
    table.set_position(Some(isize::MAX));
    for (_, item) in table.iter_mut() {
        if let Some(child) = item.as_table_mut() {
            grouped_position(child);
        }
        if let Some(children) = item.as_array_of_tables_mut() {
            for child in children.iter_mut() {
                grouped_position(child);
            }
        }
    }
}

pub fn render(root: &Path, old: Option<&str>, draft: &Draft) -> Result<(Config, String), String> {
    let mut doc = if let Some(text) = old {
        config_edit::parse(text)?
    } else {
        let mut doc = DocumentMut::new();
        doc["version"] = value(1);
        doc["start_message"] = value(
            "Confirm your role in one line and wait for an explicit task before changing files.",
        );
        doc["workspace"] = Item::Table(Table::new());
        doc["board"] = Item::Table(Table::new());
        doc["workspace"]["label"] =
            value(root.file_name().and_then(|s| s.to_str()).unwrap_or("crew"));
        doc["board"]["tab"] = value("crew-status");
        doc
    };
    let board = doc["board"]
        .as_table_like_mut()
        .ok_or("Expected a board table")?;
    set_text(board, "writer", &draft.writer);
    let mut originals = std::collections::BTreeMap::new();
    let mut old_order = Vec::new();
    if let Some(tables) = doc
        .get("roles")
        .cloned()
        .and_then(|item| item.into_array_of_tables().ok())
    {
        for t in tables.iter() {
            let name = t["name"].as_str().ok_or("Expected a role name")?;
            originals.insert(name.to_owned(), t.clone());
            old_order.push(name.to_owned());
        }
    }
    let reordered = !old_order
        .iter()
        .map(String::as_str)
        .eq(draft.roles.iter().filter_map(|r| r.original.as_deref()))
        || draft.roles.iter().any(|r| r.original.is_none());
    let inherits_claude = doc.get("kind").and_then(Item::as_str).unwrap_or("claude") == "claude";
    let mut roles = ArrayOfTables::new();
    for role in &draft.roles {
        let mut t = match &role.original {
            Some(name) => originals
                .remove(name)
                .ok_or("Role changed or referenced twice. Reload the manifest.")?,
            None => {
                let mut table = Table::new();
                if !inherits_claude {
                    set_text(&mut table, "kind", "claude");
                }
                table
            }
        };
        set_text(&mut t, "name", &role.name);
        set_text(&mut t, "prompt", &role.prompt);
        if reordered {
            grouped_position(&mut t);
        }
        roles.push(t);
    }
    doc["roles"] = Item::ArrayOfTables(roles);
    let text = doc.to_string();
    let cfg = Config::parse(&text, root).map_err(|errs| {
        errs.iter()
            .map(ToString::to_string)
            .collect::<Vec<_>>()
            .join("\n")
    })?;
    files::validate_config(&cfg)?;
    Ok((cfg, text))
}

pub fn validate_transition(old: &Config, new: &Config, state: &HerdrState) -> Result<(), String> {
    let names = |c: &Config| {
        c.roles
            .iter()
            .map(|r| r.name.clone())
            .collect::<BTreeSet<_>>()
    };
    let roster_changed = names(old) != names(new);
    let writer_changed = old.board.writer != new.board.writer;
    let check = |label: &str, session: &str| {
        if let Some(role) = old.session_role(label)
            && (roster_changed
                || writer_changed
                || new.role(&role.name).is_none_or(|r| r.prompt != role.prompt))
        {
            return Err(format!(
                "Close the terminal for {label} in session {session} before changing its instructions, peers or board writer."
            ));
        }
        Ok(())
    };
    let selected = std::env::var("HC_SESSION").map_err(|e| e.to_string())?;
    if let Some(ws) = &state.workspace {
        for tab in &ws.tabs {
            check(&tab.label, &selected)?;
        }
    }
    if roster_changed
        || writer_changed
        || old
            .roles
            .iter()
            .any(|r| new.role(&r.name).is_none_or(|n| n.prompt != r.prompt))
    {
        check_other_sessions(&hc::space_id(&old.root), &selected, check)?;
    }
    if roster_changed || writer_changed {
        let path = files::validate(&new.root, &new.board_path(), files::Kind::File)?;
        match std::fs::read(path) {
            Ok(bytes) => {
                board::model::load(&bytes, new).map_err(|reason| format!("The current board would be invalid: {reason:?}. Update the board before changing these roles."))?;
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.to_string()),
        }
    }
    Ok(())
}

// Read core recovery records so checking another session never starts its daemon.
// Kept terminals parked by a stopped core can resume the same role.
fn check_other_sessions(
    space: &str,
    selected: &str,
    check: impl Fn(&str, &str) -> Result<(), String>,
) -> Result<(), String> {
    let state = std::env::var_os("XDG_STATE_HOME")
        .filter(|s| !s.is_empty())
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".local/state")))
        .ok_or("Cannot locate local core sessions")?
        .join("herdr-core");
    for entry in std::fs::read_dir(&state)
        .map_err(|e| format!("Cannot inspect local sessions at {}: {e}", state.display()))?
    {
        let entry = entry.map_err(|e| e.to_string())?;
        let session = entry.file_name();
        if session == selected || !entry.file_type().map_err(|e| e.to_string())?.is_dir() {
            continue;
        }
        let path = entry.path().join("terminals.json");
        let bytes = match std::fs::read(&path) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            Err(e) => return Err(format!("Cannot inspect {}: {e}", path.display())),
        };
        let saved: Value = serde_json::from_slice(&bytes)
            .map_err(|e| format!("Cannot inspect {}: {e}", path.display()))?;
        let terminals = saved["terminals"]
            .as_object()
            .ok_or_else(|| format!("Unrecognized terminal records at {}", path.display()))?;
        for t in terminals.values() {
            if t["state"] == "live"
                && t["labels"]["herdr.space"] == space
                && let Some(label) = t["labels"]["crew.tab"].as_str()
            {
                check(label, &session.to_string_lossy())?;
            }
        }
    }
    Ok(())
}
