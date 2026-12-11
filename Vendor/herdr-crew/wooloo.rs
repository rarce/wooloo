//! One JSON request/reply per process. Inspection and preview use the caller's already-open
//! core connection. Invoking hc even for a read can start an absent daemon.
#[path = "wooloo_edit.rs"]
pub(crate) mod edit;
#[path = "wooloo_messaging.rs"]
pub(crate) mod messaging;
#[path = "wooloo_skill.rs"]
pub(crate) mod skill;
use super::*;
use serde::Deserialize;
use serde_json::json;

#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
enum Operation {
    Inspect,
    Skill,
    InstallSkill,
    Board,
    Save,
    Plan,
    Start,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Request {
    version: u32,
    operation: Operation,
    root: PathBuf,
    space: String,
    /// The Herdr app's id of that Space; absent where the app has none for it.
    app_space: Option<String>,
    terminals: Vec<Value>,
    revision: Option<String>,
    preview: Option<String>,
    draft: Option<edit::Draft>,
}

pub fn run() -> Result<(), Fail> {
    let req: Request =
        serde_json::from_reader(std::io::stdin().lock()).map_err(|e| Fail::run(e.to_string()))?;
    if req.version != 1 || req.space.is_empty() || !req.root.is_absolute() {
        return Err(Fail::run("invalid Wooloo Crew v1 request"));
    }
    if matches!(req.operation, Operation::Start | Operation::Save)
        && (std::env::var("HC_SESSION").unwrap_or_default().is_empty()
            || !std::env::var_os("CREW_HC_BIN").is_some_and(|bin| Path::new(&bin).is_absolute()))
    {
        return Err(Fail::run(
            "Wooloo start requires an explicit hc executable and session",
        ));
    }
    let root = resolve_root(Some(&req.root))?;
    let space = hc::space_id(&root);
    if req.operation == Operation::Board {
        let board =
            read_board(&root).unwrap_or_else(|error| json!({"state":"invalid","error":error}));
        println!(
            "{}",
            json!({"version":1,"root":root,"crew":space,"supported":true,"roles":[],"instances":[],"actions":[],"warnings":[],"board":board})
        );
        return Ok(());
    }
    if matches!(req.operation, Operation::Skill | Operation::InstallSkill) {
        let install = req.operation == Operation::InstallSkill;
        let _lock = install
            .then(|| edit::lock(&root))
            .transpose()
            .map_err(Fail::run)?;
        let info = skill::manage(&root, install, req.revision.as_deref()).map_err(Fail::run)?;
        println!(
            "{}",
            json!({"version":1,"root":root,"crew":space,"supported":true,"roles":[],"instances":[],"actions":[],"warnings":[],"skill":info})
        );
        return Ok(());
    }
    let mut host = hc::Hc::from_env();
    host.wooloo_space = Some(req.space);
    host.app_space = req.app_space.filter(|id| !id.is_empty());
    let _lock = matches!(req.operation, Operation::Start | Operation::Save)
        .then(|| edit::lock(&root))
        .transpose()
        .map_err(Fail::run)?;
    let mut source = edit::source(&root).map_err(Fail::run)?;
    let mut revision = source.as_deref().map(edit::revision);
    let supports = |c: &Config| {
        !c.is_tree()
            && !c.uses_wiki_memory()
            && c.roles.iter().all(|r| r.kind == agent::Kind::Claude)
    };
    if req.operation == Operation::Save {
        if revision != req.revision {
            return Err(Fail::run("The manifest changed. Reload before saving."));
        }
        let old = source.as_ref().map(|_| load_config(&root)).transpose()?;
        if old.as_ref().is_some_and(|c| !supports(c)) {
            return Err(Fail::run("This crew can only be inspected."));
        }
        let (new, updated) = edit::render(
            &root,
            source.as_deref(),
            req.draft
                .as_ref()
                .ok_or_else(|| Fail::run("Missing role definitions"))?,
        )
        .map_err(Fail::run)?;
        if let Some(old) = old {
            let state = host
                .load(&old, Load::Read)
                .map_err(|e| Fail::run(e.to_string()))?;
            edit::validate_transition(&old, &new, &state).map_err(Fail::run)?;
        }
        edit::compare_write(&root, source.as_deref(), &updated).map_err(Fail::run)?;
        revision = Some(edit::revision(&updated));
        source = Some(updated);
    }
    if source.is_none() && req.operation == Operation::Inspect {
        println!(
            "{}",
            json!({"version":1,"root":root,"crew":space,"exists":false,"supported":true,"roles":[],"actions":[],"warnings":[],"instances":[]})
        );
        return Ok(());
    }
    let c = Config::parse(
        source
            .as_deref()
            .ok_or_else(|| Fail::run("No crew manifest"))?,
        &root,
    )
    .map_err(|errors| {
        Fail::run(
            errors
                .iter()
                .map(ToString::to_string)
                .collect::<Vec<_>>()
                .join("\n"),
        )
    })?;
    files::validate_config(&c).map_err(Fail::run)?;
    let supported = supports(&c);
    let roles: Vec<_> = c
        .roles
        .iter()
        .map(|r| {
            let (model, effort) = init::options_model_effort(&r.agent());
            json!({"name":r.name,"agent":r.kind.as_str(),"prompt":r.prompt,"model":model,"effort":effort,
                   "checkout":if r.worktree { c.worktree_path(&r.name) } else { Some(root.clone()) }})
        })
        .collect();
    let mut reply = json!({"version":1,"root":root,"crew":space,"exists":true,"revision":revision,"writer":c.board.writer,"supported":supported,"roles":roles,"actions":[],"warnings":[],"instances":[]});
    reply["topology"] = json!(if c.is_tree() { "Tree" } else { "Tabs" });
    reply["memory"] = json!(if c.uses_wiki_memory() { "Wiki" } else { "JSON" });
    reply["workers"] = json!(c.codex_workers.iter().map(|w| w.name.as_str()).collect::<Vec<_>>());
    if matches!(req.operation, Operation::Plan | Operation::Start) {
        if !supported {
            return Err(Fail::run(
                "Wooloo start requires Claude roles and JSON memory",
            ));
        }
        let terminals: Vec<_> = req
            .terminals
            .into_iter()
            .filter(|t| {
                t["state"] == "live"
                    && hc::crew_of(t) == Some(space.as_str())
                    && t["address"].as_str().is_some_and(|s| !s.contains('/'))
            })
            .collect();
        let state = if req.operation == Operation::Start {
            host.load(&c, Load::Read)
                .map_err(|e| Fail::run(e.to_string()))?
        } else {
            let place = hc::placement(&terminals, host.app_space.as_deref(), &space);
            hc::state_of(&place, &terminals)
        };
        validate_instances(&state)?;
        let mut environment = env(
            &c,
            &state,
            None,
            git::existing_worktrees(&c).map_err(Fail::run)?,
        );
        environment.wooloo = true;
        environment.resume = true;
        environment.agent_cmd = None;
        // Where new roles go: with the crew's terminals, else where a new crew belongs.
        let place = state.workspace.as_ref().map_or_else(
            || hc::placement(&[], host.app_space.as_deref(), &space),
            |w| w.id.clone(),
        );
        let plan = plan::plan_layout(&c, &state, &environment, Some(&place));
        reply["actions"] = json!(
            plan.verdicts
                .iter()
                .map(
                    |(role, verdict)| json!({"role":role,"action":match verdict {
                        plan::Verdict::Create => "create",
                        plan::Verdict::Occupied(_) => "running",
                        plan::Verdict::NoAgent => "stopped",
                        plan::Verdict::Resume(_) => "resume",
                        plan::Verdict::Repair => "repair",
                        plan::Verdict::LeaveAlone(_) => "skip",
                    }})
                )
                .collect::<Vec<_>>()
        );
        reply["steps"] = json!(
            plan.actions()
                .filter(|step| matches!(step, plan::Step::CreateWorktree { .. }))
                .map(ToString::to_string)
                .collect::<Vec<_>>()
        );
        reply["warnings"] = json!(plan.warnings().collect::<Vec<_>>());
        let signature = json!([
            revision,
            reply["actions"],
            reply["warnings"],
            plan.actions().map(ToString::to_string).collect::<Vec<_>>(),
            state.workspace.as_ref().map(|w| w
                .panes
                .iter()
                .map(|p| (&p.id, &p.agent_session))
                .collect::<std::collections::BTreeMap<_, _>>())
        ]);
        let token = edit::revision(&signature.to_string());
        if req.operation == Operation::Start
            && req
                .preview
                .as_ref()
                .is_some_and(|expected| expected != &token)
        {
            return Err(Fail::run(
                "The crew plan changed. Preview again before starting.",
            ));
        }
        if req.operation == Operation::Plan {
            reply["preview"] = json!(token);
        }
        let observed = if req.operation == Operation::Start {
            let mut output = Output {
                diagnostics_only: true,
                ..Default::default()
            };
            herdr::execute(&host, &c, &state, &plan, &mut output).map_err(Fail::run)?;
            reply["warnings"] = json!(output.warnings);
            host.load(&c, Load::Read)
                .map_err(|e| Fail::run(e.to_string()))?
        } else {
            state
        };
        validate_instances(&observed)?;
        if let Some(ws) = observed.workspace {
            reply["instances"] = json!(ws.tabs.iter().filter_map(|tab| {
                let pane = ws.panes.iter().find(|pane| pane.tab_id == tab.id)?;
                Some(json!({"role":tab.label,"address":pane.id,"session":pane.agent_session}))
            }).collect::<Vec<_>>());
        }
    }
    println!("{reply}");
    Ok(())
}

fn validate_instances(state: &HerdrState) -> Result<(), Fail> {
    if let Some(ws) = &state.workspace {
        let mut names = BTreeSet::new();
        let mut pane_tabs = BTreeSet::new();
        if ws.tabs.iter().any(|tab| !names.insert(&tab.label))
            || ws.panes.iter().any(|pane| !pane_tabs.insert(&pane.tab_id))
        {
            return Err(Fail::run(
                "multiple live terminals claim the same crew role or tab",
            ));
        }
    }
    Ok(())
}

fn read_board(root: &Path) -> Result<Value, String> {
    let Some(text) = edit::source(root)? else {
        return Ok(json!({"state":"noManifest"}));
    };
    let config = Config::parse(&text, root).map_err(|e| {
        e.iter()
            .map(ToString::to_string)
            .collect::<Vec<_>>()
            .join("\n")
    })?;
    let wiki = config.uses_wiki_memory();
    let directory = if wiki {
        memory::resolve(root, &memory::BaseEnv::from_process())?.decision.dir
    } else {
        root.to_path_buf()
    };
    let configured = if wiki { directory.join("now.md") } else { config.board_path() };
    if wiki && !directory.exists() {
        // First up pins the wiki in Git. Watch that file while its data directory is absent.
        let pin = git::common_dir(root)?.join(memory::PIN_FILE);
        return Ok(json!({"state":"wiki","path":configured,"watchPath":pin}));
    }
    let root = directory.as_path();
    let path = match files::validate(root, &configured, files::Kind::File) {
        Ok(path) => path,
        Err(error) => {
            // Observe the rejected entry from a safe parent. Never follow it to install a watcher.
            let mut entry = configured.as_path();
            while let Some(parent) = entry.parent() {
                if parent == root || files::validate(root, parent, files::Kind::Directory).is_ok() {
                    return Ok(
                        json!({"state":"invalid","path":configured,"watchPath":entry,"error":error}),
                    );
                }
                entry = parent;
            }
            return Err(error);
        }
    };
    let mut board = json!({"path":path,"writer":config.board.writer});
    let bytes = match read_board_bytes(&path) {
        Ok(bytes) => bytes,
        Err(e) => {
            board["state"] = json!(if e.kind() == std::io::ErrorKind::NotFound {
                "missing"
            } else {
                "invalid"
            });
            board["error"] = json!(e.to_string());
            return Ok(board);
        }
    };
    let status = if wiki {
        let log = files::validate(root, &root.join("log.md"), files::Kind::File)?;
        let recent = match read_board_bytes(&log) {
            Ok(bytes) => Some(bytes),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
            Err(e) => return Err(e.to_string()),
        };
        board["activityPath"] = json!(log);
        board::model::load_markdown(&bytes, recent.as_deref(), &config, &TimeZone::system())
    } else {
        board::model::load(&bytes, &config)
    };
    match status {
        Ok(status) => {
            board["state"] = json!("ready");
            board["content"] = json!({
                "updatedAt":status.updated_at.to_string(),
                "sessions":status.sessions.iter().map(|s| json!({"role":s.role,"state":s.state.label(),"now":s.now,"next":s.next,"note":s.note,"updatedAt":s.updated_at.map(|t|t.to_string())})).collect::<Vec<_>>(),
                "owner":{"urgent":status.owner.urgent,"beforeMain":status.owner.before_main,"optional":status.owner.optional},
                "recent":status.recent.iter().map(|r|json!({"at":r.at.to_string(),"text":r.text})).collect::<Vec<_>>()
            });
        }
        Err(reason) => {
            board["state"] = json!("invalid");
            board["error"] = json!(match reason {
                board::model::Unavailable::Json(s) => s,
                board::model::Unavailable::Schema(errors) => errors.join("\n"),
                board::model::Unavailable::Missing => "Board unavailable".into(),
            });
        }
    }
    Ok(board)
}

fn read_board_bytes(path: &Path) -> std::io::Result<Vec<u8>> {
    use std::io::Read;
    const MAX_BOARD_BYTES: u64 = 4 * 1024 * 1024;
    std::fs::File::open(path).and_then(|file| {
        let mut bytes = Vec::new();
        file.take(MAX_BOARD_BYTES + 1).read_to_end(&mut bytes)?;
        if bytes.len() as u64 > MAX_BOARD_BYTES {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidData,
                "Board exceeds the 4 MiB limit.",
            ));
        }
        Ok(bytes)
    })
}
