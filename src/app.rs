mod auto_start;
mod auto_switch_monitor;
mod claude_desktop;
mod provider_auto_switch;
mod providers;
mod service;
mod tui;
mod usage_refresh;

use uuid::Uuid;

pub use auto_start::spawn_auto_start_usage_windows_worker;
pub use auto_switch_monitor::{spawn_auto_switch_worker, spawn_claude_auto_switch_worker};
pub use usage_refresh::{
    spawn_usage_refresh_worker, spawn_vibe_usage_worker, stop_vibe_usage_worker,
};

use crate::env::AppEnv;
use crate::model::{
    AccountUsageView, AccountView, DisplayIdentity, RunningCodexProcess, SavedAccountMetadata,
};
use crate::repository::SnapshotRepository;
use crate::usage::usage_error_blocks_activation;

pub struct App<S> {
    env: AppEnv,
    repository: SnapshotRepository<S>,
}

#[derive(Clone, Copy)]
pub enum InteractiveMode {
    Persistent,
    ActivateOnce,
    DeleteOnce,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InteractiveExit {
    Quit,
}

fn account_view(
    account: SavedAccountMetadata,
    active_id: Option<Uuid>,
    usage: Option<AccountUsageView>,
    usage_error: Option<String>,
) -> AccountView {
    let usage_error = usage_error.or(account.cached_usage_error);
    let usage = if usage_error
        .as_deref()
        .is_some_and(usage_error_blocks_activation)
    {
        None
    } else {
        usage.or(account.cached_usage)
    };
    AccountView {
        id: account.id,
        provider: account.provider,
        email: account.email,
        subject: account.subject,
        name: account.name,
        custom_label: account.custom_label,
        plan_label: account.plan_label,
        workspace_id: account.workspace_id,
        workspace_name: account.workspace_name,
        environment: account.environment,
        is_active: active_id.is_some_and(|id| id == account.id),
        created_at: account.created_at,
        updated_at: account.updated_at,
        last_activated_at: account.last_activated_at,
        archived: account.archived,
        usage,
        usage_error,
    }
}

fn match_saved_account<'a>(
    accounts: &'a [SavedAccountMetadata],
    identity: &DisplayIdentity,
) -> Option<&'a SavedAccountMetadata> {
    if let Some(incoming_ws) =
        crate::model::normalized_workspace_id(identity.workspace_id.as_deref())
        && let Some(exact) = accounts.iter().find(|account| {
            crate::model::normalized_workspace_id(account.workspace_id.as_deref())
                == Some(incoming_ws)
                && saved_identity(account).matches(identity)
        })
    {
        return Some(exact);
    }
    accounts
        .iter()
        .find(|account| saved_identity(account).matches(identity))
}

fn account_view_matches_identity(account: &AccountView, identity: &DisplayIdentity) -> bool {
    DisplayIdentity {
        email: account.email.clone(),
        subject: account.subject.clone(),
        name: account.name.clone(),
        plan_label: account.plan_label.clone(),
        workspace_id: account.workspace_id.clone(),
        workspace_name: account.workspace_name.clone(),
    }
    .matches(identity)
}

pub(crate) fn saved_identity(account: &SavedAccountMetadata) -> DisplayIdentity {
    DisplayIdentity {
        email: account.email.clone(),
        subject: account.subject.clone(),
        name: account.name.clone(),
        plan_label: account.plan_label.clone(),
        workspace_id: account.workspace_id.clone(),
        workspace_name: account.workspace_name.clone(),
    }
}

fn subject_bound_identity_matches(expected: &DisplayIdentity, snapshot: &DisplayIdentity) -> bool {
    let subject_ok = match (&expected.subject, &snapshot.subject) {
        (Some(left), Some(right)) => left == right,
        _ => false,
    };
    if !subject_ok {
        return false;
    }
    match (
        crate::model::normalized_workspace_id(expected.workspace_id.as_deref()),
        crate::model::normalized_workspace_id(snapshot.workspace_id.as_deref()),
    ) {
        (Some(left), Some(right)) => left == right,
        _ => true,
    }
}

fn should_verify_activation_stability(
    _force_running: bool,
    _warnings: &[RunningCodexProcess],
) -> bool {
    // Always verify for a full second after replacing auth files. A helper can
    // start just after the final process scan and write the previous session
    // back even when the scan itself was clean.
    true
}
