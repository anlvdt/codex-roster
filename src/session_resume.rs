//! Codex working-session pointers for Auto-resume after account switch.
//!
//! Three modes:
//! 1. **Per-account history** (`capture_for_account` / `hint_for_account`) — last
//!    workspace remembered for a roster row (manual activate).
//! 2. **Continue-exhausted / switch-interrupted thread** (`capture_pending_continue` /
//!    `take_pending_continue_hint`) — when auto-switch fires, freeze threads that
//!    still need continue: usage-limit errors, Desktop `turn_aborted` with
//!    reason `interrupted` (quit mid-turn), and — at pre-quit capture only —
//!    in-flight `task_started` turns we are about to kill. Reopen them after
//!    the new account is live. Session history lives under shared `~/.codex`
//!    (auth.json is what switches); new turns burn the replacement account's quota.
//! 3. **Same-account quota recovery / launch probe** (`hint_for_interrupted_sessions`)
//!    — after a banked reset is redeemed, any in-place quota recovery, or Roster
//!    app restart with Auto-resume ON, reopen and continue threads that still
//!    need continue without switching accounts.
//!
//! Restore never exchanges refresh tokens.
//!
//! ## Lock ordering
//!
//! Index mutations acquire a dedicated cross-process `session-resume.lock`
//! (`fs2` advisory flock) for the whole read-modify-write of
//! `session-resume.json`. This lock is **not** `OperationLock`: activate /
//! auto-switch callers already hold `AuthLock` → `OperationLock`, and
//! re-entering `OperationLock` would deadlock.
//!
//! When a caller needs all three, the order is:
//! `AuthLock` → `OperationLock` → `session-resume.lock`.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use anyhow::{Context, Result, anyhow};
use fs2::FileExt;
use rusqlite::{Connection, OpenFlags};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use time::{Date, OffsetDateTime, UtcOffset, format_description::well_known::Rfc3339};
use uuid::Uuid;

use crate::file_store::replace_file_with_recovery;
use crate::model::SessionResumeHint;

const INDEX_FILE: &str = "session-resume.json";
const LOCK_FILE: &str = "session-resume.lock";
const LOOKBACK_DAYS: i64 = 14;
const MAX_META_LINES: usize = 8;
const MAX_META_BYTES: u64 = 256 * 1024;
/// Tolerate small clock skew between activate timestamp and rollout mtime.
const ACTIVATED_GRACE: Duration = Duration::from_secs(5);
/// Usage-limit / abort interrupts: must cover OpenAI’s ~5-hour quota window
/// plus banked-reset redeem and Desktop relaunch slack. 45m was too short —
/// natural 5H resets (and slow redeem after failed deep-links) left threads
/// still needing continue while discovery returned `missing`. 6h keeps
/// same-day recovery; yesterday’s abandoned interrupts stay excluded.
const USAGE_LIMIT_RESUME_WINDOW: Duration = Duration::from_secs(6 * 60 * 60);
/// Bound per-rollout reads on the hot `status` path (was 512 KiB + full file).
const ROLLOUT_TAIL_BYTES: u64 = 128 * 1024;
/// Cap extended scans when the tail has no lifecycle event.
const ROLLOUT_MAX_SCAN_BYTES: u64 = 1024 * 1024;
const DISCOVERY_SQL_LIMIT: i64 = 50;
const INDEX_LOCK_TIMEOUT: Duration = Duration::from_secs(30);
const INDEX_LOCK_RETRY: Duration = Duration::from_millis(50);

static ROLLOUT_STATE_CACHE: OnceLock<Mutex<HashMap<RolloutCacheKey, Option<ContinuationState>>>> =
    OnceLock::new();
static LAST_WARNINGS: OnceLock<Mutex<Vec<String>>> = OnceLock::new();
static ROLLOUT_BYTES_READ: AtomicU64 = AtomicU64::new(0);
static ROLLOUT_CACHE_HITS: AtomicU64 = AtomicU64::new(0);

#[derive(Clone, Debug, Hash, PartialEq, Eq)]
struct RolloutCacheKey {
    path: PathBuf,
    len: u64,
    modified: SystemTime,
}

/// Drain structured warnings from the most recent resume/discovery work on
/// this thread's call stack (best-effort process-wide buffer). Callers can
/// surface these without inventing session state.
pub fn take_last_warnings() -> Vec<String> {
    LAST_WARNINGS
        .get_or_init(|| Mutex::new(Vec::new()))
        .lock()
        .map(|mut guard| std::mem::take(&mut *guard))
        .unwrap_or_default()
}

fn push_warning(message: impl Into<String>) {
    if let Ok(mut guard) = LAST_WARNINGS.get_or_init(|| Mutex::new(Vec::new())).lock() {
        let message = message.into();
        if !guard.iter().any(|existing| existing == &message) {
            guard.push(message);
        }
    }
}

fn clear_warnings() {
    if let Ok(mut guard) = LAST_WARNINGS.get_or_init(|| Mutex::new(Vec::new())).lock() {
        guard.clear();
    }
}

#[cfg(test)]
fn rollout_bytes_read() -> u64 {
    ROLLOUT_BYTES_READ.load(Ordering::Relaxed)
}

#[cfg(test)]
fn reset_rollout_read_counters() {
    ROLLOUT_BYTES_READ.store(0, Ordering::Relaxed);
    ROLLOUT_CACHE_HITS.store(0, Ordering::Relaxed);
}

#[cfg(test)]
fn rollout_cache_hits() -> u64 {
    ROLLOUT_CACHE_HITS.load(Ordering::Relaxed)
}

/// Cross-process lease for `session-resume.json` read-modify-write.
struct SessionResumeLock(File);

impl SessionResumeLock {
    fn acquire(app_data_dir: &Path) -> Result<Self> {
        fs::create_dir_all(app_data_dir)
            .with_context(|| format!("failed to create {}", app_data_dir.display()))?;
        let path = app_data_dir.join(LOCK_FILE);
        let file = OpenOptions::new()
            .create(true)
            .read(true)
            .write(true)
            .truncate(false)
            .open(&path)
            .with_context(|| format!("failed to open {}", path.display()))?;
        let deadline = Instant::now() + INDEX_LOCK_TIMEOUT;
        loop {
            match file.try_lock_exclusive() {
                Ok(()) => return Ok(Self(file)),
                Err(error) if is_lock_contention(&error) && Instant::now() < deadline => {
                    thread::sleep(INDEX_LOCK_RETRY);
                }
                Err(error) if is_lock_contention(&error) => {
                    return Err(anyhow!(
                        "timed out waiting for session-resume lock at {}",
                        path.display()
                    ));
                }
                Err(error) => {
                    return Err(anyhow!(
                        "failed to acquire session-resume lock at {}: {error}",
                        path.display()
                    ));
                }
            }
        }
    }
}

impl Drop for SessionResumeLock {
    fn drop(&mut self) {
        let _ = self.0.unlock();
    }
}

fn is_lock_contention(error: &io::Error) -> bool {
    matches!(
        error.kind(),
        io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut | io::ErrorKind::Interrupted
    ) || error.raw_os_error() == Some(35)
        || error.raw_os_error() == Some(11)
        || error.raw_os_error() == Some(16)
        || error.raw_os_error() == Some(33)
}

fn with_index_mut<T>(
    app_data_dir: &Path,
    f: impl FnOnce(&mut SessionResumeIndex) -> Result<T>,
) -> Result<T> {
    let _lock = SessionResumeLock::acquire(app_data_dir)?;
    let mut index = load_index(app_data_dir)?;
    let value = f(&mut index)?;
    save_index(app_data_dir, &index)?;
    Ok(value)
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct SessionResumePointer {
    pub account_id: Uuid,
    pub session_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    pub rollout_path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub originator: Option<String>,
    pub captured_at: OffsetDateTime,
}

/// Thread that hit usage limits and should continue on the next account.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct PendingContinueThread {
    pub session_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rollout_path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from_account_id: Option<Uuid>,
    /// e.g. `auto_switch_exhausted`
    pub reason: String,
    pub captured_at: OffsetDateTime,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq, Eq)]
