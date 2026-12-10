//! Agents come back after a restart. A reboot (or a stopped core) ends every
//! program; the core gives kept terminals a fresh shell in the same folder, but
//! the Claude Code conversation that ran there is not started again.
//!
//! While Claude Code runs in a terminal, Perla keeps its session on that
//! terminal as a label (`perla.resume`), which the core stores with the
//! terminal. A terminal that comes back as a shell with that label gets
//! `claude --resume <session>` typed into it: by itself (settings.json's
//! `resume_agents`, on unless false) or from `agent.resume_all`.
//!
//! The label says which shell the session ran under and when it was noted, so
//! quitting Claude yourself (same shell, still there) forgets the session,
//! and only a shell that replaced the old one resumes it.
//!
//! A shutdown looks like quitting at first: macOS stops every program at once,
//! Claude ends straight away and an interactive shell (which ignores SIGTERM)
//! outlives it by seconds. So a session is forgotten only once its shell has
//! gone a while without Claude; a shutdown ends everything long before that.

use serde_json::Value;
use std::collections::HashMap;
use std::time::{Duration, Instant};

pub const LABEL: &str = "perla.resume";

/// How long after typing a resume the shell may still be what's in front.
const STARTING: Duration = Duration::from_secs(30);
const EVERY: Duration = Duration::from_secs(3);
/// How long a shell must go on without Claude before its session is forgotten.
const QUIT: Duration = Duration::from_secs(120);

/// What a terminal's label remembers.
#[derive(Debug, Clone, PartialEq)]
pub struct Noted {
    pub session: String,
    /// The terminal's own program (its shell) when the session was noted.
    pub pid: u64,
    /// Seconds since 1970 when it was noted.
    pub at: u64,
}

impl Noted {
    pub fn parse(label: &str) -> Option<Self> {
        let mut words = label.split(' ');
        let (kind, session, pid, at) = (words.next()?, words.next()?, words.next()?, words.next()?);
        if kind != "claude" || !is_session(session) || words.next().is_some() {
            return None;
        }
        Some(Noted { session: session.to_owned(), pid: pid.parse().ok()?, at: at.parse().ok()? })
    }

    pub fn label(&self) -> String {
        format!("claude {} {} {}", self.session, self.pid, self.at)
    }
}

/// A session id is typed into a shell: only what Claude Code writes (a UUID) goes there.
fn is_session(id: &str) -> bool {
    (8..=64).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')
}

#[derive(Debug, Clone, PartialEq)]
pub enum Step {
    /// Remember (or, with None, forget) the session on the terminal.
    Label { terminal: String, value: Option<String> },
    /// Type the resume into the terminal's new shell and remember it under that shell.
    Resume { terminal: String, session: String, label: String },
}

/// What is known when deciding.
pub struct Now<'a> {
    /// Seconds since 1970.
    pub at: u64,
    /// When this computer started, if known: anything noted before it ran under a shell that's gone.
    pub boot: Option<u64>,
    /// Whether to type resumes (the setting, or the command asking).
    pub resume: bool,
    /// The session of the Claude Code process with this pid, if it has one.
    pub session_of: &'a dyn Fn(u64) -> Option<String>,
    /// Whether a resume was typed into this terminal moments ago.
    pub starting: &'a dyn Fn(&str) -> bool,
}

fn is_claude(record: &Value, foreground: &Value) -> bool {
    let named = foreground["argv"][0].as_str().is_some_and(|program| program.rsplit('/').next() == Some("claude"));
    let reported = record["report"]["app"].as_str().or_else(|| record["status"]["app"].as_str()) == Some("claude-code");
    named || reported
}

