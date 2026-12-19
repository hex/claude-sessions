// ABOUTME: The rows cs -checkouts --porcelain prints (claims, abandoned takes, fenced operations and
// ABOUTME: requests cs has not settled), read through the real cs, and the picker's unresolved-operation refusal.

use std::fs;
use std::path::{Path, PathBuf};

/// What a row reports: the closed set of kinds lib/54-checkout-status.sh
/// prints.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    /// A live exclusive claim.
    Claim,
    /// A live fenced claim.
    Fenced,
    /// A fenced claim whose job is closed.
    Unreleased,
    /// A claim whose group or job folder is gone.
    Stale,
    /// A record cs cannot read.
    Broken,
    /// A fenced take that reserved its token and never took.
    Incomplete,
    /// An active operation a close parked.
    Unresolved,
    /// An active operation with no completion.
    Uncertain,
    /// An active operation the next take or commit replays.
    Completing,
    /// An interrupted recovery in an operation store.
    Recovering,
    /// A member's request accepted and not begun.
    Pending,
    /// A member's request begun with no receipt.
    Unsettled,
    /// A group operation begun with no receipt.
    GroupUncertain,
}

impl Kind {
    /// The word cs prints for the kind.
    pub fn word(self) -> &'static str {
        match self {
            Kind::Claim => "claim",
            Kind::Fenced => "fenced",
            Kind::Unreleased => "unreleased",
            Kind::Stale => "stale",
            Kind::Broken => "broken",
            Kind::Incomplete => "incomplete",
            Kind::Unresolved => "unresolved",
            Kind::Uncertain => "uncertain",
            Kind::Completing => "completing",
            Kind::Recovering => "recovering",
            Kind::Pending => "pending",
            Kind::Unsettled => "unsettled",
            Kind::GroupUncertain => "group-uncertain",
        }
    }

    fn from_word(word: &str) -> Option<Kind> {
        Some(match word {
            "claim" => Kind::Claim,
            "fenced" => Kind::Fenced,
            "unreleased" => Kind::Unreleased,
            "stale" => Kind::Stale,
            "broken" => Kind::Broken,
            "incomplete" => Kind::Incomplete,
            "unresolved" => Kind::Unresolved,
            "uncertain" => Kind::Uncertain,
            "completing" => Kind::Completing,
            "recovering" => Kind::Recovering,
            "pending" => Kind::Pending,
            "unsettled" => Kind::Unsettled,
            "group-uncertain" => Kind::GroupUncertain,
            _ => return None,
        })
    }
}

/// One row: the record cs read at `path`, the job and member it names,
/// and `next`, the sentence the verb that refuses for that state prints.
/// A field cs prints as `-` is `None`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Row {
    pub kind: Kind,
    pub group: Option<String>,
    pub job: Option<String>,
    pub member: Option<String>,
    pub id: Option<String>,
    pub path: PathBuf,
    pub next: Option<String>,
}

/// The rows of one read, and how many lines of it were no row.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Rows {
    pub rows: Vec<Row>,
    pub malformed: usize,
}

/// The rows in `stdout`, one per line, seven fields separated by \037. A
/// line with another field count, an unknown kind, an empty field or a path
/// of `-` is no row: it counts in `malformed`, never dropped silently.
/// Read as bytes, so a field that is not UTF-8 shows lossily and the line
/// still counts.
pub fn parse(stdout: &[u8]) -> Rows {
    let mut rows = Rows::default();
    let body = stdout.strip_suffix(b"\n").unwrap_or(stdout);
    if body.is_empty() {
        return rows;
    }
    for line in body.split(|&b| b == b'\n') {
        match parse_row(line) {
            Some(row) => rows.rows.push(row),
            None => rows.malformed += 1,
        }
    }
    rows
}

fn parse_row(line: &[u8]) -> Option<Row> {
    use std::os::unix::ffi::OsStrExt;
    let fields: Vec<&[u8]> = line.split(|&b| b == 0x1f).collect();
    let [kind, group, job, member, id, path, next] = <[&[u8]; 7]>::try_from(fields).ok()?;
    if [kind, group, job, member, id, path, next].iter().any(|field| field.is_empty()) || path == b"-" {
        return None;
    }
    let text = |field: &[u8]| (field != b"-").then(|| String::from_utf8_lossy(field).into_owned());
    Some(Row {
        kind: Kind::from_word(&String::from_utf8_lossy(kind))?,
        group: text(group),
        job: text(job),
        member: text(member),
        id: text(id),
        path: PathBuf::from(std::ffi::OsStr::from_bytes(path)),
        next: text(next),
    })
}