struct SessionResumeIndex {
    #[serde(default)]
    accounts: HashMap<Uuid, SessionResumePointer>,
    /// When this roster account last became live. Used so capture does not
    /// attribute another account's newer shared `~/.codex/sessions` rollout
    /// to an idle account on switch-away.
    #[serde(default)]
    activated_at: HashMap<Uuid, OffsetDateTime>,
    /// One-shot continue target for auto-switch after usage-limit exhaustion.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pending_continue: Option<PendingContinueThread>,
    /// Batch snapshot; Some(empty) deliberately means no interrupted work.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pending_continues: Option<Vec<PendingContinueThread>>,
}

#[derive(Clone, Debug)]
struct DiscoveredSession {
    session_id: String,
    cwd: Option<String>,
    rollout_path: PathBuf,
    originator: Option<String>,
    modified: SystemTime,
}

/// Record that `account_id` is now the live Codex account (after successful activate).
pub fn mark_activated(app_data_dir: &Path, account_id: Uuid) -> Result<()> {
    clear_warnings();
    with_index_mut(app_data_dir, |index| {
        index
            .activated_at
            .insert(account_id, OffsetDateTime::now_utc());
        Ok(())
    })
}

pub fn capture_for_account(app_data_dir: &Path, codex_root: &Path, account_id: Uuid) -> Result<()> {
    clear_warnings();
    let Some(discovered) = discover_active_user_session(codex_root)? else {
        return Ok(());
    };
    with_index_mut(app_data_dir, |index| {
        if let Some(activated) = index.activated_at.get(&account_id).copied() {
            let floor = offset_to_system(activated)
                .checked_sub(ACTIVATED_GRACE)
                .unwrap_or(SystemTime::UNIX_EPOCH);
            if discovered.modified < floor {
                // Latest rollout predates this account's live tenure — keep any
                // prior pointer rather than stealing another account's session.
                return Ok(());
            }
        }
        let pointer = SessionResumePointer {
            account_id,
            session_id: discovered.session_id.clone(),
            cwd: discovered.cwd.clone(),
            rollout_path: discovered.rollout_path.display().to_string(),
            originator: discovered.originator.clone(),
            captured_at: OffsetDateTime::now_utc(),
        };
        index.accounts.insert(account_id, pointer);
        Ok(())
    })
}

/// How long a pre-quit continue snapshot stays authoritative for apply.
/// Long enough to cover Desktop quit + auth swap; short enough that a failed
/// switch cannot pin yesterday's interrupts forever.
const FRESH_PENDING_CONTINUE: Duration = Duration::from_secs(10 * 60);

/// True when a non-empty continue snapshot was frozen recently (typically by a
/// pre-Desktop-quit capture). Apply must not overwrite that with a weaker
/// post-quit scan that often returns `missing` after OWL cold hydrate.
pub fn has_fresh_nonempty_pending_continues(app_data_dir: &Path) -> Result<bool> {
    let _lock = SessionResumeLock::acquire(app_data_dir)?;
    let index = load_index(app_data_dir)?;
    Ok(pending_continues_are_fresh_nonempty(
        &index,
        OffsetDateTime::now_utc(),
    ))
}

fn pending_continues_are_fresh_nonempty(index: &SessionResumeIndex, now: OffsetDateTime) -> bool {
    let Some(pending) = index.pending_continues.as_ref() else {
        return false;
    };
    if pending.is_empty() {
        return false;
    }
    let floor = now - time::Duration::seconds(FRESH_PENDING_CONTINUE.as_secs() as i64);
    pending.iter().any(|thread| thread.captured_at >= floor)
}

/// Freeze threads that still need continue so auto-switch can reopen them on
/// the replacement account (same session id under shared `~/.codex`).
///
/// Includes usage-limit interrupts, Desktop `turn_aborted`/`interrupted`, and
/// in-flight `task_started` turns (call before quitting Desktop).
pub fn capture_pending_continue(
    app_data_dir: &Path,
    codex_root: &Path,
    from_account_id: Uuid,
) -> Result<()> {
    clear_warnings();
    let sessions = discover_interrupted_sessions_with(codex_root, DiscoverMode::CaptureForSwitch)?;
    let mut seen = HashSet::new();
    let pending: Vec<PendingContinueThread> = sessions
        .into_iter()
        .filter(|session| seen.insert(session.session_id.clone()))
        .map(|session| PendingContinueThread {
            session_id: session.session_id,
            cwd: session.cwd,
            rollout_path: Some(session.rollout_path.display().to_string()),
            from_account_id: Some(from_account_id),
            reason: "auto_switch_exhausted".to_owned(),
            captured_at: OffsetDateTime::now_utc(),
        })
        .collect();
    with_index_mut(app_data_dir, |index| {
        index.pending_continue = None;
        index.pending_continues = Some(pending);
        Ok(())
    })
}

/// Consume the entire snapshot once, including an explicitly empty snapshot.
///
/// When `enabled` is false the queue is **not** consumed — disabling Auto-resume
/// mid-switch must not drop work that should run after the toggle is turned back on.
pub fn take_pending_continue_hint(
    app_data_dir: &Path,
    enabled: bool,
) -> Result<Option<SessionResumeHint>> {
    clear_warnings();
    if !enabled {
        let _lock = SessionResumeLock::acquire(app_data_dir)?;
        let index = load_index(app_data_dir)?;
        if index.pending_continues.is_some() || index.pending_continue.is_some() {
            push_warning(
                "auto-resume disabled; preserved pending continue queue without consuming it",
            );
        }
        return Ok(None);
    }
    let pending = with_index_mut(app_data_dir, |index| {
        let pending = index
            .pending_continues
            .take()
            .or_else(|| index.pending_continue.take().map(|thread| vec![thread]));
        index.pending_continue = None;
        Ok(pending)
    })?;
    let Some(pending) = pending else {
        return Ok(None);
    };
    Ok(Some(hint_from_pending_threads(true, pending)))
}

/// Discover interrupted / quota-blocked threads live (no pending-index write).
/// Used after same-account quota recovery (e.g. banked-reset redeem).
pub fn hint_for_interrupted_sessions(
    codex_root: &Path,
    enabled: bool,
    from_account_id: Option<Uuid>,
) -> Result<SessionResumeHint> {
    if !enabled {
        return Ok(hint_from_parts(false, None, None, None, None));
    }
    let sessions = discover_interrupted_sessions(codex_root)?;
    let pending = sessions
        .into_iter()
        .map(|session| PendingContinueThread {
            session_id: session.session_id,
            cwd: session.cwd,
            rollout_path: Some(session.rollout_path.display().to_string()),
            from_account_id,
            reason: "quota_recovered".to_owned(),
            captured_at: OffsetDateTime::now_utc(),
        })
        .collect();
    Ok(hint_from_pending_threads(true, pending))
}

fn hint_from_pending_threads(
    enabled: bool,
    pending: Vec<PendingContinueThread>,
) -> SessionResumeHint {
    let mut seen = HashSet::new();
    let mut hints = pending
        .into_iter()
        .filter(|thread| {
            !thread.session_id.trim().is_empty() && seen.insert(thread.session_id.clone())
        })
        .map(|thread| {
            hint_from_parts(
                enabled,
                thread.from_account_id,
                Some(thread.session_id),
                thread.cwd,
                thread.rollout_path,
            )
        });
    let mut first = hints
        .next()
        .unwrap_or_else(|| hint_from_parts(enabled, None, None, None, None));
    first.additional_sessions = hints.collect();
    first
}