/// The steps for these terminals (records as the core lists them, or as the window keeps them).
pub fn plan<'a>(records: impl Iterator<Item = &'a Value>, now: &Now) -> Vec<Step> {
    let mut steps = Vec::new();
    for record in records {
        let Some(terminal) = record["address"].as_str() else { continue };
        // Other machines keep their own sessions; sub-agents and bots are started again by whoever runs them.
        if terminal.contains('/') || record["state"] != "live" || !record["parent"].is_null() {
            continue;
        }
        if record["name"].as_str().is_some_and(|name| name.starts_with("bot-")) {
            continue;
        }
        // Lost and not yet replaced: nothing to say until it has a program again.
        let Some(pid) = record["pid"].as_u64() else { continue };
        let noted = record["labels"][LABEL].as_str().and_then(Noted::parse);
        let foreground = &record["foreground"];
        let in_front = foreground["pid"].as_u64();

        if let Some(claude) = in_front.filter(|_| is_claude(record, foreground)) {
            // Its session file can be a moment behind the process; the next look has it.
            let Some(session) = (now.session_of)(claude).filter(|s| is_session(s)) else { continue };
            if noted.as_ref().is_none_or(|n| n.session != session || n.pid != pid) {
                let value = Noted { session, pid, at: now.at }.label();
                steps.push(Step::Label { terminal: terminal.to_owned(), value: Some(value) });
            }
            continue;
        }
        let Some(noted) = noted else { continue };
        if (now.starting)(terminal) {
            continue;
        }
        let replaced = noted.pid != pid || now.boot.is_some_and(|boot| noted.at < boot);
        if !replaced {
            // The same shell without Claude: the person quit it, or a resume didn't take.
            steps.push(Step::Label { terminal: terminal.to_owned(), value: None });
            continue;
        }
        // Only into a shell waiting at its prompt, never into something else running there.
        let at_prompt = in_front.is_none_or(|front| front == pid);
        if now.resume && at_prompt {
            let label = Noted { session: noted.session.clone(), pid, at: now.at }.label();
            steps.push(Step::Resume { terminal: terminal.to_owned(), session: noted.session, label });
        }
    }
    steps
}

/// The session a running Claude Code process wrote down (`~/.claude/sessions/<pid>.json`).
pub fn session_of(pid: u64) -> Option<String> {
    let home = std::env::var_os("HOME")?;
    let text = std::fs::read_to_string(std::path::Path::new(&home).join(".claude/sessions").join(format!("{pid}.json"))).ok()?;
    let file: Value = serde_json::from_str(&text).ok()?;
    // A pid is reused after a restart: the file must be about this process, and a session a person talks to.
    if file["pid"].as_u64() != Some(pid) || file["kind"].as_str().is_some_and(|kind| kind != "interactive") {
        return None;
    }
    file["sessionId"].as_str().map(str::to_owned)
}

/// When this computer started, in seconds since 1970.
#[cfg(target_os = "macos")]
pub fn boot_time() -> Option<u64> {
    let mut time = libc::timeval { tv_sec: 0, tv_usec: 0 };
    let mut size = std::mem::size_of::<libc::timeval>();
    let done = unsafe { libc::sysctlbyname(c"kern.boottime".as_ptr(), (&mut time as *mut libc::timeval).cast(), &mut size, std::ptr::null_mut(), 0) };
    (done == 0 && time.tv_sec > 0).then_some(time.tv_sec as u64)
}

#[cfg(not(target_os = "macos"))]
pub fn boot_time() -> Option<u64> {
    None
}

fn seconds_now() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// The window's memory between looks.
#[derive(Default)]
pub struct Resumer {
    looked: Option<Instant>,
    /// Terminals a resume was typed into, and when.
    typed: HashMap<String, Instant>,
    /// Labels written and not yet seen back from the core.
    written: HashMap<String, (Option<String>, Instant)>,
    /// Terminals whose shell is back in front of a noted session, and since when.
    quit: HashMap<String, Instant>,
    boot: Option<Option<u64>>,
}