/// The rows cs prints for the sessions root `root`, read by running
/// `<cs> -checkouts --porcelain` with CS_SESSIONS_ROOT set to it, so the
/// picker and cs read one root. Runs nothing when the root holds neither
/// `.checkouts` nor `.groups/requests`: there is nothing to read. `Err` is
/// the first line cs printed on stderr when it exits non-zero, or why it
/// could not run.
pub fn load(cs: &str, root: &Path) -> Result<Rows, String> {
    let absent = |path: PathBuf| matches!(path.symlink_metadata(), Err(e) if e.kind() == std::io::ErrorKind::NotFound);
    if absent(root.join(".checkouts")) && absent(root.join(".groups/requests")) {
        return Ok(Rows::default());
    }
    let out = std::process::Command::new(cs)
        .args(["-checkouts", "--porcelain"])
        .env("CS_SESSIONS_ROOT", root)
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| format!("could not run {cs}: {e}"))?;
    if !out.status.success() {
        let stderr = String::from_utf8_lossy(&out.stderr);
        return Err(match stderr.lines().find(|line| !line.trim().is_empty()) {
            Some(line) => line.to_string(),
            None => format!("{cs} -checkouts exited with {}", out.status),
        });
    }
    Ok(parse(&out.stdout))
}

/// The rows that name session `name` as their member or their group.
pub fn naming<'a>(rows: &'a Rows, name: &'a str) -> impl Iterator<Item = &'a Row> + 'a {
    rows.rows
        .iter()
        .filter(move |row| row.member.as_deref() == Some(name) || row.group.as_deref() == Some(name))
}

/// Why `cs -rm`, granted anything, refuses to remove session `name`: an
/// active fenced operation a close parked as unresolved names it, as the
/// member its frozen claim names (an exact `member: <name>` line) or as the
/// group whose job it is; or cs cannot read the operations. Reads each store
/// as `_claim_active_operation` reads one that exists. Twin of
/// `_refuse_unresolved_operation` in lib/54-checkout-status.sh; the messages
/// are its.
pub fn unresolved_operation_refusal(root: &Path, name: &str) -> Option<String> {
    let unreadable = |path: &Path| {
        Some(format!(
            "cs -rm: cs cannot read the fenced operations ({}), so it cannot tell whether one is unresolved for {name}; nothing was removed",
            path.display()
        ))
    };
    let checkouts = root.join(".checkouts");
    let operations = checkouts.join(".operations");
    // As `[ -e ] || [ -L ]` reads it: a path cs cannot stat is absent.
    if operations.symlink_metadata().is_err() {
        return None;
    }
    if !listable(&operations) {
        return unreadable(&operations);
    }
    let Ok(mut stores) = fs::read_dir(&operations).and_then(|listing| listing.map(|entry| entry.map(|e| e.path())).collect::<Result<Vec<_>, _>>()) else {
        return unreadable(&operations);
    };
    stores.sort();
    for store in stores {
        if !store.file_name().and_then(|n| n.to_str()).is_some_and(crate::session::checkout_key_ok) {
            continue;
        }
        let op = match active_operation(&checkouts, &store) {
            Ok(Some(op)) => op,
            Ok(None) => continue,
            Err(()) => return unreadable(&store),
        };
        if !regular_file(&op.join("unresolved")) {
            continue;
        }
        let (Some(intent), Some(claim)) = (read_regular(&op.join("intent")), read_regular(&op.join("claim"))) else {
            return unreadable(&op);
        };
        let reference = String::from_utf8_lossy(intent.split(|&b| b == b'\n').nth(2).unwrap_or_default()).into_owned();
        let checkout = claim
            .split(|&b| b == b'\n')
            .filter_map(|line| line.strip_prefix(b"path: ".as_slice()))
            .map(|value| String::from_utf8_lossy(value).into_owned())
            .collect::<Vec<_>>()
            .join("\n");
        let checkout = checkout.trim_end_matches('\n');
        let Some((group, job)) = fenced_owner(&reference).filter(|_| !checkout.is_empty()) else {
            return unreadable(&op);
        };
        let member_line = format!("member: {name}");
        let names_member = claim.split(|&b| b == b'\n').any(|line| line == member_line.as_bytes());
        if names_member || group == name {
            let id = op.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            return Some(format!(
                "cs -rm: fenced operation {id} of job {group}/{job} remains unresolved in {checkout}; review HEAD there and run cs -commit-paths --job {group}/{job} --accept-head, then remove {name}"
            ));
        }
    }
    None
}