pub fn hint_for_account(
    app_data_dir: &Path,
    account_id: Uuid,
    enabled: bool,
) -> Result<SessionResumeHint> {
    if !enabled {
        return Ok(SessionResumeHint {
            additional_sessions: Vec::new(),
            enabled: false,
            account_id: Some(account_id),
            session_id: None,
            cwd: None,
            rollout_path: None,
            status: "disabled".to_owned(),
        });
    }
    let index = load_index(app_data_dir)?;
    let Some(pointer) = index.accounts.get(&account_id) else {
        return Ok(SessionResumeHint {
            additional_sessions: Vec::new(),
            enabled: true,
            account_id: Some(account_id),
            session_id: None,
            cwd: None,
            rollout_path: None,
            status: "missing".to_owned(),
        });
    };
    if pointer.session_id.trim().is_empty() {
        return Ok(SessionResumeHint {
            additional_sessions: Vec::new(),
            enabled: true,
            account_id: Some(account_id),
            session_id: None,
            cwd: None,
            rollout_path: None,
            status: "missing".to_owned(),
        });
    }
    Ok(hint_from_parts(
        true,
        Some(account_id),
        Some(pointer.session_id.clone()),
        pointer.cwd.clone(),
        Some(pointer.rollout_path.clone()),
    ))
}

fn hint_from_parts(
    enabled: bool,
    account_id: Option<Uuid>,
    session_id: Option<String>,
    cwd: Option<String>,
    rollout_path: Option<String>,
) -> SessionResumeHint {
    let Some(session_id) = session_id.filter(|id| !id.trim().is_empty()) else {
        return SessionResumeHint {
            additional_sessions: Vec::new(),
            enabled,
            account_id,
            session_id: None,
            cwd: None,
            rollout_path: None,
            status: if enabled {
                "missing".to_owned()
            } else {
                "disabled".to_owned()
            },
        };
    };
    // Missing rollout_path must not report `ready` (audit P3): only session_id
    // is not enough evidence for a Desktop deep-link path.
    let rollout_exists = rollout_path
        .as_ref()
        .map(|path| Path::new(path).is_file())
        .unwrap_or(false);
    let cwd_ok = cwd
        .as_ref()
        .map(|cwd| Path::new(cwd).is_dir())
        .unwrap_or(false);
    let status = if rollout_path.is_none() {
        "ready_cli"
    } else if !rollout_exists {
        "rollout_gone"
    } else if cwd.is_some() && !cwd_ok {
        // Still openable via thread id — Desktop resume does not need cwd.
        "ready_cli"
    } else if cwd_ok || rollout_exists {
        "ready"
    } else {
        "ready_cli"
    };
    SessionResumeHint {
        additional_sessions: Vec::new(),
        enabled,
        account_id,
        session_id: Some(session_id),
        cwd,
        rollout_path,
        status: status.to_owned(),
    }
}

fn load_index(app_data_dir: &Path) -> Result<SessionResumeIndex> {
    let path = index_path(app_data_dir);
    match fs::read(&path) {
        Ok(bytes) => Ok(serde_json::from_slice(&bytes).unwrap_or_default()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            Ok(SessionResumeIndex::default())
        }
        Err(error) => Err(error).with_context(|| format!("failed to read {}", path.display())),
    }
}

fn save_index(app_data_dir: &Path, index: &SessionResumeIndex) -> Result<()> {
    fs::create_dir_all(app_data_dir)
        .with_context(|| format!("failed to create {}", app_data_dir.display()))?;
    let path = index_path(app_data_dir);
    let bytes =
        serde_json::to_vec_pretty(index).context("failed to encode session resume index")?;
    replace_file_with_recovery(&path, Some(&bytes), |temp_path| {
        fs::write(temp_path, &bytes)
            .with_context(|| format!("failed to write {}", temp_path.display()))
    })?;
    Ok(())
}

fn index_path(app_data_dir: &Path) -> PathBuf {
    app_data_dir.join(INDEX_FILE)
}

fn offset_to_system(ts: OffsetDateTime) -> SystemTime {
    let secs = ts.unix_timestamp();
    if secs >= 0 {
        SystemTime::UNIX_EPOCH
            + Duration::from_secs(secs as u64)
            + Duration::from_nanos(u64::from(ts.nanosecond()))
    } else {
        SystemTime::UNIX_EPOCH
    }
}

/// How discovery decides a rollout still needs continue.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum DiscoverMode {
    /// Same-account recovery / live probe: usage-limit or Desktop
    /// `turn_aborted`/`interrupted`. Never treat a bare in-flight
    /// `task_started` as needing continue (turn is still running).
    LiveRecovery,
    /// Pre-quit / apply capture for account switch: also include in-flight
    /// `task_started` turns that Desktop quit is about to abort.
    CaptureForSwitch,
}

/// Discover all recently interrupted user threads, never just the most recent row.
/// Reading only the tail bounds memory for long conversations. Unknown states
/// are excluded instead of accidentally restarting completed work.
///
/// Live recovery requires an explicit usage-limit or switch-interrupt event
/// within [`USAGE_LIMIT_RESUME_WINDOW`]. Capture-for-switch also freezes
/// in-flight `task_started` turns.
fn discover_interrupted_sessions(codex_root: &Path) -> Result<Vec<DiscoveredSession>> {
    discover_interrupted_sessions_with(codex_root, DiscoverMode::LiveRecovery)
}

fn discover_interrupted_sessions_with(
    codex_root: &Path,
    mode: DiscoverMode,
) -> Result<Vec<DiscoveredSession>> {
    let now_odt = OffsetDateTime::now_utc();
    let local_offset = UtcOffset::current_local_offset().unwrap_or(UtcOffset::UTC);
    discover_interrupted_sessions_at(codex_root, SystemTime::now(), now_odt, local_offset, mode)
}

fn discover_interrupted_sessions_at(
    codex_root: &Path,
    now: SystemTime,
    now_odt: OffsetDateTime,
    local_offset: UtcOffset,
    mode: DiscoverMode,
) -> Result<Vec<DiscoveredSession>> {
    let mut candidates = Vec::new();
    let mut db_available = false;
    let db_path = codex_root.join("state_5.sqlite");
    let floor_ms = {
        let now_ms = now_odt.unix_timestamp() * 1000;
        let window_ms = USAGE_LIMIT_RESUME_WINDOW.as_millis() as i64;
        now_ms.saturating_sub(window_ms)
    };
    if db_path.is_file() {
        match Connection::open_with_flags(&db_path, OpenFlags::SQLITE_OPEN_READ_ONLY) {
            Ok(conn) => {
                match conn.prepare(
                    "SELECT rollout_path FROM threads
                     WHERE COALESCE(archived, 0) = 0
                       AND COALESCE(thread_source, 'user') = 'user'
                       AND COALESCE(recency_at_ms, updated_at_ms, 0) >= ?1
                     ORDER BY COALESCE(recency_at_ms, updated_at_ms, 0) DESC
                     LIMIT ?2",
                ) {
                    Ok(mut stmt) => match stmt
                        .query_map(rusqlite::params![floor_ms, DISCOVERY_SQL_LIMIT], |row| {
                            row.get::<_, Option<String>>(0)
                        }) {
                        Ok(rows) => {
                            db_available = true;
                            candidates.extend(rows.flatten().flatten().map(PathBuf::from));
                        }
                        Err(error) => {
                            push_warning(format!(
                                "state_5.sqlite threads query failed; falling back to session dirs: {error}"
                            ));
                        }
                    },
                    Err(error) => {
                        push_warning(format!(
                            "state_5.sqlite schema unexpected; falling back to session dirs: {error}"
                        ));
                    }
                }
            }
            Err(error) => {
                push_warning(format!(
                    "state_5.sqlite unreadable; falling back to session dirs: {error}"
                ));
            }
        }
    }
    if !db_available {
        for dir in session_day_dirs(codex_root, now_odt, local_offset, 1) {
            if let Ok(entries) = fs::read_dir(dir) {
                candidates.extend(
                    entries
                        .flatten()
                        .map(|entry| entry.path())
                        .filter(|path| path.extension().is_some_and(|ext| ext == "jsonl")),
                );
            }
        }
    }
    let usage_limit_floor = now
        .checked_sub(USAGE_LIMIT_RESUME_WINDOW)
        .unwrap_or(SystemTime::UNIX_EPOCH);
    let mut sessions = Vec::new();
    for path in candidates {
        let Ok(modified) = fs::metadata(&path).and_then(|meta| meta.modified()) else {
            continue;
        };
        match rollout_continuation_state(&path) {
            Ok(Some(state)) => {
                let eligible = (state.needs_continue && state.from_interrupt_event)
                    || (mode == DiscoverMode::CaptureForSwitch && state.in_flight);
                if !eligible {
                    continue;
                }
                // Fresh writes must not revive an old usage-limit error.
                let interrupt_at = state.event_at.unwrap_or(modified);
                if interrupt_at < usage_limit_floor {
                    continue;
                }
                match parse_user_session_meta(&path, modified) {
                    Ok(Some(mut session)) => {
                        session.modified = interrupt_at;
                        sessions.push(session);
                    }
                    Ok(None) => {}
                    Err(error) => {
                        push_warning(format!(
                            "failed to parse session meta {}: {error}",
                            path.display()
                        ));
                    }
                }
            }
            Ok(None) => {}
            Err(error) => {
                push_warning(format!(
                    "failed to read rollout {}: {error}",
                    path.display()
                ));
            }
        }
    }
    sessions.sort_by(|a, b| {
        b.modified
            .cmp(&a.modified)
            .then_with(|| a.session_id.cmp(&b.session_id))
    });
    let mut seen = HashSet::new();
    sessions.retain(|session| seen.insert(session.session_id.clone()));
    Ok(sessions)
}