impl Resumer {
    /// Every tick: at most one look every few seconds. Returns the steps to carry out.
    pub fn tend<'a>(&mut self, records: impl Iterator<Item = &'a Value>, resume: bool) -> Vec<Step> {
        if self.looked.is_some_and(|at| at.elapsed() < EVERY) {
            return Vec::new();
        }
        self.look(records, resume)
    }

    /// A look now, whatever the last one was.
    pub fn look<'a>(&mut self, records: impl Iterator<Item = &'a Value>, resume: bool) -> Vec<Step> {
        self.looked = Some(Instant::now());
        self.typed.retain(|_, at| at.elapsed() < STARTING);
        self.written.retain(|_, (_, at)| at.elapsed() < Duration::from_secs(10));
        let boot = *self.boot.get_or_insert_with(boot_time);
        let typed = &self.typed;
        let now = Now { at: seconds_now(), boot, resume, session_of: &session_of, starting: &|terminal| typed.contains_key(terminal) };
        let mut steps = plan(records, &now);
        // Forgotten only after a while: a shutdown takes Claude first and the shell moments later.
        let quitting: Vec<&String> = steps.iter().filter_map(|step| match step {
            Step::Label { terminal, value: None } => Some(terminal),
            _ => None,
        }).collect();
        self.quit.retain(|terminal, _| quitting.contains(&terminal));
        for terminal in quitting {
            self.quit.entry(terminal.clone()).or_insert_with(Instant::now);
        }
        steps.retain(|step| match step {
            Step::Label { terminal, value: None } => self.quit.get(terminal).is_some_and(|since| since.elapsed() >= QUIT),
            _ => true,
        });
        // A label on its way to the core isn't written twice.
        steps.retain(|step| match step {
            Step::Label { terminal, value } => self.written.get(terminal).is_none_or(|(written, _)| written != value),
            Step::Resume { .. } => true,
        });
        for step in &steps {
            match step {
                Step::Label { terminal, value } => {
                    self.written.insert(terminal.clone(), (value.clone(), Instant::now()));
                }
                Step::Resume { terminal, label, .. } => {
                    self.typed.insert(terminal.clone(), Instant::now());
                    self.written.insert(terminal.clone(), (Some(label.clone()), Instant::now()));
                }
            }
        }
        steps
    }
}