/// The active operation folder of the operation store `store`, which exists:
/// `Ok(None)` when the store is idle, `Err` when cs cannot read it. As
/// `_claim_active_operation` reads it: the claims root, the operations root
/// and the store are folders cs can list and search, and `active`, when there
/// is one, is a regular file holding exactly 32 hex digits and a newline
/// that name a folder cs can list and search.
fn active_operation(checkouts: &Path, store: &Path) -> Result<Option<PathBuf>, ()> {
    if !listable(checkouts) || !listable(&checkouts.join(".operations")) || !listable(store) {
        return Err(());
    }
    let active = store.join("active");
    match active.symlink_metadata() {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Ok(meta) if meta.is_file() => {}
        _ => return Err(()),
    }
    let bytes = fs::read(&active).map_err(|_| ())?;
    let id = bytes
        .strip_suffix(b"\n")
        .filter(|id| id.len() == 32 && id.iter().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(b)))
        .ok_or(())?;
    let op = store.join(String::from_utf8_lossy(id).as_ref());
    if !listable(&op) {
        return Err(());
    }
    Ok(Some(op))
}

/// The group and job of a fenced claim reference `<key>/fenced/<group>@<job>`, as
/// `_claim_ref_ok` (lib/54-checkouts.sh) accepts one: a checkout key, a session
/// name as `validate_session_name` allows it, and a job id.
fn fenced_owner(reference: &str) -> Option<(&str, &str)> {
    let (key, leaf) = reference.split_once("/fenced/")?;
    let (group, job) = leaf.split_once('@')?;
    let group_ok = !group.starts_with('.')
        && !group.starts_with('-')
        && !group.is_empty()
        && group.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'_' || b == b'-');
    (crate::session::checkout_key_ok(key) && group_ok && crate::session::job_id_ok(job)).then_some((group, job))
}

/// True when `path` is a folder, not a link, that can be listed and searched,
/// as `_claim_listable` tests one.
fn listable(path: &Path) -> bool {
    path.symlink_metadata().is_ok_and(|m| m.is_dir()) && fs::read_dir(path).is_ok() && path.join(".").symlink_metadata().is_ok()
}

/// True when `path` is a regular file, not a link, as `_claim_has` tests one.
fn regular_file(path: &Path) -> bool {
    path.symlink_metadata().is_ok_and(|m| m.is_file())
}