/// Session day dirs covering local date ±N and UTC date ±N (Codex uses local).
fn session_day_dirs(
    codex_root: &Path,
    now_odt: OffsetDateTime,
    local_offset: UtcOffset,
    day_radius: i64,
) -> Vec<PathBuf> {
    let mut dates: Vec<Date> = Vec::new();
    let mut seen = HashSet::new();
    let utc_date = now_odt.date();
    let local_date = now_odt.to_offset(local_offset).date();
    for base in [local_date, utc_date] {
        for offset in -day_radius..=day_radius {
            let Some(date) = base.checked_add(time::Duration::days(offset)) else {
                continue;
            };
            if seen.insert(date) {
                dates.push(date);
            }
        }
    }
    dates
        .into_iter()
        .map(|date| {
            codex_root
                .join("sessions")
                .join(format!("{:04}", date.year()))
                .join(format!("{:02}", date.month() as u8))
                .join(format!("{:02}", date.day()))
        })
        .collect()
}

#[derive(Clone, Copy, Debug)]
struct ContinuationState {
    needs_continue: bool,
    /// True when the deciding event was usage-limit / switch-interrupt abort
    /// (not bare task_started).
    from_interrupt_event: bool,
    /// Last decisive event is an open `task_started` (turn still running).
    in_flight: bool,
    event_at: Option<SystemTime>,
}

#[cfg(test)]
fn rollout_needs_continue(path: &Path) -> Result<bool> {
    Ok(rollout_continuation_state(path)?
        .map(|state| state.needs_continue)
        .unwrap_or(false))
}

fn rollout_continuation_state(path: &Path) -> Result<Option<ContinuationState>> {
    let metadata = fs::metadata(path)?;
    let size = metadata.len();
    let cache_key = metadata.modified().ok().map(|modified| RolloutCacheKey {
        path: path.to_path_buf(),
        len: size,
        modified,
    });
    if let Some(key) = cache_key.as_ref()
        && let Some(cached) = rollout_cache_get(key)
    {
        ROLLOUT_CACHE_HITS.fetch_add(1, Ordering::Relaxed);
        return Ok(cached);
    }

    let mut file = File::open(path)?;
    let tail_start = size.saturating_sub(ROLLOUT_TAIL_BYTES);
    let mut state = read_rollout_state_window(&mut file, tail_start)?;
    if state.is_none() && tail_start > 0 {
        // A long turn can start before the tail. Widen once, still bounded:
        // never stream the whole rollout on the hot `status` path (audit P1).
        let extended_start = size.saturating_sub(ROLLOUT_MAX_SCAN_BYTES);
        if extended_start < tail_start {
            state = read_rollout_state_window(&mut file, extended_start)?;
        }
    }
    if let Some(key) = cache_key {
        rollout_cache_put(key, state);
    }
    Ok(state)
}

/// Read from `start` to EOF (the caller chooses the bounded window), skip a
/// partial first line when starting mid-file, and return the newest lifecycle
/// state found. Counts bytes read so tests can prove the bound holds.
fn read_rollout_state_window(file: &mut File, start: u64) -> Result<Option<ContinuationState>> {
    file.seek(SeekFrom::Start(start))?;
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes)?;
    ROLLOUT_BYTES_READ.fetch_add(bytes.len() as u64, Ordering::Relaxed);
    let text = String::from_utf8_lossy(&bytes);
    let mut state = None;
    for (index, line) in text.lines().enumerate() {
        if start > 0 && index == 0 {
            continue; // may be a partial record
        }
        if let Some(next) = continuation_state(line) {
            state = Some(next);
        }
    }
    Ok(state)
}

fn rollout_cache_get(key: &RolloutCacheKey) -> Option<Option<ContinuationState>> {
    ROLLOUT_STATE_CACHE
        .get_or_init(|| Mutex::new(HashMap::new()))
        .lock()
        .ok()
        .and_then(|guard| guard.get(key).copied())
}

fn rollout_cache_put(key: RolloutCacheKey, state: Option<ContinuationState>) {
    let cache = ROLLOUT_STATE_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
    if let Ok(mut guard) = cache.lock() {
        // Small bounded cache: the hot path only inspects a few rollouts per
        // discovery, so clearing on overflow keeps memory predictable.
        if guard.len() >= 512 {
            guard.clear();
        }
        guard.insert(key, state);
    }
}

fn continuation_state(line: &str) -> Option<ContinuationState> {
    let value: Value = serde_json::from_str(line).ok()?;
    if value["type"] != "event_msg" {
        return None;
    }
    let event_at = value
        .get("timestamp")
        .and_then(Value::as_str)
        .and_then(parse_event_timestamp);
    let payload = &value["payload"];
    match payload["type"].as_str()? {
        // A start cancels any older interruption evidence. Live recovery must
        // not treat this as needing continue (turn may still be running). Capture
        // for switch freezes `in_flight` so quit-aborted work can resume.
        "task_started" => Some(ContinuationState {
            needs_continue: false,
            from_interrupt_event: false,
            in_flight: true,
            event_at,
        }),
        // Desktop reports quota failures as completed turns with a nested
        // error, including failures during remote compaction.
        "task_complete" => {
            let needs = payload.get("error").is_some_and(is_usage_limit_error);
            Some(ContinuationState {
                needs_continue: needs,
                from_interrupt_event: needs,
                in_flight: false,
                event_at,
            })
        }
        "turn_aborted" | "error" => {
            let reason = payload
                .get("reason")
                .or_else(|| payload.get("message"))
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_ascii_lowercase();
            let code = payload.get("code").and_then(Value::as_str).unwrap_or("");
            let needs = code == "usage_limit_reached"
                || reason.contains("usage limit")
                || reason.contains("usage_limit")
                || reason.contains("usagelimit")
                || reason.contains("quota")
                // Desktop quit / force-interrupt mid-turn (account switch).
                // Do not treat user_cancelled as needing continue.
                || reason.split(|c: char| !c.is_ascii_alphanumeric())
                    .any(|token| token == "interrupted");
            Some(ContinuationState {
                needs_continue: needs,
                from_interrupt_event: needs,
                in_flight: false,
                event_at,
            })
        }
        _ => None,
    }
}