/// Carries a step out against the core. Blocks: run it off the UI thread.
pub fn carry(core: &crate::hc::Core, step: &Step) -> anyhow::Result<()> {
    let label = |terminal: &str, value: Option<&str>| {
        core.call("terminal.label", serde_json::json!({ "terminal": terminal, "labels": { LABEL: value.unwrap_or("") } })).map(|_| ())
    };
    match step {
        Step::Label { terminal, value } => label(terminal, value.as_deref()),
        Step::Resume { terminal, session, label: noted } => {
            // Noted under the new shell first: if typing fails, the next look sees a plain shell and forgets it.
            label(terminal, Some(noted))?;
            let text = format!("claude --resume {session}");
            core.call_timeout("terminal.send", serde_json::json!({ "terminal": terminal, "text": text }), Duration::from_secs(30)).map(|_| ())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const S: &str = "02360daa-ae48-4164-94cd-7e40989dc74b";
    const OTHER: &str = "6608c13f-0760-4af9-8e2c-c72a1528d292";

    fn shell(pid: u64, label: Option<&str>) -> Value {
        let mut record = json!({ "address": "t1", "state": "live", "pid": pid, "parent": null, "labels": {},
            "foreground": { "pid": pid, "argv": ["/bin/zsh", "-l"] } });
        if let Some(label) = label {
            record["labels"][LABEL] = label.into();
        }
        record
    }

    fn with_claude(mut record: Value, claude: u64) -> Value {
        record["foreground"] = json!({ "pid": claude, "argv": ["claude", "--resume", S], "name": "2.1.332" });
        record
    }

    fn steps(record: &Value, boot: Option<u64>, resume: bool, session: Option<&str>, starting: bool) -> Vec<Step> {
        let session = session.map(str::to_owned);
        plan(std::iter::once(record), &Now { at: 2000, boot, resume, session_of: &move |_| session.clone(), starting: &|_| starting })
    }

    fn noted(pid: u64, at: u64) -> String {
        Noted { session: S.into(), pid, at }.label()
    }

    #[test]
    fn a_label_round_trips_and_only_a_session_id_is_ever_typed() {
        let n = Noted { session: S.into(), pid: 2022, at: 1795585919 };
        assert_eq!(Noted::parse(&n.label()), Some(n));
        assert_eq!(Noted::parse("claude x;rm -rf ~ 1 2"), None);
        assert_eq!(Noted::parse("codex 02360daa-ae48 1 2"), None);
        assert_eq!(Noted::parse(""), None);
    }

    #[test]
    fn claude_in_front_is_noted_once_and_again_when_its_session_changes() {
        let running = with_claude(shell(50, None), 77);
        assert_eq!(steps(&running, Some(1000), true, Some(S), false), [Step::Label { terminal: "t1".into(), value: Some(noted(50, 2000)) }]);
        // Its session file isn't written yet.
        assert_eq!(steps(&running, Some(1000), true, None, false), []);
        let known = with_claude(shell(50, Some(&noted(50, 1500))), 77);
        assert_eq!(steps(&known, Some(1000), true, Some(S), false), []);
        // /clear starts another session in the same process.
        assert_eq!(steps(&known, Some(1000), true, Some(OTHER), false),
            [Step::Label { terminal: "t1".into(), value: Some(Noted { session: OTHER.into(), pid: 50, at: 2000 }.label()) }]);
    }

    #[test]
    fn quitting_claude_forgets_it_and_a_replaced_shell_resumes_it() {
        // The same shell, Claude gone: the person quit.
        assert_eq!(steps(&shell(50, Some(&noted(50, 1500))), Some(1000), true, Some(S), false), [Step::Label { terminal: "t1".into(), value: None }]);
        // A new shell after the core lost the old one.
        let resume = [Step::Resume { terminal: "t1".into(), session: S.into(), label: noted(60, 2000) }];
        assert_eq!(steps(&shell(60, Some(&noted(50, 1500))), Some(1000), true, None, false), resume);
        // After a reboot the new shell can get the old one's pid: when it was noted decides.
        let resume = [Step::Resume { terminal: "t1".into(), session: S.into(), label: noted(50, 2000) }];
        assert_eq!(steps(&shell(50, Some(&noted(50, 900))), Some(1000), true, None, false), resume);
    }

    #[test]
    fn nothing_is_typed_when_off_or_into_a_busy_or_starting_terminal() {
        let back = shell(60, Some(&noted(50, 1500)));
        // Off: it stays noted, for the command.
        assert_eq!(steps(&back, Some(1000), false, None, false), []);
        // Just typed: Claude is still starting, and the label isn't forgotten meanwhile.
        assert_eq!(steps(&back, Some(1000), true, None, true), []);
        assert_eq!(steps(&shell(60, Some(&noted(60, 1990))), Some(1000), true, None, true), []);
        // Something else runs in the new shell.
        let mut busy = back.clone();
        busy["foreground"] = json!({ "pid": 99, "argv": ["vim"] });
        assert_eq!(steps(&busy, Some(1000), true, None, false), []);
    }

    #[test]
    fn other_machines_sub_agents_bots_and_lost_terminals_are_left_alone() {
        let label = noted(50, 1500);
        let mut remote = shell(60, Some(&label));
        remote["address"] = "mini/t1".into();
        let mut child = shell(60, Some(&label));
        child["parent"] = "t9".into();
        let mut bot = shell(60, Some(&label));
        bot["name"] = "bot-cafe-bot".into();
        let mut lost = shell(60, Some(&label));
        lost["pid"] = Value::Null;
        let mut finished = shell(60, Some(&label));
        finished["state"] = "finished".into();
        for record in [remote, child, bot, lost, finished] {
            assert_eq!(steps(&record, Some(1000), true, None, false), [], "{record}");
        }
    }

    #[test]
    fn a_label_on_its_way_is_not_written_twice_and_a_typed_resume_is_given_time() {
        let mut resumer = Resumer { boot: Some(Some(1000)), ..Resumer::default() };
        let back = shell(60, Some(&noted(50, 900)));
        let first = resumer.look(std::iter::once(&back), true);
        assert!(matches!(first.as_slice(), [Step::Resume { .. }]), "{first:?}");
        // The core hasn't said the label changed yet, and the shell is still in front.
        assert_eq!(resumer.look(std::iter::once(&back), true), []);
        assert_eq!(resumer.tend(std::iter::once(&back), true), [], "and not again within the same few seconds");
    }

    #[test]
    fn a_shutdown_ending_claude_before_its_shell_keeps_the_session() {
        let mut resumer = Resumer { boot: Some(Some(1000)), ..Resumer::default() };
        // Claude is gone and the same shell is in front: at first that's a shutdown under way, not a quit.
        let after = shell(50, Some(&Noted { session: S.into(), pid: 50, at: seconds_now() }.label()));
        assert_eq!(resumer.look(std::iter::once(&after), true), []);
        // Claude coming back in time starts the wait over.
        resumer.look(std::iter::empty(), true);
        assert!(resumer.quit.is_empty());
        // Still without Claude once the wait is over: the person quit it.
        resumer.look(std::iter::once(&after), true);
        resumer.quit.insert("t1".into(), Instant::now() - QUIT);
        assert_eq!(resumer.look(std::iter::once(&after), true), [Step::Label { terminal: "t1".into(), value: None }]);
    }
}