fn read_regular(path: &Path) -> Option<Vec<u8>> {
    regular_file(path).then(|| fs::read(path).ok()).flatten()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session::{self, RemoveGrants};
    use std::os::unix::fs::PermissionsExt;

    const INCOMPLETE_PAINT: &str = "fenced take of studio/paint is incomplete. Do not retry or re-send. If the attempt has stopped and the job is not taken, run cs -group job-close paint --as abandoned in studio. This closes the job. Create it again with cs -group job-new.";

    /// A scratch folder holding an empty sessions root and a home, named for
    /// the test and resolved through links, as the fixture resolves its root.
    fn scratch(tag: &str) -> PathBuf {
        let tmp = std::env::temp_dir().join(format!("cs-test-checkouts-{tag}-{}", std::process::id()));
        fs::remove_dir_all(&tmp).ok();
        fs::create_dir_all(tmp.join("root")).unwrap();
        fs::create_dir_all(tmp.join("home")).unwrap();
        tmp.canonicalize().unwrap()
    }

    /// The PATH every cs these tests run gets: stand-ins first for a bare
    /// `cs` (the installed one) and for `tmux` (the developer's server), then
    /// the system's tools.
    fn path_in(tmp: &Path) -> String {
        let shim = tmp.join("shim");
        fs::create_dir_all(&shim).unwrap();
        for (tool, body) in [("cs", "echo 'the cs stand-in refuses' >&2\nexit 97\n"), ("tmux", "exit 1\n")] {
            fs::write(shim.join(tool), format!("#!/bin/sh\n{body}")).unwrap();
            fs::set_permissions(shim.join(tool), fs::Permissions::from_mode(0o755)).unwrap();
        }
        format!("{}:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin", shim.display())
    }

    /// This checkout's bin/cs behind a stand-in that gives it the scratch
    /// home and PATH and no tmux, so a read runs the real reader against
    /// scratch state alone.
    fn cs_in(tmp: &Path) -> String {
        let cs = Path::new(env!("CARGO_MANIFEST_DIR")).join("../bin/cs").canonicalize().unwrap();
        let stand_in = tmp.join("cs");
        fs::write(
            &stand_in,
            format!(
                "#!/bin/sh\nunset TMUX TMUX_PANE CS_BIN\nHOME='{}' PATH='{}' exec '{}' \"$@\"\n",
                tmp.join("home").display(),
                path_in(tmp),
                cs.display()
            ),
        )
        .unwrap();
        fs::set_permissions(&stand_in, fs::Permissions::from_mode(0o755)).unwrap();
        stand_in.to_string_lossy().into_owned()
    }

    /// What tests/fixtures/checkout-status.sh built, read back from its files
    /// as tests/test_checkout_status.sh reads them.
    struct Built {
        root: PathBuf,
        game_claim: PathBuf,
        store: PathBuf,
        op: String,
        pending: String,
        group_op: String,
    }

    fn only_dir(dir: &Path, keep: impl Fn(&str) -> bool) -> String {
        let names: Vec<String> = fs::read_dir(dir)
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .filter(|name| keep(name))
            .collect();
        assert_eq!(names.len(), 1, "one entry of {} expected: {names:?}", dir.display());
        names[0].clone()
    }

    /// Builds the fixture under `tmp`'s root with `cs`, the cs whose close
    /// parks the operation.
    fn fixture(tmp: &Path, cs: &str) -> Built {
        let root = tmp.join("root");
        let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("../tests/fixtures/checkout-status.sh");
        let out = std::process::Command::new("bash")
            .arg(&script)
            .arg(&root)
            .arg(cs)
            .env("HOME", tmp.join("home"))
            .env("PATH", path_in(tmp))
            .env_remove("TMUX")
            .env_remove("TMUX_PANE")
            .env_remove("CS_BIN")
            .stdin(std::process::Stdio::null())
            .output()
            .unwrap();
        assert!(out.status.success(), "the fixture failed: {}", String::from_utf8_lossy(&out.stderr));
        let checkouts = root.join(".checkouts");
        let game_key = only_dir(&checkouts, |name| checkouts.join(name).join("fenced/studio@paint").is_dir());
        let store = checkouts.join(".operations").join(only_dir(&checkouts.join(".operations"), |_| true));
        let op = fs::read_to_string(store.join("active")).unwrap().trim_end().to_string();
        let bound = fs::read_to_string(store.join(&op).join("request-id")).unwrap().trim_end().to_string();
        let pending = only_dir(&store.join("requests"), |name| name != bound);
        let group_op = only_dir(&root.join(".groups/requests/studio"), |_| true);
        Built { game_claim: checkouts.join(game_key).join("fenced/studio@paint"), root, store, op, pending, group_op }
    }

    fn some(value: &str) -> Option<String> {
        Some(value.to_string())
    }

    /// The five rows of tests/test_checkout_status.sh's _fixture_rows, from
    /// the same literals.
    fn fixture_rows(b: &Built) -> Vec<Row> {
        let (op, pending, group_op) = (&b.op, &b.pending, &b.group_op);
        let art = b.root.join("art");
        vec![
            Row { kind: Kind::Fenced, group: some("studio"), job: some("paint"), member: some("game"), id: None, path: b.game_claim.clone(), next: None },
            Row {
                kind: Kind::Incomplete,
                group: some("studio"),
                job: some("paint"),
                member: some("game"),
                id: None,
                path: b.root.join(".checkouts/.takers/game"),
                next: some(INCOMPLETE_PAINT),
            },
            Row {
                kind: Kind::Unresolved,
                group: some("studio"),
                job: some("sound"),
                member: some("art"),
                id: some(op),
                path: b.store.join(op),
                next: Some(format!(
                    "Fenced operation {op} remains unresolved. Before the next take on art, review HEAD in {} and run cs -commit-paths --job studio/sound --accept-head.",
                    art.display()
                )),
            },
            Row {
                kind: Kind::Pending,
                group: None,
                job: None,
                member: None,
                id: some(pending),
                path: b.store.join("requests").join(pending),
                next: Some(format!(
                    "the member's cs -request-resume runs it again; cs -request-status {pending} prints its receipt once one exists"
                )),
            },
            Row {
                kind: Kind::GroupUncertain,
                group: some("studio"),
                job: None,
                member: None,
                id: some(group_op),
                path: b.root.join(".groups/requests/studio").join(group_op),
                next: Some(format!("uncertain operation {group_op} requires review; type: !cs -group reconcile {group_op}")),
            },
        ]
    }

    // R1: the picker reads through the real cs the rows cs -checkouts
    // prints for the fixture.
    #[test]
    fn load_reads_the_rows_cs_prints() {
        let tmp = scratch("load");
        let cs = cs_in(&tmp);
        let built = fixture(&tmp, &cs);
        assert_eq!(load(&cs, &built.root), Ok(Rows { rows: fixture_rows(&built), malformed: 0 }));
        fs::remove_dir_all(&tmp).ok();
    }

    // R2: the picker's delete refuses what cs -rm refuses, with its messages:
    // the member an unresolved operation names, the member a live claim
    // names, and the group whose job the operation is, before the group's
    // open jobs.
    #[test]
    fn remove_refuses_what_an_unresolved_operation_names() {
        let tmp = scratch("remove");
        let cs = cs_in(&tmp);
        let built = fixture(&tmp, &cs);
        let root = &built.root;
        let grants = RemoveGrants { past_live_lock: true, unowned_files: true };
        let refusal = |name: &str| {
            format!(
                "cs -rm: fenced operation {} of job studio/sound remains unresolved in {}; review HEAD there and run cs -commit-paths --job studio/sound --accept-head, then remove {name}",
                built.op,
                root.join("art").display()
            )
        };
        let art = session::remove_session_path(root, "art", &root.join("art"), grants);
        assert_eq!(art.map_err(|e| e.to_string()), Err(refusal("art")));
        assert!(root.join("art/.git").is_dir(), "art's checkout stays");
        let game = session::remove_session_path(root, "game", &root.join("game"), grants);
        assert_eq!(
            game.map_err(|e| e.to_string()),
            Err(format!(
                "cs -rm: job studio/paint holds game's checkout (claim {}); close it with /job close paint in studio, then remove game",
                built.game_claim.display()
            ))
        );
        let studio = session::remove_session_path(root, "studio", &root.join("studio"), grants);
        assert_eq!(studio.map_err(|e| e.to_string()), Err(refusal("studio")));
        assert!(root.join("studio/.cs/local/jobs/paint/job").is_file(), "studio's job record stays");
        fs::remove_dir_all(&tmp).ok();
    }

    // R3: a line that is no row is counted, never dropped silently.
    #[test]
    fn parse_counts_the_lines_that_are_no_row() {
        let line = |fields: &[&str]| fields.join("\u{1f}");
        let stdout = format!(
            "{}\n{}\n{}\n",
            line(&["fenced", "studio", "paint", "game", "-", "/sessions/.checkouts/1-2/fenced/studio@paint", "-"]),
            line(&["claimed", "studio", "paint", "game", "-", "/sessions/.checkouts/1-2", "-"]),
            line(&["claim", "studio", "paint", "game", "-", "/sessions/.checkouts/1-2"]),
        );
        assert_eq!(
            parse(stdout.as_bytes()),
            Rows {
                rows: vec![Row {
                    kind: Kind::Fenced,
                    group: some("studio"),
                    job: some("paint"),
                    member: some("game"),
                    id: None,
                    path: PathBuf::from("/sessions/.checkouts/1-2/fenced/studio@paint"),
                    next: None,
                }],
                malformed: 2,
            }
        );
    }

    // R4: a root with neither .checkouts nor .groups/requests costs no fork;
    // either one makes the picker run cs.
    #[test]
    fn load_forks_only_when_the_root_holds_records() {
        let tmp = scratch("nofork");
        let root = tmp.join("root");
        assert_eq!(load("/nonexistent/cs", &root), Ok(Rows::default()));
        let missing = Err("could not run /nonexistent/cs: No such file or directory (os error 2)".to_string());
        fs::create_dir(root.join(".checkouts")).unwrap();
        assert_eq!(load("/nonexistent/cs", &root), missing);
        fs::remove_dir(root.join(".checkouts")).unwrap();
        fs::create_dir_all(root.join(".groups/requests")).unwrap();
        assert_eq!(load("/nonexistent/cs", &root), missing);
        fs::remove_dir_all(&tmp).ok();
    }

    // R5: an adopted subfolder session, reached through its sessions-root
    // link, names the checkout it lives in; a plain session inside a
    // repository does not.
    #[test]
    fn preview_names_the_checkout_of_an_adopted_subfolder() {
        let tmp = scratch("subfolder");
        let top = tmp.join("top");
        fs::create_dir_all(top.join(".git")).unwrap();
        for (name, state) in [("art", "git_bookkeeping: exclude\n"), ("paint", "cs_mode: tracked\n")] {
            fs::create_dir_all(top.join(name).join(".cs/local")).unwrap();
            fs::write(top.join(name).join(".cs/local/state"), state).unwrap();
            std::os::unix::fs::symlink(top.join(name), tmp.join("root").join(name)).unwrap();
        }
        assert_eq!(session::load_preview(&tmp.join("root/art")).subfolder_of, Some(top.clone()));
        assert_eq!(session::load_preview(&tmp.join("root/paint")).subfolder_of, None);
        fs::remove_dir_all(&tmp).ok();
    }
}
