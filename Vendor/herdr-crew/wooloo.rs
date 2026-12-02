//! One JSON request/reply per process. Inspection and preview use the caller's already-open
//! core connection. Invoking hc even for a read can start an absent daemon.
use super::*;
use serde::Deserialize;
use serde_json::json;

#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
enum Operation {
    Inspect,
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
    terminals: Vec<Value>,
}

pub fn run() -> Result<(), Fail> {
    let req: Request =
        serde_json::from_reader(std::io::stdin().lock()).map_err(|e| Fail::run(e.to_string()))?;
    if req.version != 1 || req.space.is_empty() || !req.root.is_absolute() {
        return Err(Fail::run("invalid Wooloo Crew v1 request"));
    }
    if req.operation == Operation::Start
        && (std::env::var("HC_SESSION").unwrap_or_default().is_empty()
            || !std::env::var_os("CREW_HC_BIN").is_some_and(|bin| Path::new(&bin).is_absolute()))
    {
        return Err(Fail::run(
            "Wooloo start requires an explicit hc executable and session",
        ));
    }
    let root = resolve_root(Some(&req.root))?;
    let space = hc::space_id(&root);
    let mut host = hc::Hc::from_env();
    host.wooloo_space = Some(req.space);
    let mut c = load_config(&root)?;
    let _lock = if req.operation == Operation::Start {
        let lock = lock_project(&c, &host)?;
        c = load_config(&root)?;
        Some(lock)
    } else {
        None
    };
    let supported = !c.uses_wiki_memory() && c.roles.iter().all(|r| r.kind == agent::Kind::Claude);
    let roles: Vec<_> = c
        .roles
        .iter()
        .map(|r| json!({"name":r.name,"agent":r.kind.as_str()}))
        .collect();
    let mut reply = json!({"version":1,"root":root,"crew":space,"supported":supported,"roles":roles,"actions":[],"warnings":[],"instances":[]});
    if req.operation != Operation::Inspect {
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
                    && t["labels"]["herdr.space"] == space
                    && t["address"].as_str().is_some_and(|s| !s.contains('/'))
            })
            .collect();
        let state = if req.operation == Operation::Start {
            host.load(&c, Load::Read)
                .map_err(|e| Fail::run(e.to_string()))?
        } else {
            hc::state_of(&space, &terminals)
        };
        validate_instances(&state)?;
        let mut environment = env(
            &c,
            &state,
            None,
            git::existing_worktrees(&c).map_err(Fail::run)?,
        );
        environment.resume = true;
        environment.agent_cmd = None;
        let plan = plan::plan_layout(&c, &state, &environment, Some(&space));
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
        reply["warnings"] = json!(plan.warnings().collect::<Vec<_>>());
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