fn parse_event_timestamp(raw: &str) -> Option<SystemTime> {
    OffsetDateTime::parse(raw, &Rfc3339)
        .ok()
        .map(offset_to_system)
}

fn is_usage_limit_error(error: &Value) -> bool {
    let code = error
        .get("codex_error_info")
        .or_else(|| error.get("code"))
        .and_then(Value::as_str)
        .unwrap_or("");
    if matches!(code, "usage_limit_exceeded" | "usage_limit_reached") {
        return true;
    }
    // Older clients may omit structured error information.
    let message = error
        .get("message")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_ascii_lowercase();
    code.is_empty()
        && (message.contains("hit your usage limit") || message.contains("usage limit exceeded"))
}

/// Prefer Desktop's `state_5.sqlite` recency (the thread that just hit limits),
/// then fall back to newest rollout jsonl under `sessions/`.
fn discover_active_user_session(codex_root: &Path) -> Result<Option<DiscoveredSession>> {
    if let Some(from_db) = discover_from_state_db(codex_root)? {
        return Ok(Some(from_db));
    }
    discover_latest_user_session(codex_root)
}

fn discover_from_state_db(codex_root: &Path) -> Result<Option<DiscoveredSession>> {
    let db_path = codex_root.join("state_5.sqlite");
    if !db_path.is_file() {
        return Ok(None);
    }
    let conn = match Connection::open_with_flags(&db_path, OpenFlags::SQLITE_OPEN_READ_ONLY) {
        Ok(conn) => conn,
        Err(_) => return Ok(None),
    };
    let mut stmt = match conn.prepare(
        "SELECT id, cwd, rollout_path
         FROM threads
         WHERE COALESCE(archived, 0) = 0
           AND COALESCE(thread_source, 'user') = 'user'
         ORDER BY COALESCE(recency_at_ms, updated_at_ms, 0) DESC
         LIMIT 1",
    ) {
        Ok(stmt) => stmt,
        Err(_) => return Ok(None),
    };
    let row = stmt.query_row([], |row| {
        let session_id: String = row.get(0)?;
        let cwd: Option<String> = row.get(1)?;
        let rollout_path: Option<String> = row.get(2)?;
        Ok((session_id, cwd, rollout_path))
    });
    let Ok((session_id, cwd, rollout_path)) = row else {
        return Ok(None);
    };
    if session_id.trim().is_empty() {
        return Ok(None);
    }
    let rollout = rollout_path
        .filter(|path| !path.is_empty())
        .map(PathBuf::from)
        .filter(|path| path.is_file())
        .unwrap_or_default();
    let modified = if rollout.as_os_str().is_empty() {
        SystemTime::now()
    } else {
        fs::metadata(&rollout)
            .and_then(|meta| meta.modified())
            .unwrap_or(SystemTime::now())
    };
    Ok(Some(DiscoveredSession {
        session_id,
        cwd: cwd.filter(|value| !value.is_empty()),
        rollout_path: rollout,
        originator: Some("Codex Desktop".to_owned()),
        modified,
    }))
}

/// Day directories to scan, newest first: the local date ladder plus the UTC
/// ladder, de-duplicated. A writer and a reader in different offsets can
/// otherwise disagree about which day directory is "today" (audit P2).
fn session_day_dates(
    local_today: time::Date,
    utc_today: time::Date,
    lookback_days: i64,
) -> Vec<time::Date> {
    let mut dates: Vec<time::Date> = Vec::new();
    for day_offset in 0..=lookback_days {
        for base in [local_today, utc_today] {
            let Some(date) = base.checked_sub(time::Duration::days(day_offset)) else {
                continue;
            };
            if !dates.contains(&date) {
                dates.push(date);
            }
        }
    }
    dates
}

fn discover_latest_user_session(codex_root: &Path) -> Result<Option<DiscoveredSession>> {
    let sessions_root = codex_root.join("sessions");
    if !sessions_root.is_dir() {
        return Ok(None);
    }
    let mut best: Option<DiscoveredSession> = None;
    // Codex writes `sessions/YYYY/MM/DD` using the machine's local date, while
    // the CLI may be running with a different offset than the writer. Sweep
    // both the local and UTC date ladders so a day directory is never missed
    // near midnight or under a large UTC offset (audit P2).
    let now_odt = OffsetDateTime::now_utc();
    let local_offset = UtcOffset::current_local_offset().unwrap_or(UtcOffset::UTC);
    for date in session_day_dates(
        now_odt.to_offset(local_offset).date(),
        now_odt.date(),
        LOOKBACK_DAYS,
    ) {
        let day_dir = sessions_root
            .join(format!("{:04}", date.year()))
            .join(format!("{:02}", date.month() as u8))
            .join(format!("{:02}", date.day()));
        let Ok(entries) = fs::read_dir(&day_dir) else {
            continue;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            let name = entry.file_name();
            let Some(name) = name.to_str() else {
                continue;
            };
            if !(name.starts_with("rollout") && name.ends_with(".jsonl")) {
                continue;
            }
            let Ok(metadata) = entry.metadata() else {
                continue;
            };
            if !metadata.is_file() {
                continue;
            }
            let modified = metadata.modified().unwrap_or(SystemTime::UNIX_EPOCH);
            if best
                .as_ref()
                .is_some_and(|current| modified <= current.modified)
            {
                continue;
            }
            if let Some(discovered) = parse_user_session_meta(&path, modified)? {
                best = Some(discovered);
            }
        }
    }
    Ok(best)
}

fn parse_user_session_meta(path: &Path, modified: SystemTime) -> Result<Option<DiscoveredSession>> {
    let file = match File::open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => {
            return Err(error).with_context(|| format!("failed to read {}", path.display()));
        }
    };
    let reader = BufReader::new(file.take(MAX_META_BYTES));
    for (index, line) in reader.lines().enumerate() {
        if index >= MAX_META_LINES {
            break;
        }
        let Ok(line) = line else {
            continue;
        };
        let Ok(value) = serde_json::from_str::<Value>(line.trim()) else {
            continue;
        };
        if value.get("type").and_then(Value::as_str) != Some("session_meta") {
            continue;
        }
        let Some(payload) = value.get("payload") else {
            continue;
        };
        // Prefer main user threads; skip subagent / guardian rollouts.
        if payload
            .get("thread_source")
            .and_then(Value::as_str)
            .is_some_and(|source| source != "user")
        {
            return Ok(None);
        }
        if payload.pointer("/source/subagent").is_some() {
            return Ok(None);
        }
        let session_id = payload
            .get("session_id")
            .or_else(|| payload.get("id"))
            .and_then(Value::as_str)
            .filter(|id| !id.is_empty());
        let Some(session_id) = session_id else {
            continue;
        };
        let cwd = payload
            .get("cwd")
            .and_then(Value::as_str)
            .filter(|cwd| !cwd.is_empty())
            .map(str::to_owned);
        let originator = payload
            .get("originator")
            .and_then(Value::as_str)
            .filter(|value| !value.is_empty())
            .map(str::to_owned);
        return Ok(Some(DiscoveredSession {
            session_id: session_id.to_owned(),
            cwd,
            rollout_path: path.to_path_buf(),
            originator,
            modified,
        }));
    }
    Ok(None)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    fn write_rollout(path: &Path, session_id: &str, cwd: &str, thread_source: &str) {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).expect("mkdir");
        }
        let line = format!(
            r#"{{"timestamp":"2026-09-20T01:00:00.000Z","type":"session_meta","payload":{{"session_id":"{session_id}","id":"{session_id}","cwd":"{cwd}","originator":"Codex Desktop","thread_source":"{thread_source}"}}}}"#
        );
        fs::write(path, line + "\n").expect("write rollout");
    }

    fn day_dir(codex_root: &Path) -> PathBuf {
        let today = OffsetDateTime::now_utc().date();
        codex_root
            .join("sessions")
            .join(format!("{:04}", today.year()))
            .join(format!("{:02}", today.month() as u8))
            .join(format!("{:02}", today.day()))
    }

    #[test]
    fn rollout_reads_are_bounded_and_cached() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let path = day_dir(&root).join("rollout-long.jsonl");
        write_rollout(&path, "long", temp.path().to_str().unwrap(), "user");
        // Pad the rollout well past the scan bound with records that are not
        // lifecycle events, so an unbounded read would be visible in the counter.
        for _ in 0..2000 {
            append_event(
                &path,
                serde_json::json!({"type":"event_msg","payload":{"type":"token_count"}}),
            );
        }
        append_event(
            &path,
            serde_json::json!({"type":"task_complete", "error":{"codex_error_info":"usage_limit_exceeded"}}),
        );

        reset_rollout_read_counters();
        let state = rollout_continuation_state(&path).unwrap();
        assert!(state.is_some(), "latest lifecycle event is in the tail");
        let read = rollout_bytes_read();
        assert!(
            read <= ROLLOUT_MAX_SCAN_BYTES,
            "read {read} bytes, bound is {ROLLOUT_MAX_SCAN_BYTES}"
        );

        reset_rollout_read_counters();
        let cached = rollout_continuation_state(&path).unwrap();
        assert!(cached.is_some());
        assert_eq!(rollout_bytes_read(), 0, "second call must hit the cache");
        assert_eq!(rollout_cache_hits(), 1);
    }

    #[test]
    fn session_day_ladder_covers_local_and_utc_dates_newest_first() {
        let utc_today =
            time::Date::from_calendar_date(2026, time::Month::October, 18).expect("utc date");
        let local_today =
            time::Date::from_calendar_date(2026, time::Month::October, 19).expect("local date");
        let dates = session_day_dates(local_today, utc_today, 1);
        assert_eq!(dates[0], local_today, "local (newest) date first");
        assert!(dates.contains(&utc_today), "utc date still covered");
        assert_eq!(
            dates.len(),
            3,
            "19, 18, 17 with lookback 1 and no duplicates"
        );
    }

    #[test]
    fn captures_latest_user_thread_and_builds_ready_hint() {
        let temp = tempdir().expect("tempdir");
        let codex_root = temp.path().join("codex");
        let app_data = temp.path().join("app");
        let day_dir = day_dir(&codex_root);
        let cwd = temp.path().join("project");
        fs::create_dir_all(&cwd).expect("cwd");
        write_rollout(
            &day_dir.join("rollout-old.jsonl"),
            "11111111-1111-1111-1111-111111111111",
            cwd.to_str().unwrap(),
            "user",
        );
        std::thread::sleep(std::time::Duration::from_millis(20));
        write_rollout(
            &day_dir.join("rollout-new.jsonl"),
            "22222222-2222-2222-2222-222222222222",
            cwd.to_str().unwrap(),
            "user",
        );
        write_rollout(
            &day_dir.join("rollout-sub.jsonl"),
            "33333333-3333-3333-3333-333333333333",
            cwd.to_str().unwrap(),
            "subagent",
        );

        let account_id = Uuid::new_v4();
        capture_for_account(&app_data, &codex_root, account_id).expect("capture");
        let hint = hint_for_account(&app_data, account_id, true).expect("hint");
        assert_eq!(hint.status, "ready");
        assert_eq!(
            hint.session_id.as_deref(),
            Some("22222222-2222-2222-2222-222222222222")
        );
        assert_eq!(hint.cwd.as_deref(), cwd.to_str());
    }

    #[test]
    fn disabled_hint_does_not_expose_pointer() {
        let temp = tempdir().expect("tempdir");
        let hint = hint_for_account(temp.path(), Uuid::new_v4(), false).expect("hint");
        assert_eq!(hint.status, "disabled");
        assert!(hint.session_id.is_none());
    }

    #[test]
    fn capture_skips_rollouts_from_before_activation() {
        let temp = tempdir().expect("tempdir");
        let codex_root = temp.path().join("codex");
        let app_data = temp.path().join("app");
        let day_dir = day_dir(&codex_root);
        let cwd = temp.path().join("project");
        fs::create_dir_all(&cwd).expect("cwd");
        let old_path = day_dir.join("rollout-old.jsonl");
        write_rollout(
            &old_path,
            "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
            cwd.to_str().unwrap(),
            "user",
        );
        // Make mtime clearly in the past relative to activation.
        let past = SystemTime::now() - Duration::from_secs(3600);
        filetime_set(&old_path, past);

        let idle = Uuid::new_v4();
        mark_activated(&app_data, idle).expect("mark");
        capture_for_account(&app_data, &codex_root, idle).expect("capture");
        let hint = hint_for_account(&app_data, idle, true).expect("hint");
        assert_eq!(hint.status, "missing");
        assert!(hint.session_id.is_none());
    }

    #[test]
    fn capture_keeps_prior_pointer_when_latest_rollout_predates_reactivation() {
        let temp = tempdir().expect("tempdir");
        let codex_root = temp.path().join("codex");
        let app_data = temp.path().join("app");
        let day_dir = day_dir(&codex_root);
        let cwd = temp.path().join("project");
        fs::create_dir_all(&cwd).expect("cwd");

        let account = Uuid::new_v4();
        let own = day_dir.join("rollout-own.jsonl");
        write_rollout(
            &own,
            "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
            cwd.to_str().unwrap(),
            "user",
        );
        mark_activated(&app_data, account).expect("mark");
        capture_for_account(&app_data, &codex_root, account).expect("first capture");

        // Re-activate later without new work: latest rollout still the old one.
        filetime_set(&own, SystemTime::now() - Duration::from_secs(120));
        mark_activated(&app_data, account).expect("remark");
        capture_for_account(&app_data, &codex_root, account).expect("second capture");
        let hint = hint_for_account(&app_data, account, true).expect("hint");
        assert_eq!(
            hint.session_id.as_deref(),
            Some("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
        );
    }

    #[test]
    fn pending_continue_captures_and_consumes_exhausted_thread() {
        let temp = tempdir().expect("tempdir");
        let codex_root = temp.path().join("codex");
        let app_data = temp.path().join("app");
        let day_dir = day_dir(&codex_root);
        let cwd = temp.path().join("project");
        fs::create_dir_all(&cwd).expect("cwd");
        write_rollout(
            &day_dir.join("rollout-hit-limit.jsonl"),
            "dddddddd-dddd-dddd-dddd-dddddddddddd",
            cwd.to_str().unwrap(),
            "user",
        );
        append_event(
            &day_dir.join("rollout-hit-limit.jsonl"),
            serde_json::json!({"type":"task_complete", "error":{"codex_error_info":"usage_limit_exceeded"}}),
        );
        let from = Uuid::new_v4();
        capture_pending_continue(&app_data, &codex_root, from).expect("pending");
        let hint = take_pending_continue_hint(&app_data, true)
            .expect("take")
            .expect("pending present");
        assert_eq!(
            hint.session_id.as_deref(),
            Some("dddddddd-dddd-dddd-dddd-dddddddddddd")
        );
        assert_eq!(hint.status, "ready");
        assert!(
            take_pending_continue_hint(&app_data, true)
                .expect("second take")
                .is_none()
        );
    }

    fn append_event(path: &Path, payload: Value) {
        append_event_at(path, &OffsetDateTime::now_utc(), payload);
    }

    fn append_event_at(path: &Path, at: &OffsetDateTime, payload: Value) {
        use std::io::Write;
        let mut file = fs::OpenOptions::new().append(true).open(path).unwrap();
        let timestamp = at.format(&Rfc3339).expect("rfc3339");
        writeln!(
            file,
            "{}",
            serde_json::json!({"timestamp": timestamp, "type":"event_msg","payload":payload})
        )
        .unwrap();
    }

    #[test]
    fn batch_filters_completed_cancelled_stale_and_subagent_threads() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let app = temp.path().join("app");
        let dir = day_dir(&root);
        for id in ["active-a", "blocked-b", "done", "cancelled", "sub", "stale"] {
            let path = dir.join(format!("rollout-{id}.jsonl"));
            write_rollout(
                &path,
                id,
                temp.path().to_str().unwrap(),
                if id == "sub" { "subagent" } else { "user" },
            );
            append_event(&path, serde_json::json!({"type":"task_started"}));
            match id {
                "blocked-b" => append_event(
                    &path,
                    serde_json::json!({"type":"error", "code":"usage_limit_reached"}),
                ),
                "done" => append_event(&path, serde_json::json!({"type":"task_complete"})),
                "cancelled" => append_event(
                    &path,
                    serde_json::json!({"type":"turn_aborted", "reason":"user_cancelled"}),
                ),
                // Outside the resume window via event timestamp (mtime alone is ignored).
                "stale" => {
                    let old = OffsetDateTime::now_utc() - time::Duration::hours(8);
                    append_event_at(&path, &old, serde_json::json!({"type":"task_started"}));
                }
                _ => {}
            }
        }
        // Duplicate rollout id must only be resumed once.
        let duplicate = dir.join("rollout-duplicate.jsonl");
        write_rollout(
            &duplicate,
            "blocked-b",
            temp.path().to_str().unwrap(),
            "user",
        );
        append_event(
            &duplicate,
            serde_json::json!({"type":"error", "code":"usage_limit_reached"}),
        );
        // Live recovery: only explicit interrupts (not bare in-flight).
        let live = discover_interrupted_sessions(&root).unwrap();
        assert_eq!(
            live.iter()
                .map(|s| s.session_id.as_str())
                .collect::<Vec<_>>(),
            vec!["blocked-b"]
        );
        // Capture-for-switch also freezes the in-flight active turn.
        capture_pending_continue(&app, &root, Uuid::new_v4()).unwrap();
        let hint = take_pending_continue_hint(&app, true).unwrap().unwrap();
        let mut ids = vec![hint.session_id.unwrap()];
        ids.extend(
            hint.additional_sessions
                .into_iter()
                .map(|hint| hint.session_id.unwrap()),
        );
        ids.sort();
        assert_eq!(ids, vec!["active-a", "blocked-b"]);
        assert!(take_pending_continue_hint(&app, true).unwrap().is_none());
    }

    #[test]
    fn desktop_quit_interrupted_abort_is_discovered() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let path = day_dir(&root).join("rollout-switch-interrupt.jsonl");
        write_rollout(
            &path,
            "switch-interrupt",
            temp.path().to_str().unwrap(),
            "user",
        );
        append_event(&path, serde_json::json!({"type":"task_started"}));
        append_event(
            &path,
            serde_json::json!({"type":"turn_aborted", "reason":"interrupted"}),
        );
        let sessions = discover_interrupted_sessions(&root).unwrap();
        assert_eq!(sessions.len(), 1);
        assert_eq!(sessions[0].session_id, "switch-interrupt");
        // user_cancelled must stay excluded
        let cancelled = day_dir(&root).join("rollout-user-cancel.jsonl");
        write_rollout(
            &cancelled,
            "user-cancel",
            temp.path().to_str().unwrap(),
            "user",
        );
        append_event(&cancelled, serde_json::json!({"type":"task_started"}));
        append_event(
            &cancelled,
            serde_json::json!({"type":"turn_aborted", "reason":"user_cancelled"}),
        );
        let sessions = discover_interrupted_sessions(&root).unwrap();
        assert_eq!(sessions.len(), 1);
        assert_eq!(sessions[0].session_id, "switch-interrupt");
    }

    #[test]
    fn recent_interrupted_thread_within_resume_window_is_included() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let path = day_dir(&root).join("rollout-recent.jsonl");
        write_rollout(&path, "recent", temp.path().to_str().unwrap(), "user");
        let recent = OffsetDateTime::now_utc() - time::Duration::minutes(2);
        append_event_at(
            &path,
            &recent,
            serde_json::json!({
                "type":"task_complete",
                "error":{"codex_error_info":"usage_limit_exceeded"}
            }),
        );
        let sessions = discover_interrupted_sessions(&root).unwrap();
        assert_eq!(sessions.len(), 1);
        assert_eq!(sessions[0].session_id, "recent");
    }

    #[test]
    fn old_interrupted_thread_outside_resume_window_is_excluded() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let path = day_dir(&root).join("rollout-old.jsonl");
        write_rollout(&path, "old", temp.path().to_str().unwrap(), "user");
        // Outside USAGE_LIMIT_RESUME_WINDOW (6h); mid-flight window is irrelevant.
        let old = OffsetDateTime::now_utc() - time::Duration::hours(8);
        append_event_at(
            &path,
            &old,
            serde_json::json!({
                "type":"task_complete",
                "error":{"codex_error_info":"usage_limit_exceeded"}
            }),
        );
        // Fresh mtime must not override a stale interrupt event timestamp.
        filetime_set(&path, SystemTime::now());
        let sessions = discover_interrupted_sessions(&root).unwrap();
        assert!(sessions.is_empty());
    }

    #[test]
    fn usage_limit_interrupt_within_six_hour_window_is_included() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let path = day_dir(&root).join("rollout-quota-wait.jsonl");
        write_rollout(&path, "quota-wait", temp.path().to_str().unwrap(), "user");
        // Past the old 45m window but inside the 5H quota-reset window.
        let waited = OffsetDateTime::now_utc() - time::Duration::minutes(90);
        append_event_at(
            &path,
            &waited,
            serde_json::json!({
                "type":"task_complete",
                "error":{"codex_error_info":"usage_limit_exceeded"}
            }),
        );
        let sessions = discover_interrupted_sessions(&root).unwrap();
        assert_eq!(sessions.len(), 1);
        assert_eq!(sessions[0].session_id, "quota-wait");
    }

    #[test]
    fn interrupt_event_timestamp_preferred_over_fresh_mtime() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let recent_path = day_dir(&root).join("rollout-keep.jsonl");
        let stale_path = day_dir(&root).join("rollout-drop.jsonl");
        write_rollout(&recent_path, "keep", temp.path().to_str().unwrap(), "user");
        write_rollout(&stale_path, "drop", temp.path().to_str().unwrap(), "user");
        let recent = OffsetDateTime::now_utc() - time::Duration::minutes(1);
        let stale = OffsetDateTime::now_utc() - time::Duration::hours(8);
        let quota_err = serde_json::json!({
            "type":"error",
            "code":"usage_limit_reached",
            "message":"usage limit"
        });
        append_event_at(&recent_path, &recent, quota_err.clone());
        append_event_at(&stale_path, &stale, quota_err);
        filetime_set(&stale_path, SystemTime::now());
        let sessions = discover_interrupted_sessions(&root).unwrap();
        assert_eq!(sessions.len(), 1);
        assert_eq!(sessions[0].session_id, "keep");
    }

    #[test]
    fn empty_capture_replaces_stale_pending_and_disabled_preserves_batch() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let app = temp.path().join("app");
        let path = day_dir(&root).join("rollout-active.jsonl");
        write_rollout(&path, "active", temp.path().to_str().unwrap(), "user");
        append_event(
            &path,
            serde_json::json!({"type":"task_complete", "error":{"codex_error_info":"usage_limit_exceeded"}}),
        );
        let account = Uuid::new_v4();
        capture_pending_continue(&app, &root, account).unwrap();
        assert!(has_fresh_nonempty_pending_continues(&app).unwrap());
        // Disabled must not consume the queue: no hint, but the batch survives.
        assert!(take_pending_continue_hint(&app, false).unwrap().is_none());
        assert!(take_pending_continue_hint(&app, true).unwrap().is_some());
        assert!(!has_fresh_nonempty_pending_continues(&app).unwrap());
        capture_pending_continue(&app, &root, account).unwrap();
        append_event(&path, serde_json::json!({"type":"task_complete"}));
        capture_pending_continue(&app, &root, account).unwrap();
        let hint = take_pending_continue_hint(&app, true).unwrap().unwrap();
        assert_eq!(hint.status, "missing");
        assert!(hint.additional_sessions.is_empty());
    }

    #[test]
    fn database_excludes_archived_threads_and_has_no_single_thread_limit() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        fs::create_dir_all(&root).unwrap();
        let conn = Connection::open(root.join("state_5.sqlite")).unwrap();
        conn.execute_batch("CREATE TABLE threads (rollout_path TEXT, archived INTEGER, thread_source TEXT, recency_at_ms INTEGER, updated_at_ms INTEGER);").unwrap();
        for (id, archived) in [("one", 0), ("two", 0), ("archived", 1)] {
            let path = day_dir(&root).join(format!("rollout-{id}.jsonl"));
            write_rollout(&path, id, temp.path().to_str().unwrap(), "user");
            append_event(
                &path,
                serde_json::json!({"type":"task_complete", "error":{"codex_error_info":"usage_limit_exceeded"}}),
            );
            let now_ms = OffsetDateTime::now_utc().unix_timestamp() * 1000;
            conn.execute(
                "INSERT INTO threads VALUES (?1, ?2, 'user', ?3, ?3)",
                rusqlite::params![path.to_str().unwrap(), archived, now_ms],
            )
            .unwrap();
        }
        let sessions = discover_interrupted_sessions(&root).unwrap();
        assert_eq!(sessions.len(), 2);
        assert!(sessions.iter().all(|s| s.session_id != "archived"));
    }

    #[test]
    fn long_running_turn_is_detected_beyond_tail_and_new_completion_wins() {
        let temp = tempdir().unwrap();
        let path = temp.path().join("rollout.jsonl");
        write_rollout(&path, "long", temp.path().to_str().unwrap(), "user");
        append_event(&path, serde_json::json!({"type":"task_started"}));
        for _ in 0..600 {
            append_event(
                &path,
                serde_json::json!({"type":"token_count", "padding":"x".repeat(1024)}),
            );
        }
        assert!(!rollout_needs_continue(&path).unwrap());
        append_event(
            &path,
            serde_json::json!({"type":"task_complete", "error":{"codex_error_info":"usage_limit_exceeded"}}),
        );
        assert!(rollout_needs_continue(&path).unwrap());
        // Manual/native continuation supersedes the older quota error.
        append_event(&path, serde_json::json!({"type":"task_started"}));
        assert!(!rollout_needs_continue(&path).unwrap());
        append_event(&path, serde_json::json!({"type":"task_complete"}));
        assert!(!rollout_needs_continue(&path).unwrap());
    }

    #[test]
    fn parse_user_session_meta_caps_oversized_single_line() {
        let temp = tempdir().unwrap();
        let path = temp.path().join("rollout-oversized.jsonl");
        let giant = vec![b'a'; 512 * 1024];
        fs::write(&path, giant).unwrap();
        let parsed = parse_user_session_meta(&path, SystemTime::now()).unwrap();
        assert!(parsed.is_none());
    }

    #[test]
    fn active_turn_after_quota_failure_is_not_rediscovered() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let path = day_dir(&root).join("rollout-recovered.jsonl");
        write_rollout(&path, "recovered", temp.path().to_str().unwrap(), "user");
        append_event(
            &path,
            serde_json::json!({"type":"task_complete", "error":{"codex_error_info":"usage_limit_exceeded"}}),
        );
        assert_eq!(discover_interrupted_sessions(&root).unwrap().len(), 1);
        append_event(&path, serde_json::json!({"type":"task_started"}));
        for _ in 0..600 {
            append_event(
                &path,
                serde_json::json!({"type":"token_count", "padding":"x".repeat(1024)}),
            );
        }
        assert!(discover_interrupted_sessions(&root).unwrap().is_empty());
    }

    #[test]
    fn desktop_quota_completions_resume_multiple_threads() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let app = temp.path().join("app");
        for (id, error) in [
            (
                "normal-limit",
                serde_json::json!({"codex_error_info":"usage_limit_exceeded", "message":"You’ve hit your usage limit."}),
            ),
            (
                "compact-limit",
                serde_json::json!({"codex_error_info":"usage_limit_exceeded", "message":"Error running remote compact task: You’ve hit your usage limit."}),
            ),
            ("success", Value::Null),
            (
                "other-error",
                serde_json::json!({"codex_error_info":"network_error", "message":"Connection lost"}),
            ),
        ] {
            let path = day_dir(&root).join(format!("rollout-{id}.jsonl"));
            write_rollout(&path, id, temp.path().to_str().unwrap(), "user");
            append_event(&path, serde_json::json!({"type":"task_started"}));
            append_event(
                &path,
                serde_json::json!({"type":"task_complete", "last_agent_message":null, "error":error}),
            );
        }
        capture_pending_continue(&app, &root, Uuid::new_v4()).unwrap();
        let hint = take_pending_continue_hint(&app, true).unwrap().unwrap();
        let mut ids = vec![hint.session_id.unwrap()];
        ids.extend(
            hint.additional_sessions
                .into_iter()
                .map(|h| h.session_id.unwrap()),
        );
        ids.sort();
        assert_eq!(ids, vec!["compact-limit", "normal-limit"]);
    }

    #[test]
    fn quota_recovery_discovers_interrupted_threads_without_pending_index() {
        let temp = tempdir().unwrap();
        let root = temp.path().join("codex");
        let account = Uuid::new_v4();
        for id in ["blocked-a", "blocked-b"] {
            let path = day_dir(&root).join(format!("rollout-{id}.jsonl"));
            write_rollout(&path, id, temp.path().to_str().unwrap(), "user");
            append_event(&path, serde_json::json!({"type":"task_started"}));
            append_event(
                &path,
                serde_json::json!({
                    "type":"task_complete",
                    "error":{"codex_error_info":"usage_limit_exceeded"}
                }),
            );
        }
        let disabled = hint_for_interrupted_sessions(&root, false, Some(account)).unwrap();
        assert!(!disabled.enabled);
        assert_eq!(disabled.status, "disabled");

        let hint = hint_for_interrupted_sessions(&root, true, Some(account)).unwrap();
        assert!(hint.enabled);
        assert_eq!(hint.account_id, Some(account));
        let mut ids = vec![hint.session_id.unwrap()];
        ids.extend(
            hint.additional_sessions
                .into_iter()
                .map(|h| h.session_id.unwrap()),
        );
        ids.sort();
        assert_eq!(ids, vec!["blocked-a", "blocked-b"]);
    }

    #[test]
    fn successful_completion_after_quota_failure_clears_resume() {
        let temp = tempdir().unwrap();
        let path = temp.path().join("rollout.jsonl");
        write_rollout(&path, "thread", temp.path().to_str().unwrap(), "user");
        append_event(
            &path,
            serde_json::json!({"type":"task_complete", "error":{"codex_error_info":"usage_limit_exceeded"}}),
        );
        assert!(rollout_needs_continue(&path).unwrap());
        append_event(&path, serde_json::json!({"type":"task_started"}));
        append_event(
            &path,
            serde_json::json!({"type":"task_complete", "error":null}),
        );
        assert!(!rollout_needs_continue(&path).unwrap());
    }

    fn filetime_set(path: &Path, when: SystemTime) {
        let file = fs::File::options()
            .write(true)
            .open(path)
            .expect("open for touch");
        file.set_modified(when).expect("set_modified");
    }
}
