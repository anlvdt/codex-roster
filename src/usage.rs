use std::sync::{LazyLock, Mutex};

use anyhow::{Context, Result, anyhow, bail};
use base64::Engine;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use serde::Deserialize;
use serde_json::{Map, Value};
use time::format_description::well_known::Rfc3339;
use time::{Duration, OffsetDateTime};

use crate::identity::parse_identity_from_auth_json;
use crate::model::{
    AccountUsageView, BankedResetCreditView, BankedResetSummaryView, CreditLimitView, CreditsView,
    DisplayIdentity, EnvironmentKind, LunaReserveView, SnapshotBlob, UsageOutput, UsageSource,
    UsageWindowView,
};

static CHATGPT_CLIENT_ID: &str = "app_EMoamEEZ73f0CkXaXp7hrann";
static USAGE_ENDPOINT: &str = "https://chatgpt.com/backend-api/wham/usage";
static RESET_CREDITS_ENDPOINT: &str =
    "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits";
static WORKSPACE_BALANCE_ENDPOINT_PREFIX: &str = "https://chatgpt.com/backend-api/accounts/";
static REFRESH_ENDPOINT: &str = "https://auth.openai.com/oauth/token";
/// Matches Codex CLI: treat ChatGPT-managed sessions as stale after ~8 days.
static TOKEN_REFRESH_INTERVAL: LazyLock<Duration> = LazyLock::new(|| Duration::days(8));
/// Matches ChatGPT web / Codex CLI: refresh access tokens inside the 5-minute near-expiry window.
static ACCESS_TOKEN_REFRESH_SKEW: LazyLock<Duration> = LazyLock::new(|| Duration::minutes(5));
/// Serialize OAuth refresh calls process-wide. Refresh tokens are single-use; concurrent
/// refreshes of the same session invalidate each other and force re-login.
static TOKEN_REFRESH_LOCK: Mutex<()> = Mutex::new(());

#[derive(Clone, Debug)]
pub struct UsageTarget {
    pub environment: EnvironmentKind,
    pub identity: DisplayIdentity,
    pub snapshot: SnapshotBlob,
    pub source: UsageSource,
    pub allow_refresh: bool,
}

/// Usage failed, but OAuth tokens may already have been rotated and must be persisted.
#[derive(Debug)]
pub struct FetchUsageError {
    error: anyhow::Error,
    pub refreshed_snapshot: Option<SnapshotBlob>,
}

impl FetchUsageError {
    fn new(error: anyhow::Error, refreshed_snapshot: Option<SnapshotBlob>) -> Self {
        Self {
            error,
            refreshed_snapshot,
        }
    }

    pub fn error(&self) -> &anyhow::Error {
        &self.error
    }

    pub fn into_error(self) -> anyhow::Error {
        self.error
    }
}

impl std::fmt::Display for FetchUsageError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{:#}", self.error)
    }
}

impl std::error::Error for FetchUsageError {}

pub fn fetch_usage(target: UsageTarget) -> Result<(UsageOutput, SnapshotBlob), FetchUsageError> {
    let mut auth =
        snapshot_auth(&target.snapshot).map_err(|error| FetchUsageError::new(error, None))?;
    let mut source = target.source;

    if target.allow_refresh && needs_proactive_refresh(&auth) {
        match refresh_auth(&auth) {
            Ok(refreshed) => {
                auth = refreshed;
                source = refresh_source(source);
            }
            Err(error) if is_transient_refresh_error(&error) => {
                // Keep the existing access token; a later 401 path can still retry.
            }
            Err(error) => {
                return Err(FetchUsageError::new(error, None));
            }
        }
    }

    let response = match fetch_usage_response(&auth.access_token, auth.account_id.as_deref()) {
        Ok(response) => response,
        Err(error)
            if target.allow_refresh
                && should_refresh_after_error(&error, &auth)
                && !auth.changed =>
        {
            auth = match refresh_auth(&auth) {
                Ok(refreshed) => refreshed,
                Err(refresh_error) => {
                    return Err(FetchUsageError::new(refresh_error, None));
                }
            };
            source = refresh_source(source);
            match fetch_usage_response(&auth.access_token, auth.account_id.as_deref()) {
                Ok(response) => response,
                Err(retry_error) => {
                    let snapshot = update_snapshot_auth(&target.snapshot, &auth)
                        .map_err(|error| FetchUsageError::new(error, None))?;
                    return Err(FetchUsageError::new(retry_error, Some(snapshot)));
                }
            }
        }
        Err(error) => {
            let snapshot = if auth.changed {
                Some(
                    update_snapshot_auth(&target.snapshot, &auth)
                        .map_err(|update_error| FetchUsageError::new(update_error, None))?,
                )
            } else {
                None
            };
            return Err(FetchUsageError::new(error, snapshot));
        }
    };

    // Details are best-effort and fall back to the count embedded in the usage
    // response. Avoid a second request when the authoritative count is zero.
    let reset_credit_details = if response
        .rate_limit_reset_credits
        .as_ref()
        .is_some_and(|summary| summary.available_count <= 0)
    {
        None
    } else {
        fetch_reset_credit_details(&auth.access_token, auth.account_id.as_deref()).ok()
    };

    let snapshot = if auth.changed {
        update_snapshot_auth(&target.snapshot, &auth)
            .map_err(|error| FetchUsageError::new(error, None))?
    } else {
        target.snapshot
    };

    // Workspace/team accounts report `has_credits` without a personal balance.
    // The scoped balance lives on a per-account endpoint; resolve it
    // best-effort so a missing balance is never rendered as a spent balance.
    let workspace_balance = if response.needs_workspace_balance() {
        response
            .workspace_balance_account_id(auth.account_id.as_deref())
            .and_then(|account_id| {
                fetch_workspace_remaining_balance(&auth.access_token, &account_id).ok()
            })
            .and_then(|workspace| workspace.balance)
    } else {
        None
    };

    let fetched_identity = merge_identity(
        &target.identity,
        response.identity().map_err(|error| {
            FetchUsageError::new(
                error,
                if auth.changed {
                    Some(snapshot.clone())
                } else {
                    None
                },
            )
        })?,
    );
    let subscription_active_until = subscription_active_until(auth.id_token.as_deref());
    let usage = response
        .into_view(
            source,
            reset_credit_details,
            subscription_active_until,
            workspace_balance,
        )
        .map_err(|error| {
            FetchUsageError::new(
                error,
                if auth.changed {
                    Some(snapshot.clone())
                } else {
                    None
                },
            )
        })?;
    Ok((
        UsageOutput {
            environment: target.environment,
            account: fetched_identity,
            usage,
        },
        snapshot,
    ))
}

pub fn usage_error_message(error: &anyhow::Error) -> String {
    let rendered = format!("{error:#}");
    if usage_error_account_deactivated(&rendered) {
        "Account deactivated [account_deactivated]: OpenAI reports this account was deleted or deactivated, so it can no longer sign in. Log in with a working account, or archive this one.".to_owned()
    } else if usage_error_requires_login(&rendered) {
        match usage_error_reason_code(&rendered) {
            "server_session_revoked" => "Login required [server_session_revoked]: OpenAI ended this OAuth session. Log in with this account again, then refresh/save it.".to_owned(),
            "refresh_token_rejected" => "Login required [refresh_token_rejected]: OpenAI rejected the saved refresh token. Log in with this account again, then refresh/save it.".to_owned(),
            "refresh_token_missing" => "Login required [refresh_token_missing]: the saved Codex session has no refresh token. Log in with this account again, then refresh/save it.".to_owned(),
            _ => "Login required [authentication_required]: Codex auth expired or was logged out. Log in with this account again, then refresh/save it.".to_owned(),
        }
    } else if usage_error_requires_local_recovery(&rendered) {
        "Local recovery required [local_snapshot_unreadable]: the saved session could not be decrypted. Restore an automatic backup before signing in again.".to_owned()
    } else if usage_error_reason_code(&rendered) == "access_token_unauthorized" {
        deferred_access_token_unauthorized_message()
    } else {
        let detail = rendered.lines().next().unwrap_or("unknown error");
        format!("Usage unavailable: {detail}")
    }
}

pub fn usage_error_label(error: &str) -> &'static str {
    if usage_error_account_deactivated(error) {
        "Account deactivated"
    } else if usage_error_requires_login(error) {
        "Login required"
    } else if usage_error_requires_local_recovery(error) {
        "Local recovery required"
    } else {
        "Usage unavailable"
    }
}

pub fn usage_error_requires_login(error: &str) -> bool {
    let error = error.to_ascii_lowercase();
    error.contains("login required")
        || error.contains("usage authorization failed")
        || error.contains("snapshot refresh token missing")
        || error.contains("refresh_token_invalidated")
        || error.contains("your session has ended")
        || (error.contains("token refresh failed")
            && (error.contains("invalid_grant")
                || error.contains("refresh token")
                || error.contains("log out")
                || error.contains("sign in")))
}

/// True when OpenAI reports the account itself is gone (`account_deactivated`).
///
/// This is terminal for the saved login: the refresh token can no longer mint a
/// session, so refreshing, retrying or switching *to* this account cannot help.
/// Seen in practice when ChatGPT Desktop answers a refresh with
/// "You do not have an account because it has been deleted or deactivated".
pub fn usage_error_account_deactivated(error: &str) -> bool {
    let error = error.to_ascii_lowercase();
    error.contains("account_deactivated")
        || error.contains("has been deleted or deactivated")
        || error.contains("account has been deleted")
        || error.contains("account is deactivated")
}

pub fn usage_error_requires_local_recovery(error: &str) -> bool {
    let error = error.to_ascii_lowercase();
    error.contains("local recovery required")
        || error.contains("decrypt")
        || error.contains("credential key")
        || error.contains("snapshot payload")
}

pub fn usage_error_blocks_activation(error: &str) -> bool {
    // A deactivated account must never be an auto-switch candidate and must be
    // skipped by usage sweeps: its refresh token is dead, so every probe fails
    // and switching to it breaks the live session (see the account_deactivated
    // report from ChatGPT Desktop).
    usage_error_requires_login(error)
        || usage_error_requires_local_recovery(error)
        || usage_error_account_deactivated(error)
}

pub fn usage_error_is_deferred_access_token_refresh(error: &str) -> bool {
    error
        .to_ascii_lowercase()
        .contains("[access_token_unauthorized]")
        || usage_error_reason_code(error) == "access_token_unauthorized"
}

/// True only when a refresh/prove failure is a clear OAuth session end
/// (`invalid_grant`, session revoked, missing refresh token) — not transient
/// network/race errors that happen to mention "refresh token".
pub fn usage_error_is_definite_login_required(error: &str) -> bool {
    matches!(
        usage_error_reason_code(error),
        "server_session_revoked" | "refresh_token_rejected" | "refresh_token_missing"
    )
}

/// Sticky deferred marker for inactive accounts whose access token was rejected
/// but whose refresh grant was not proven dead. Kept as a shared string so prove
/// soft-failures and first-pass AT 401s stay interchangeable.
pub fn deferred_access_token_unauthorized_message() -> String {
    "Usage unavailable [access_token_unauthorized]: OpenAI rejected the current access token, but the saved refresh token was not proven invalid.".to_owned()
}

fn usage_error_reason_code(error: &str) -> &'static str {
    let error = error.to_ascii_lowercase();
    if error.contains("refresh_token_invalidated") || error.contains("your session has ended") {
        "server_session_revoked"
    } else if error.contains("invalid_grant")
        || error.contains("refresh token was already used")
        || error.contains("refresh_token_reused")
    {
        "refresh_token_rejected"
    } else if error.contains("snapshot refresh token missing") {
        "refresh_token_missing"
    } else if error.contains("usage authentication failed (401)") {
        "access_token_unauthorized"
    } else {
        "unclassified"
    }
}

#[derive(Clone, Debug)]
struct SnapshotAuth {
    access_token: String,
    refresh_token: Option<String>,
    id_token: Option<String>,
    account_id: Option<String>,
    last_refresh: Option<OffsetDateTime>,
    changed: bool,
}

/// Decoded field-by-field from `Value` so one malformed optional block cannot
/// discard the rest of the usage payload (mirrors upstream CodexBar's tolerant
/// `CodexUsageResponse` decoding).
#[derive(Debug)]
struct UsageResponse {
    email: Option<String>,
    plan_type: Option<String>,
    account_id: Option<String>,
    rate_limit: Option<UsageRateLimit>,
    credits: Option<UsageCredits>,
    individual_limit: Option<SpendControlLimit>,
    rate_limit_reset_credits: Option<UsageResetCreditsSummary>,
    luna_reserve: Option<LunaReserveView>,
}

impl<'de> Deserialize<'de> for UsageResponse {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let value = Value::deserialize(deserializer)?;
        Ok(Self::from_value(&value))
    }
}

impl UsageResponse {
    fn from_value(value: &Value) -> Self {
        let rate_limit = value.get("rate_limit").and_then(UsageRateLimit::from_value);
        let individual_limit =
            first_spend_control_limit(value, &["individual_limit", "individualLimit"])
                .or_else(|| {
                    rate_limit
                        .as_ref()
                        .and_then(|limits| limits.individual_limit.clone())
                })
                .or_else(|| {
                    value
                        .get("spend_control")
                        .or_else(|| value.get("spendControl"))
                        .and_then(|control| {
                            first_spend_control_limit(
                                control,
                                &["individual_limit", "individualLimit"],
                            )
                        })
                });
        let luna_reserve = parse_luna_reserve(value);
        Self {
            email: value
                .get("email")
                .and_then(Value::as_str)
                .map(str::to_owned),
            plan_type: value
                .get("plan_type")
                .and_then(Value::as_str)
                .map(str::to_owned),
            account_id: first_string(value, &["account_id", "accountId"]),
            rate_limit,
            credits: value.get("credits").and_then(UsageCredits::from_value),
            individual_limit,
            rate_limit_reset_credits: value
                .get("rate_limit_reset_credits")
                .and_then(UsageResetCreditsSummary::from_value),
            luna_reserve,
        }
    }

    /// Workspace-scoped accounts report `has_credits` without a personal
    /// balance; the readable balance lives on `/accounts/{id}/remaining_balance`.
    fn needs_workspace_balance(&self) -> bool {
        self.credits.as_ref().is_some_and(|credits| {
            credits.has_credits && !credits.unlimited && credits.balance.is_none()
        })
    }

    /// The account a workspace balance may be attributed to. When both the
    /// response and the saved credential name an account they must agree —
    /// applying one workspace's balance to another account would misreport it.
    fn workspace_balance_account_id(&self, credential_account_id: Option<&str>) -> Option<String> {
        let response_id = self
            .account_id
            .as_deref()
            .map(str::trim)
            .filter(|id| !id.is_empty());
        let credential_id = credential_account_id
            .map(str::trim)
            .filter(|id| !id.is_empty());
        match (response_id, credential_id) {
            (Some(response_id), Some(credential_id)) if response_id != credential_id => None,
            (Some(response_id), _) => Some(response_id.to_owned()),
            (None, Some(credential_id)) => Some(credential_id.to_owned()),
            (None, None) => None,
        }
    }
}

#[derive(Debug)]
struct UsageResetCreditsSummary {
    available_count: i64,
}

impl UsageResetCreditsSummary {
    fn from_value(value: &Value) -> Option<Self> {
        Some(Self {
            available_count: flexible_i64(value.get("available_count"))?,
        })
    }
}

#[derive(Debug, Deserialize)]
struct ResetCreditDetailsResponse {
    credits: Vec<ResetCreditDetails>,
    available_count: i64,
}

#[derive(Debug, Deserialize)]
struct ResetCreditDetails {
    id: String,
    reset_type: String,
    status: String,
    granted_at: String,
    expires_at: Option<String>,
    title: Option<String>,
    description: Option<String>,
}

#[derive(Debug)]
struct UsageRateLimit {
    primary_window: Option<UsageWindow>,
    secondary_window: Option<UsageWindow>,
    individual_limit: Option<SpendControlLimit>,
}

impl UsageRateLimit {
    fn from_value(value: &Value) -> Option<Self> {
        let object = value.as_object()?;
        Some(Self {
            primary_window: object
                .get("primary_window")
                .and_then(UsageWindow::from_value),
            secondary_window: object
                .get("secondary_window")
                .and_then(UsageWindow::from_value),
            individual_limit: first_spend_control_limit(
                value,
                &["individual_limit", "individualLimit"],
            ),
        })
    }
}

/// Classify a rate-limit window by how far its reset is: a 5-hour window resets
/// within hours, a weekly one within a week, and a Free/Go monthly one is weeks
/// out. Used for labels only — the quota math uses `reset_at` directly.
pub fn primary_window_kind(window: &UsageWindowView, now: OffsetDateTime) -> &'static str {
    let span = window.reset_at - now;
    if span <= time::Duration::hours(6) {
        "five_hour"
    } else if span <= time::Duration::days(8) {
        "weekly"
    } else {
        "monthly"
    }
}

#[derive(Debug)]
struct UsageWindow {
    used_percent: u8,
    reset_at: i64,
}

impl UsageWindow {
    fn from_value(value: &Value) -> Option<Self> {
        let object = value.as_object()?;
        Some(Self {
            used_percent: flexible_u8(object.get("used_percent"))?,
            reset_at: flexible_i64(object.get("reset_at"))?,
        })
    }
}

#[derive(Debug)]
struct UsageCredits {
    has_credits: bool,
    unlimited: bool,
    /// Raw balance payload; `None` means the response did not publish a
    /// readable balance (distinct from a real zero).
    balance: Option<Value>,
}

impl UsageCredits {
    fn from_value(value: &Value) -> Option<Self> {
        let object = value.as_object()?;
        Some(Self {
            has_credits: flexible_bool(object.get("has_credits")),
            unlimited: flexible_bool(object.get("unlimited")),
            balance: object
                .get("balance")
                .filter(|value| !value.is_null())
                .cloned(),
        })
    }
}

/// Monthly spend-control cap reported under `individual_limit` (response root,
/// `rate_limit`, or `spend_control`) or `spendControl`.
#[derive(Clone, Debug)]
struct SpendControlLimit {
    limit: Option<f64>,
    used: Option<f64>,
    remaining_percent: Option<f64>,
    resets_at: Option<i64>,
}

impl SpendControlLimit {
    fn from_value(value: &Value) -> Option<Self> {
        let object = value.as_object()?;
        Some(Self {
            limit: flexible_f64(object.get("limit")),
            used: flexible_f64(object.get("used")),
            remaining_percent: flexible_f64(object.get("remainingPercent"))
                .or_else(|| flexible_f64(object.get("remaining_percent"))),
            resets_at: flexible_i64(object.get("resetsAt"))
                .or_else(|| flexible_i64(object.get("resets_at")))
                .or_else(|| flexible_i64(object.get("reset_at"))),
        })
    }
}

#[derive(Debug)]
struct WorkspaceBalanceResponse {
    balance: Option<f64>,
}

impl<'de> Deserialize<'de> for WorkspaceBalanceResponse {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let value = Value::deserialize(deserializer)?;
        Ok(Self {
            balance: flexible_f64(value.get("balance"))
                .filter(|balance| balance.is_finite())
                .map(|balance| balance.max(0.0)),
        })
    }
}

fn first_string(value: &Value, keys: &[&str]) -> Option<String> {
    keys.iter()
        .find_map(|key| value.get(*key))
        .and_then(Value::as_str)
        .map(str::to_owned)
}

fn first_spend_control_limit(value: &Value, keys: &[&str]) -> Option<SpendControlLimit> {
    keys.iter()
        .find_map(|key| value.get(*key))
        .and_then(SpendControlLimit::from_value)
}

fn flexible_bool(value: Option<&Value>) -> bool {
    match value {
        Some(Value::Bool(flag)) => *flag,
        Some(Value::String(text)) => text.trim().eq_ignore_ascii_case("true"),
        _ => false,
    }
}

fn flexible_f64(value: Option<&Value>) -> Option<f64> {
    match value? {
        Value::Number(number) => number.as_f64().filter(|value| value.is_finite()),
        Value::String(text) => text
            .trim()
            .parse::<f64>()
            .ok()
            .filter(|value| value.is_finite()),
        _ => None,
    }
}

fn flexible_i64(value: Option<&Value>) -> Option<i64> {
    match value? {
        Value::Number(number) => number
            .as_i64()
            .or_else(|| number.as_f64().map(|value| value.trunc() as i64)),
        Value::String(text) => text.trim().parse::<i64>().ok().or_else(|| {
            text.trim()
                .parse::<f64>()
                .ok()
                .map(|value| value.trunc() as i64)
        }),
        _ => None,
    }
}

fn flexible_u8(value: Option<&Value>) -> Option<u8> {
    flexible_f64(value).map(|value| value.trunc().clamp(0.0, 255.0) as u8)
}

#[derive(Debug, Deserialize)]
struct RefreshResponse {
    access_token: String,
    #[serde(default)]
    refresh_token: Option<String>,
    #[serde(default)]
    id_token: Option<String>,
}

impl UsageResponse {
    fn identity(&self) -> Result<Option<DisplayIdentity>> {
        let Some(email) = &self.email else {
            return Ok(None);
        };
        Ok(Some(DisplayIdentity {
            email: email.clone(),
            subject: None,
            name: None,
            plan_label: normalize_plan_label(self.plan_type.as_deref()),
            workspace_id: self
                .account_id
                .as_deref()
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(str::to_owned),
            workspace_name: None,
        }))
    }

    fn into_view(
        self,
        source: UsageSource,
        reset_credit_details: Option<ResetCreditDetailsResponse>,
        subscription_active_until: Option<OffsetDateTime>,
        workspace_balance: Option<f64>,
    ) -> Result<AccountUsageView> {
        let now = OffsetDateTime::now_utc();
        let plan_label = normalize_plan_label(self.plan_type.as_deref());
        let banked_resets = reset_credit_details
            .and_then(|details| details.into_view(now).ok())
            .or_else(|| {
                self.rate_limit_reset_credits
                    .map(|summary| BankedResetSummaryView {
                        available_count: summary.available_count,
                        credits: None,
                    })
            });
        let credit_limit = self.individual_limit.as_ref().and_then(credit_limit_view);
        let primary_window = self
            .rate_limit
            .as_ref()
            .and_then(|limits| limits.primary_window.as_ref())
            .map(window_view)
            .transpose()?;
        // The payload calls this the "primary" window, but its length depends on
        // the plan, so record what it really is instead of assuming 5 hours.
        let primary_window_kind = primary_window
            .as_ref()
            .map(|window| primary_window_kind(window, now).to_owned());
        let five_hour = primary_window;
        let weekly = self
            .rate_limit
            .as_ref()
            .and_then(|limits| limits.secondary_window.as_ref())
            .map(window_view)
            .transpose()?;

        Ok(AccountUsageView {
            source,
            fetched_at: now,
            primary_window_kind,
            five_hour_known: five_hour.is_some(),
            weekly_known: weekly.is_some(),
            five_hour,
            weekly,
            credits: credits_view(self.credits, credit_limit, workspace_balance),
            banked_resets,
            plan_label,
            subscription_active_until,
            luna_reserve: self.luna_reserve,
        })
    }
}

impl ResetCreditDetailsResponse {
    fn into_view(self, now: OffsetDateTime) -> Result<BankedResetSummaryView> {
        let credits = self
            .credits
            .into_iter()
            .map(|credit| {
                Ok(BankedResetCreditView {
                    id: credit.id,
                    reset_type: credit.reset_type,
                    status: credit.status,
                    granted_at: OffsetDateTime::parse(&credit.granted_at, &Rfc3339)
                        .context("invalid banked reset grant time")?,
                    expires_at: credit
                        .expires_at
                        .as_deref()
                        .map(|value| OffsetDateTime::parse(value, &Rfc3339))
                        .transpose()
                        .context("invalid banked reset expiry time")?,
                    title: credit.title,
                    description: credit.description,
                })
            })
            .collect::<Result<Vec<_>>>()?;
        // Prefer the higher of the API summary and the detailed available rows —
        // either side can under-report when the other is truncated or stale.
        Ok(BankedResetSummaryView {
            available_count: effective_banked_available_count(self.available_count, &credits, now),
            credits: Some(credits),
        })
    }
}

/// Total redeemable banked resets for an account.
///
/// OpenAI may return `available_count` without listing every credit, or list
/// more `available` rows than the summary field. Take the max so roster UI and
/// auto-switch messaging never under-count.
fn effective_banked_available_count(
    reported: i64,
    credits: &[BankedResetCreditView],
    now: OffsetDateTime,
) -> i64 {
    let from_credits = credits
        .iter()
        .filter(|credit| credit.status.eq_ignore_ascii_case("available"))
        // An expired credit is not redeemable; counting it would make the UI
        // wait for a reset that no longer exists (audit Q6).
        .filter(|credit| credit.expires_at.is_none_or(|expires| expires > now))
        .count() as i64;
    reported.max(0).max(from_credits)
}

fn snapshot_auth(snapshot: &SnapshotBlob) -> Result<SnapshotAuth> {
    let auth_file = snapshot
        .files
        .iter()
        .find(|file| file.name == "auth.json")
        .context("snapshot missing auth.json")?;
    let auth_json = STANDARD
        .decode(&auth_file.bytes_base64)
        .context("failed to decode snapshot auth.json")?;
    let root: Value =
        serde_json::from_slice(&auth_json).context("failed to parse snapshot auth.json")?;
    let tokens = root
        .get("tokens")
        .and_then(Value::as_object)
        .context("auth.json did not contain tokens")?;
    let access_token = tokens
        .get("access_token")
        .and_then(Value::as_str)
        .filter(|value| !value.is_empty())
        .context("auth.json did not contain tokens.access_token")?
        .to_owned();
    let id_token = tokens
        .get("id_token")
        .and_then(Value::as_str)
        .filter(|value| !value.is_empty())
        .map(str::to_owned);
    let account_id = tokens
        .get("account_id")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
        .or_else(|| {
            id_token
                .as_deref()
                .and_then(|token| crate::identity::parse_identity_from_id_token(token).ok())
                .and_then(|identity| identity.workspace_id)
        });
    Ok(SnapshotAuth {
        access_token,
        refresh_token: tokens
            .get("refresh_token")
            .and_then(Value::as_str)
            .filter(|value| !value.is_empty())
            .map(str::to_owned),
        id_token,
        account_id,
        last_refresh: parse_last_refresh(root.get("last_refresh").and_then(Value::as_str))?,
        changed: false,
    })
}

/// Patch tokens/last_refresh in place so Codex fields like `auth_mode` survive write-back.
fn update_snapshot_auth(snapshot: &SnapshotBlob, auth: &SnapshotAuth) -> Result<SnapshotBlob> {
    let mut updated = snapshot.clone();
    let auth_index = updated
        .files
        .iter()
        .position(|file| file.name == "auth.json")
        .context("snapshot missing auth.json")?;
    let auth_json = STANDARD
        .decode(&updated.files[auth_index].bytes_base64)
        .context("failed to decode snapshot auth.json")?;
    let mut root: Value =
        serde_json::from_slice(&auth_json).context("failed to parse snapshot auth.json")?;
    let tokens = root
        .as_object_mut()
        .context("auth.json root must be an object")?
        .entry("tokens")
        .or_insert_with(|| Value::Object(Map::new()));
    let tokens = tokens
        .as_object_mut()
        .context("auth.json tokens must be an object")?;
    tokens.insert(
        "access_token".to_owned(),
        Value::String(auth.access_token.clone()),
    );
    if let Some(refresh_token) = &auth.refresh_token {
        tokens.insert(
            "refresh_token".to_owned(),
            Value::String(refresh_token.clone()),
        );
    }
    if let Some(id_token) = &auth.id_token {
        tokens.insert("id_token".to_owned(), Value::String(id_token.clone()));
    }
    if let Some(account_id) = &auth.account_id {
        tokens.insert("account_id".to_owned(), Value::String(account_id.clone()));
    }
    if let Some(last_refresh) = auth.last_refresh {
        root.as_object_mut()
            .context("auth.json root must be an object")?
            .insert(
                "last_refresh".to_owned(),
                Value::String(format_last_refresh(last_refresh)),
            );
    }
    updated.files[auth_index].bytes_base64 = STANDARD
        .encode(serde_json::to_vec_pretty(&root).context("failed to encode refreshed auth.json")?);
    Ok(updated)
}

fn fetch_usage_response(access_token: &str, account_id: Option<&str>) -> Result<UsageResponse> {
    let mut request = ureq::get(USAGE_ENDPOINT)
        .header("Authorization", &format!("Bearer {access_token}"))
        .header("User-Agent", "codex-roster")
        .config()
        .http_status_as_error(false)
        .timeout_global(Some(std::time::Duration::from_secs(5)))
        .build();
    if let Some(account_id) = account_id {
        request = request.header("ChatGPT-Account-Id", account_id);
    }
    let mut response = request.call().context("failed to query Codex usage")?;
    let status = response.status();
    if status == 401 {
        bail!("usage authentication failed (401)");
    }
    if status == 403 {
        let body = response.body_mut().read_to_string().unwrap_or_default();
        bail!("usage access forbidden (403): {body}");
    }
    if status.as_u16() >= 400 {
        let body = response.body_mut().read_to_string().unwrap_or_default();
        bail!("usage request failed with {status}: {body}");
    }
    response
        .body_mut()
        .read_json::<UsageResponse>()
        .context("failed to decode Codex usage response")
}

fn fetch_reset_credit_details(
    access_token: &str,
    account_id: Option<&str>,
) -> Result<ResetCreditDetailsResponse> {
    let mut request = ureq::get(RESET_CREDITS_ENDPOINT)
        .header("Authorization", &format!("Bearer {access_token}"))
        .header("User-Agent", "codex-roster")
        .config()
        .http_status_as_error(false)
        .timeout_global(Some(std::time::Duration::from_secs(5)))
        .build();
    if let Some(account_id) = account_id {
        request = request.header("ChatGPT-Account-Id", account_id);
    }
    let mut response = request
        .call()
        .context("failed to query Codex banked resets")?;
    let status = response.status();
    if status.as_u16() >= 400 {
        let body = response.body_mut().read_to_string().unwrap_or_default();
        bail!("banked reset request failed with {status}: {body}");
    }
    response
        .body_mut()
        .read_json::<ResetCreditDetailsResponse>()
        .context("failed to decode Codex banked reset response")
}

fn fetch_workspace_remaining_balance(
    access_token: &str,
    account_id: &str,
) -> Result<WorkspaceBalanceResponse> {
    let endpoint = format!(
        "{WORKSPACE_BALANCE_ENDPOINT_PREFIX}{}/remaining_balance",
        percent_encode_path_segment(account_id)
    );
    let mut response = ureq::get(&endpoint)
        .header("Authorization", &format!("Bearer {access_token}"))
        .header("User-Agent", "codex-roster")
        .header("ChatGPT-Account-Id", account_id)
        .config()
        .http_status_as_error(false)
        .timeout_global(Some(std::time::Duration::from_secs(5)))
        .build()
        .call()
        .context("failed to query Codex workspace balance")?;
    let status = response.status();
    if status.as_u16() >= 400 {
        bail!("workspace balance request failed with {status}");
    }
    response
        .body_mut()
        .read_json::<WorkspaceBalanceResponse>()
        .context("failed to decode Codex workspace balance response")
}

/// Encode a path segment: keep unreserved characters, percent-encode the rest.
fn percent_encode_path_segment(value: &str) -> String {
    let mut encoded = String::with_capacity(value.len());
    for byte in value.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                encoded.push(byte as char)
            }
            _ => encoded.push_str(&format!("%{byte:02X}")),
        }
    }
    encoded
}

fn needs_proactive_refresh(auth: &SnapshotAuth) -> bool {
    if auth.refresh_token.as_deref().is_none_or(str::is_empty) {
        return false;
    }
    let now = OffsetDateTime::now_utc();
    if let Some(expires_at) = access_token_expires_at(&auth.access_token) {
        return expires_at <= now + *ACCESS_TOKEN_REFRESH_SKEW;
    }
    match auth.last_refresh {
        Some(last_refresh) => now - last_refresh >= *TOKEN_REFRESH_INTERVAL,
        // Mirror Codex: without JWT exp and without last_refresh, do not force a refresh.
        None => false,
    }
}

fn should_refresh_after_error(error: &anyhow::Error, auth: &SnapshotAuth) -> bool {
    if auth.refresh_token.as_deref().is_none_or(str::is_empty) {
        return false;
    }
    format!("{error:#}").contains("authentication failed (401)")
}

fn is_transient_refresh_error(error: &anyhow::Error) -> bool {
    let rendered = format!("{error:#}").to_ascii_lowercase();
    !usage_error_requires_login(&rendered)
        && (rendered.contains("timed out")
            || rendered.contains("timeout")
            || rendered.contains("connection")
            || rendered.contains("dns")
            || rendered.contains("temporarily")
            || rendered.contains("503")
            || rendered.contains("502")
            || rendered.contains("429"))
}

fn refresh_auth(auth: &SnapshotAuth) -> Result<SnapshotAuth> {
    let _guard = TOKEN_REFRESH_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let refresh_token = auth
        .refresh_token
        .as_deref()
        .filter(|value| !value.is_empty())
        .context("snapshot refresh token missing")?;
    let payload = serde_json::json!({
        "client_id": CHATGPT_CLIENT_ID,
        "grant_type": "refresh_token",
        "refresh_token": refresh_token,
        "scope": "openid profile email"
    });
    let payload_json =
        serde_json::to_string(&payload).context("failed to encode refresh payload")?;
    let mut response = ureq::post(REFRESH_ENDPOINT)
        .header("Content-Type", "application/json")
        .config()
        .http_status_as_error(false)
        .timeout_global(Some(std::time::Duration::from_secs(5)))
        .build()
        .send(&payload_json)
        .context("failed to refresh Codex auth tokens")?;
    let status = response.status();
    if status.as_u16() >= 400 {
        let body = response.body_mut().read_to_string().unwrap_or_default();
        bail!("token refresh failed with {status}: {body}");
    }
    let refreshed = response
        .body_mut()
        .read_json::<RefreshResponse>()
        .context("failed to decode refreshed Codex tokens")?;
    Ok(SnapshotAuth {
        access_token: refreshed.access_token,
        refresh_token: refreshed
            .refresh_token
            .or_else(|| auth.refresh_token.clone()),
        id_token: refreshed.id_token.or_else(|| auth.id_token.clone()),
        account_id: auth.account_id.clone(),
        last_refresh: Some(OffsetDateTime::now_utc()),
        changed: true,
    })
}

fn refresh_source(source: UsageSource) -> UsageSource {
    match source {
        UsageSource::LiveAccessToken | UsageSource::LiveRefreshToken => {
            UsageSource::LiveRefreshToken
        }
        UsageSource::SavedAccessToken | UsageSource::SavedRefreshToken => {
            UsageSource::SavedRefreshToken
        }
    }
}

fn access_token_expires_at(access_token: &str) -> Option<OffsetDateTime> {
    let mut parts = access_token.split('.');
    let _header = parts.next()?;
    let payload = parts.next()?;
    if payload.is_empty() {
        return None;
    }
    let payload_bytes = URL_SAFE_NO_PAD
        .decode(payload)
        .or_else(|_| {
            let padding = "=".repeat((4 - payload.len() % 4) % 4);
            URL_SAFE_NO_PAD.decode(format!("{payload}{padding}"))
        })
        .ok()?;
    let claims: Value = serde_json::from_slice(&payload_bytes).ok()?;
    let exp = claims.get("exp")?.as_i64()?;
    OffsetDateTime::from_unix_timestamp(exp).ok()
}

fn subscription_active_until(id_token: Option<&str>) -> Option<OffsetDateTime> {
    let mut parts = id_token?.split('.');
    let _header = parts.next()?;
    let payload = parts.next()?;
    if payload.is_empty() {
        return None;
    }
    let payload_bytes = URL_SAFE_NO_PAD
        .decode(payload)
        .or_else(|_| {
            let padding = "=".repeat((4 - payload.len() % 4) % 4);
            URL_SAFE_NO_PAD.decode(format!("{payload}{padding}"))
        })
        .ok()?;
    let claims: Value = serde_json::from_slice(&payload_bytes).ok()?;
    claims
        .get("https://api.openai.com/auth")?
        .get("chatgpt_subscription_active_until")?
        .as_str()
        .and_then(|value| OffsetDateTime::parse(value, &Rfc3339).ok())
}

fn window_view(window: &UsageWindow) -> Result<UsageWindowView> {
    let reset_at = OffsetDateTime::from_unix_timestamp(window.reset_at)
        .map_err(|error| anyhow!("invalid reset timestamp {}: {error}", window.reset_at))?;
    Ok(UsageWindowView {
        used_percent: window.used_percent,
        remaining_percent: 100u8.saturating_sub(window.used_percent),
        reset_at,
    })
}

fn credits_view(
    credits: Option<UsageCredits>,
    credit_limit: Option<CreditLimitView>,
    workspace_balance: Option<f64>,
) -> Option<CreditsView> {
    match credits {
        Some(credits) => Some(CreditsView {
            has_credits: credits.has_credits,
            unlimited: credits.unlimited,
            balance: workspace_balance
                .map(|balance| balance.to_string())
                .or_else(|| credits.balance.as_ref().map(render_balance))
                .unwrap_or_default(),
            credit_limit,
        }),
        // A cap-only payload carries no `credits` block; still surface the
        // monthly limit so workspace accounts see their credit pool.
        None => credit_limit.map(|credit_limit| CreditsView {
            has_credits: false,
            unlimited: false,
            balance: String::new(),
            credit_limit: Some(credit_limit),
        }),
    }
}

fn render_balance(balance: &Value) -> String {
    match balance {
        Value::String(value) => value.clone(),
        Value::Number(number) => number.to_string(),
        _ => String::new(),
    }
}

/// Mirror upstream `codexCreditLimitSnapshot`: a usable cap requires a positive
/// limit; `used`/`remaining_percent`/`resets_at` tolerate partial payloads.
fn credit_limit_view(limit: &SpendControlLimit) -> Option<CreditLimitView> {
    let cap = limit.limit.filter(|limit| *limit > 0.0)?;
    let used = limit
        .used
        .or_else(|| {
            limit
                .remaining_percent
                .map(|remaining| cap * (100.0 - remaining.clamp(0.0, 100.0)) / 100.0)
        })
        .unwrap_or(0.0)
        .max(0.0);
    let remaining_percent = limit
        .remaining_percent
        .unwrap_or_else(|| 100.0 - used / cap * 100.0)
        .clamp(0.0, 100.0);
    let resets_at = limit
        .resets_at
        .filter(|value| *value > 0)
        .and_then(|value| OffsetDateTime::from_unix_timestamp(value).ok());
    Some(CreditLimitView {
        used: Some(used),
        limit: cap,
        remaining_percent,
        resets_at,
    })
}

fn normalize_plan_label(raw: Option<&str>) -> Option<String> {
    let normalized = raw?.replace(['-', '_'], " ");
    let normalized = normalized.trim().to_ascii_lowercase();
    if normalized.is_empty() {
        return None;
    }
    Some(match normalized.as_str() {
        "go" => "Go".to_owned(),
        "plus" => "Plus".to_owned(),
        "pro" => "Pro".to_owned(),
        "pro lite" => "Pro Lite".to_owned(),
        "free" => "Free".to_owned(),
        "team" => "Team".to_owned(),
        "business" => "Business".to_owned(),
        "enterprise" => "Enterprise".to_owned(),
        "edu" => "Edu".to_owned(),
        other => other
            .split_whitespace()
            .map(|word| {
                let mut chars = word.chars();
                match chars.next() {
                    Some(first) => {
                        let mut result = first.to_uppercase().collect::<String>();
                        result.push_str(chars.as_str());
                        result
                    }
                    None => String::new(),
                }
            })
            .collect::<Vec<_>>()
            .join(" "),
    })
}

fn merge_identity(base: &DisplayIdentity, fetched: Option<DisplayIdentity>) -> DisplayIdentity {
    let Some(fetched) = fetched else {
        return base.clone();
    };
    DisplayIdentity {
        email: fetched.email,
        subject: base.subject.clone(),
        name: base.name.clone(),
        plan_label: fetched.plan_label.or_else(|| base.plan_label.clone()),
        workspace_id: fetched.workspace_id.or_else(|| base.workspace_id.clone()),
        workspace_name: fetched
            .workspace_name
            .or_else(|| base.workspace_name.clone()),
    }
}

fn parse_last_refresh(value: Option<&str>) -> Result<Option<OffsetDateTime>> {
    value
        .map(|value| {
            OffsetDateTime::parse(value, &Rfc3339)
                .map_err(|error| anyhow!("failed to parse last_refresh {value:?}: {error}"))
        })
        .transpose()
}

fn format_last_refresh(value: OffsetDateTime) -> String {
    value
        .format(&Rfc3339)
        .unwrap_or_else(|_| value.unix_timestamp().to_string())
}
fn parse_luna_reserve(value: &Value) -> Option<LunaReserveView> {
    if let Some(arr) = value
        .get("additional_rate_limits")
        .and_then(Value::as_array)
    {
        for item in arr {
            let limit_name = item.get("limit_name").and_then(Value::as_str).unwrap_or("");
            let normal_model_slug = item
                .get("normal_model_slug")
                .and_then(Value::as_str)
                .unwrap_or("");
            if limit_name == "gpt-reserve" || normal_model_slug.contains("luna") {
                let rate_limit = item.get("rate_limit");
                let allowed = rate_limit
                    .and_then(|rl| rl.get("allowed"))
                    .map(|v| flexible_bool(Some(v)))
                    .unwrap_or(true);
                let primary_window = rate_limit.and_then(|rl| rl.get("primary_window"));
                let used_percent =
                    primary_window.and_then(|pw| flexible_u8(pw.get("used_percent")));
                let reset_at = primary_window
                    .and_then(|pw| flexible_i64(pw.get("reset_at")))
                    .and_then(|ts| OffsetDateTime::from_unix_timestamp(ts).ok());
                let model_slug = if !normal_model_slug.is_empty() {
                    Some(normal_model_slug.to_owned())
                } else {
                    Some("gpt-5.6-luna".to_owned())
                };
                return Some(LunaReserveView {
                    allowed,
                    used_percent,
                    reset_at,
                    model_slug,
                });
            }
        }
    }

    if let Some(upsell) = value.get("rate_limit_upsell") {
        let banner_type = upsell
            .get("banner_type")
            .and_then(Value::as_str)
            .unwrap_or("");
        if banner_type == "luna_reserve" {
            let reset_at = flexible_i64(upsell.get("reset_at"))
                .and_then(|ts| OffsetDateTime::from_unix_timestamp(ts).ok());
            return Some(LunaReserveView {
                allowed: true,
                used_percent: None,
                reset_at,
                model_slug: Some("gpt-5.6-luna".to_owned()),
            });
        }
    }

    None
}

/// Prove that an inactive saved account's OAuth grant still exists by always
/// attempting a refresh-token exchange (not only when the access token is near
/// expiry). On success, returns a snapshot with rotated tokens; on failure,
/// returns the refresh error so [`usage_error_message`] can classify
/// `invalid_grant` / session-ended as Login required.
///
/// Callers must only use this for **inactive saved** accounts. Live / active
/// Codex-owned sessions never take this path — refreshing a copy of the live
/// refresh token would invalidate the token still present in `~/.codex`.
pub fn prove_saved_session_refresh(snapshot: &SnapshotBlob) -> Result<SnapshotBlob> {
    prove_saved_session_refresh_with(snapshot, refresh_auth)
}

fn prove_saved_session_refresh_with<F>(snapshot: &SnapshotBlob, refresh: F) -> Result<SnapshotBlob>
where
    F: FnOnce(&SnapshotAuth) -> Result<SnapshotAuth>,
{
    let auth = snapshot_auth(snapshot)?;
    let refreshed = refresh(&auth)?;
    update_snapshot_auth(snapshot, &refreshed)
}

/// Ensure a saved snapshot carries a usable (non-expired) access token before it
/// is restored into `~/.codex`. When the access token is near expiry and a
/// refresh token is present, rotate the tokens now and hand back the refreshed
/// snapshot so the caller can persist it and restore fresh auth.
///
/// This mirrors how Codex CLI and peer switchers refresh
/// during a switch: it lets Codex Desktop/CLI start from a valid access token
/// instead of running its own refresh, which can loop on `refresh_token_reused`
/// and force a login.
///
/// Returns `Ok(Some(refreshed))` only when a rotation happened and `Ok(None)`
/// when the snapshot is already fresh or has no refresh token. Any attempted
/// refresh failure aborts activation so neither a dead token nor a stale token
/// after a transient network failure can replace the working live session.
/// Never call this for the account that is currently live in `~/.codex`: Codex
/// owns that refresh token, and rotating it out from under a running session is
/// exactly the desync that forces re-login.
pub fn refresh_snapshot_if_access_token_stale(
    snapshot: &SnapshotBlob,
) -> Result<Option<SnapshotBlob>> {
    refresh_snapshot_if_access_token_stale_with(snapshot, refresh_auth)
}

fn refresh_snapshot_if_access_token_stale_with<F>(
    snapshot: &SnapshotBlob,
    refresh: F,
) -> Result<Option<SnapshotBlob>>
where
    F: FnOnce(&SnapshotAuth) -> Result<SnapshotAuth>,
{
    let auth = snapshot_auth(snapshot)?;
    if !needs_proactive_refresh(&auth) {
        return Ok(None);
    }
    match refresh(&auth) {
        Ok(refreshed) => Ok(Some(update_snapshot_auth(snapshot, &refreshed)?)),
        Err(error) => Err(error).context(
            "selected account could not be refreshed safely; the current session was left unchanged",
        ),
    }
}

pub fn usage_target_from_snapshot(
    environment: EnvironmentKind,
    snapshot: SnapshotBlob,
    source: UsageSource,
    allow_refresh: bool,
) -> Result<UsageTarget> {
    let auth_file = snapshot
        .files
        .iter()
        .find(|file| file.name == "auth.json")
        .context("snapshot missing auth.json")?;
    let auth_json = STANDARD
        .decode(&auth_file.bytes_base64)
        .context("failed to decode snapshot auth.json")?;
    let identity = parse_identity_from_auth_json(&auth_json)?;
    Ok(UsageTarget {
        environment,
        identity,
        snapshot,
        source,
        allow_refresh,
    })
}

#[cfg(test)]
mod tests {
    use anyhow::anyhow;
    use base64::engine::general_purpose::STANDARD;
    use serde_json::json;

    use super::*;
    use crate::model::{SNAPSHOT_SCHEMA_VERSION, SnapshotFile};

    fn jwt_with_exp(exp: i64) -> String {
        let header = URL_SAFE_NO_PAD.encode(r#"{"alg":"none"}"#);
        let payload = URL_SAFE_NO_PAD.encode(format!(r#"{{"exp":{exp}}}"#));
        format!("{header}.{payload}.")
    }

    fn auth_snapshot(auth: Value) -> SnapshotBlob {
        SnapshotBlob {
            schema_version: SNAPSHOT_SCHEMA_VERSION,
            files: vec![SnapshotFile {
                name: "auth.json".to_owned(),
                bytes_base64: STANDARD.encode(auth.to_string()),
            }],
        }
    }

    #[test]
    fn reused_refresh_token_error_is_login_required() {
        let error = anyhow!(
            "token refresh failed with 400 Bad Request: {{\"error\":\"invalid_grant\",\"error_description\":\"Your access token could not be refreshed because your refresh token was already used. Please log out and sign in again.\"}}"
        );
        let message = usage_error_message(&error);

        assert_eq!(usage_error_label(&message), "Login required");
        assert!(message.contains("Log in with this account again"));
        assert!(usage_error_blocks_activation(&message));
    }

    #[test]
    fn invalidated_refresh_token_is_login_required() {
        let error = anyhow!(
            "{}",
            r#"token refresh failed with 401 Unauthorized: {"error":{"message":"Your session has ended. Please log in again.","code":"refresh_token_invalidated"}}"#
        );

        assert!(usage_error_requires_login(&format!("{error:#}")));
        assert_eq!(
            usage_error_label(&usage_error_message(&error)),
            "Login required"
        );
    }

    #[test]
    fn plain_usage_401_does_not_claim_the_saved_session_was_revoked() {
        let error = anyhow!("usage authentication failed (401)");
        let message = usage_error_message(&error);

        assert!(!usage_error_requires_login(&format!("{error:#}")));
        assert_eq!(usage_error_label(&message), "Usage unavailable");
        assert!(message.contains("[access_token_unauthorized]"));
        assert!(!usage_error_blocks_activation(&message));
        assert!(usage_error_is_deferred_access_token_refresh(&message));
    }

    #[test]
    fn undecryptable_snapshot_requires_local_recovery_not_login() {
        let error = anyhow!(
            "failed to decrypt snapshot /x/y.snapshot: could not decrypt local snapshot: Decryption failed"
        );

        assert!(!usage_error_requires_login(&format!("{error:#}")));
        assert!(usage_error_requires_local_recovery(&format!("{error:#}")));
        assert!(usage_error_blocks_activation(&format!("{error:#}")));
        assert_eq!(
            usage_error_label(&usage_error_message(&error)),
            "Local recovery required"
        );
    }

    #[test]
    fn non_auth_usage_error_stays_usage_unavailable() {
        let message = usage_error_message(&anyhow!("failed to query Codex usage"));

        assert_eq!(usage_error_label(&message), "Usage unavailable");
        assert_eq!(message, "Usage unavailable: failed to query Codex usage");
        assert!(!usage_error_blocks_activation(&message));
    }

    #[test]
    fn detailed_banked_resets_preserve_count_and_expiry() {
        let details: ResetCreditDetailsResponse = serde_json::from_value(json!({
            "available_count": 2,
            "credits": [{
                "id": "credit-1",
                "reset_type": "codex_rate_limits",
                "status": "available",
                "granted_at": "2026-08-22T00:00:00Z",
                "expires_at": "2026-09-21T00:00:00Z",
                "title": "Full reset",
                "description": "Ready to redeem"
            }]
        }))
        .expect("details payload");

        let view = details
            .into_view(OffsetDateTime::now_utc())
            .expect("details view");

        assert_eq!(view.available_count, 2);
        let credits = view.credits.expect("detailed rows");
        assert_eq!(credits.len(), 1);
        assert_eq!(credits[0].status, "available");
        assert_eq!(
            credits[0].expires_at.map(|value| value.unix_timestamp()),
            Some(1_789_948_800)
        );
    }

    #[test]
    fn expired_banked_credits_are_not_counted_as_redeemable() {
        let details: ResetCreditDetailsResponse = serde_json::from_value(json!({
            "available_count": 0,
            "credits": [
                {
                    "id": "expired",
                    "reset_type": "codex_rate_limits",
                    "status": "available",
                    "granted_at": "2026-01-01T00:00:00Z",
                    "expires_at": "2026-01-02T00:00:00Z"
                },
                {
                    "id": "valid",
                    "reset_type": "codex_rate_limits",
                    "status": "available",
                    "granted_at": "2026-01-01T00:00:00Z",
                    "expires_at": "2099-01-01T00:00:00Z"
                }
            ]
        }))
        .expect("details payload");

        let view = details
            .into_view(OffsetDateTime::now_utc())
            .expect("details view");
        // Only the unexpired row counts; the expired one must not make the UI
        // wait for a reset that can no longer be redeemed (audit Q6).
        assert_eq!(view.available_count, 1);
    }

    #[test]
    fn detailed_banked_resets_prefer_taller_available_credit_list() {
        let details: ResetCreditDetailsResponse = serde_json::from_value(json!({
            "available_count": 1,
            "credits": [
                {
                    "id": "credit-1",
                    "reset_type": "codex_rate_limits",
                    "status": "available",
                    "granted_at": "2026-08-22T00:00:00Z",
                    "expires_at": "2099-09-21T00:00:00Z"
                },
                {
                    "id": "credit-2",
                    "reset_type": "codex_rate_limits",
                    "status": "available",
                    "granted_at": "2026-08-23T00:00:00Z",
                    "expires_at": "2099-09-22T00:00:00Z"
                },
                {
                    "id": "credit-3",
                    "reset_type": "codex_rate_limits",
                    "status": "redeemed",
                    "granted_at": "2026-07-01T00:00:00Z",
                    "expires_at": null
                }
            ]
        }))
        .expect("details payload");

        let view = details
            .into_view(OffsetDateTime::now_utc())
            .expect("details view");
        assert_eq!(view.available_count, 2);
    }

    #[test]
    fn usage_banked_reset_count_survives_missing_details() {
        let response: UsageResponse = serde_json::from_value(json!({
            "rate_limit_reset_credits": { "available_count": 3 }
        }))
        .expect("usage payload");

        let view = response
            .into_view(UsageSource::LiveAccessToken, None, None, None)
            .expect("usage view");

        let resets = view.banked_resets.expect("banked reset summary");
        assert_eq!(resets.available_count, 3);
        assert!(resets.credits.is_none());
    }

    #[test]
    fn a_monthly_primary_window_is_not_labelled_five_hour() {
        let now = OffsetDateTime::now_utc();
        let five = UsageWindowView {
            used_percent: 0,
            remaining_percent: 100,
            reset_at: now + time::Duration::hours(4),
        };
        assert_eq!(super::primary_window_kind(&five, now), "five_hour");

        // Free/Go: the primary window resets weeks out, so it is the monthly
        // limit, not a 5-hour window (calling it "5h" was the bug).
        let monthly = UsageWindowView {
            used_percent: 100,
            remaining_percent: 0,
            reset_at: now + time::Duration::days(30),
        };
        assert_eq!(super::primary_window_kind(&monthly, now), "monthly");

        let weekly = UsageWindowView {
            used_percent: 10,
            remaining_percent: 90,
            reset_at: now + time::Duration::days(6),
        };
        assert_eq!(super::primary_window_kind(&weekly, now), "weekly");
    }

    #[test]
    fn usage_keeps_five_hour_and_weekly_windows_distinct() {
        let response: UsageResponse = serde_json::from_value(json!({
            "rate_limit": {
                "primary_window": {
                    "used_percent": 25,
                    "reset_at": 1_893_456_000_i64
                },
                "secondary_window": {
                    "used_percent": 60,
                    "reset_at": 1_893_888_000_i64
                }
            }
        }))
        .expect("usage payload");

        let view = response
            .into_view(UsageSource::LiveAccessToken, None, None, None)
            .expect("usage view");

        assert_eq!(
            view.five_hour.expect("five-hour window").remaining_percent,
            75
        );
        assert_eq!(view.weekly.expect("weekly window").remaining_percent, 40);
    }

    #[test]
    fn reads_chatgpt_subscription_period_from_id_token() {
        let header = URL_SAFE_NO_PAD.encode(r#"{"alg":"none"}"#);
        let payload = URL_SAFE_NO_PAD.encode(
            json!({
                "https://api.openai.com/auth": {
                    "chatgpt_plan_type": "plus",
                    "chatgpt_subscription_active_until": "2026-09-25T10:31:08+00:00"
                }
            })
            .to_string(),
        );
        let token = format!("{header}.{payload}.");

        assert_eq!(
            subscription_active_until(Some(&token)).map(|value| value.unix_timestamp()),
            Some(1_790_332_268)
        );
        assert!(subscription_active_until(Some("invalid-token")).is_none());
        assert!(subscription_active_until(None).is_none());
    }

    #[test]
    fn forbidden_usage_does_not_require_login_or_refresh() {
        let error = anyhow!("usage access forbidden (403): account is not eligible");
        let auth = SnapshotAuth {
            access_token: "access".to_owned(),
            refresh_token: Some("refresh".to_owned()),
            id_token: None,
            account_id: None,
            last_refresh: None,
            changed: false,
        };

        assert!(!usage_error_requires_login(&format!("{error:#}")));
        assert!(!should_refresh_after_error(&error, &auth));
        assert_eq!(
            usage_error_label(&usage_error_message(&error)),
            "Usage unavailable"
        );
    }

    #[test]
    fn refresh_write_back_preserves_auth_mode_and_extra_fields() {
        let snapshot = auth_snapshot(json!({
            "auth_mode": "chatgpt",
            "tokens": {
                "id_token": "id",
                "access_token": "old-access",
                "refresh_token": "old-refresh",
                "account_id": "acct"
            },
            "last_refresh": "2026-01-01T00:00:00Z",
            "custom_extension": {"keep": true}
        }));
        let updated = update_snapshot_auth(
            &snapshot,
            &SnapshotAuth {
                access_token: "new-access".to_owned(),
                refresh_token: Some("new-refresh".to_owned()),
                id_token: Some("new-id".to_owned()),
                account_id: Some("acct".to_owned()),
                last_refresh: Some(OffsetDateTime::UNIX_EPOCH),
                changed: true,
            },
        )
        .expect("update");
        let auth_json = STANDARD
            .decode(
                &updated
                    .files
                    .iter()
                    .find(|file| file.name == "auth.json")
                    .expect("auth")
                    .bytes_base64,
            )
            .expect("decode");
        let root: Value = serde_json::from_slice(&auth_json).expect("json");
        assert_eq!(root["auth_mode"], "chatgpt");
        assert_eq!(root["custom_extension"]["keep"], true);
        assert_eq!(root["tokens"]["access_token"], "new-access");
        assert_eq!(root["tokens"]["refresh_token"], "new-refresh");
        assert_eq!(root["tokens"]["id_token"], "new-id");
    }

    #[test]
    fn proactive_refresh_uses_access_token_near_expiry_window() {
        let soon = OffsetDateTime::now_utc() + Duration::minutes(2);
        let auth = SnapshotAuth {
            access_token: jwt_with_exp(soon.unix_timestamp()),
            refresh_token: Some("refresh".to_owned()),
            id_token: None,
            account_id: None,
            last_refresh: Some(OffsetDateTime::now_utc()),
            changed: false,
        };
        assert!(needs_proactive_refresh(&auth));
    }

    #[test]
    fn proactive_refresh_uses_eight_day_stale_last_refresh() {
        let auth = SnapshotAuth {
            access_token: "not-a-jwt".to_owned(),
            refresh_token: Some("refresh".to_owned()),
            id_token: None,
            account_id: None,
            last_refresh: Some(OffsetDateTime::now_utc() - Duration::days(9)),
            changed: false,
        };
        assert!(needs_proactive_refresh(&auth));
    }

    #[test]
    fn deactivated_accounts_are_terminal_not_retryable() {
        // The exact text ChatGPT Desktop surfaces for a deleted account.
        let desktop = "error usage authentication failed (401): account_deactivated";
        assert!(super::usage_error_account_deactivated(desktop));
        assert!(super::usage_error_account_deactivated(
            "You do not have an account because it has been deleted or deactivated."
        ));
        assert!(!super::usage_error_account_deactivated(
            "Usage unavailable [access_token_unauthorized]: OpenAI rejected the current access token"
        ));
        // Terminal: never a switch candidate, never mass-probed.
        assert!(super::usage_error_blocks_activation(desktop));
        assert_eq!(super::usage_error_label(desktop), "Account deactivated");
        let message = super::usage_error_message(&anyhow::anyhow!("{desktop}"));
        assert!(message.contains("account_deactivated"), "{message}");
        assert!(message.contains("archive"), "{message}");
    }

    #[test]
    fn prove_saved_session_refresh_always_attempts_refresh_even_when_access_token_is_fresh() {
        let far = OffsetDateTime::now_utc() + Duration::days(1);
        let snapshot = auth_snapshot(json!({
            "tokens": {
                "access_token": jwt_with_exp(far.unix_timestamp()),
                "refresh_token": "refresh",
                "account_id": "acct"
            },
            "last_refresh": "2026-01-01T00:00:00Z"
        }));
        let mut refresh_calls = 0;

        let proven = prove_saved_session_refresh_with(&snapshot, |auth| {
            refresh_calls += 1;
            assert!(!needs_proactive_refresh(auth));
            Ok(SnapshotAuth {
                access_token: "proven-access".to_owned(),
                refresh_token: Some("proven-refresh".to_owned()),
                id_token: None,
                account_id: auth.account_id.clone(),
                last_refresh: Some(OffsetDateTime::now_utc()),
                changed: true,
            })
        })
        .expect("prove must refresh even with a fresh access token");

        assert_eq!(refresh_calls, 1);
        let auth = snapshot_auth(&proven).expect("proven auth");
        assert_eq!(auth.access_token, "proven-access");
        assert_eq!(auth.refresh_token.as_deref(), Some("proven-refresh"));
    }

    #[test]
    fn prove_saved_session_refresh_surfaces_refresh_failure_for_login_classification() {
        let far = OffsetDateTime::now_utc() + Duration::days(1);
        let snapshot = auth_snapshot(json!({
            "tokens": {
                "access_token": jwt_with_exp(far.unix_timestamp()),
                "refresh_token": "dead-refresh"
            }
        }));

        let error = prove_saved_session_refresh_with(&snapshot, |_| {
            Err(anyhow!(
                "{}",
                r#"token refresh failed with 401 Unauthorized: {"error":{"message":"Your session has ended. Please log in again.","code":"refresh_token_invalidated"}}"#
            ))
        })
        .expect_err("dead grant must surface");

        let message = usage_error_message(&error);
        assert_eq!(usage_error_label(&message), "Login required");
        assert!(message.contains("[server_session_revoked]"));
        assert!(usage_error_blocks_activation(&message));
        assert!(usage_error_is_definite_login_required(&format!(
            "{error:#}"
        )));
    }

    #[test]
    fn transient_refresh_failure_is_not_definite_login_required() {
        let transient = anyhow!(
            "token refresh failed: connection reset while contacting refresh token endpoint"
        );
        assert!(
            !usage_error_is_definite_login_required(&format!("{transient:#}")),
            "broad 'refresh token' mention must not sticky-lock accounts"
        );
        // Prove soft-fail stores the deferred AT marker (not usage_error_message,
        // whose broader classifier still treats some refresh wording as login).
        let soft = deferred_access_token_unauthorized_message();
        assert!(usage_error_is_deferred_access_token_refresh(&soft));
        assert!(!usage_error_blocks_activation(&soft));
    }

    #[test]
    fn invalid_grant_refresh_failure_is_definite_login_required() {
        let dead =
            anyhow!("token refresh failed with 400: invalid_grant: refresh token was already used");
        assert!(usage_error_is_definite_login_required(&format!("{dead:#}")));
        let message = usage_error_message(&dead);
        assert_eq!(usage_error_label(&message), "Login required");
        assert!(usage_error_blocks_activation(&message));
    }

    #[test]
    fn refresh_on_restore_skips_snapshot_with_valid_access_token() {
        let far = OffsetDateTime::now_utc() + Duration::days(1);
        let snapshot = auth_snapshot(json!({
            "tokens": {
                "access_token": jwt_with_exp(far.unix_timestamp()),
                "refresh_token": "refresh",
                "account_id": "acct"
            }
        }));

        assert!(
            refresh_snapshot_if_access_token_stale(&snapshot)
                .expect("refresh check")
                .is_none()
        );
    }

    #[test]
    fn refresh_on_restore_skips_snapshot_without_refresh_token() {
        let soon = OffsetDateTime::now_utc() + Duration::minutes(1);
        let snapshot = auth_snapshot(json!({
            "tokens": {
                "access_token": jwt_with_exp(soon.unix_timestamp())
            }
        }));

        assert!(
            refresh_snapshot_if_access_token_stale(&snapshot)
                .expect("refresh check")
                .is_none()
        );
    }

    #[test]
    fn refresh_on_restore_aborts_on_invalid_refresh_token() {
        let soon = OffsetDateTime::now_utc() + Duration::minutes(1);
        let snapshot = auth_snapshot(json!({
            "tokens": {
                "access_token": jwt_with_exp(soon.unix_timestamp()),
                "refresh_token": "already-consumed"
            }
        }));

        let error = refresh_snapshot_if_access_token_stale_with(&snapshot, |_| {
            Err(anyhow!(
                "token refresh failed: invalid_grant refresh token was already used"
            ))
        })
        .expect_err("hard auth failure must abort activation");

        assert!(format!("{error:#}").contains("current session was left unchanged"));
    }

    #[test]
    fn refresh_on_restore_aborts_on_transient_network_error() {
        let soon = OffsetDateTime::now_utc() + Duration::minutes(1);
        let snapshot = auth_snapshot(json!({
            "tokens": {
                "access_token": jwt_with_exp(soon.unix_timestamp()),
                "refresh_token": "refresh"
            }
        }));

        let error = refresh_snapshot_if_access_token_stale_with(&snapshot, |_| {
            Err(anyhow!("connection timed out while refreshing tokens"))
        })
        .expect_err("a stale token must never be restored after refresh failure");

        assert!(format!("{error:#}").contains("current session was left unchanged"));
    }

    #[test]
    fn usage_windows_accept_numeric_strings_and_floats() {
        let response: UsageResponse = serde_json::from_value(json!({
            "rate_limit": {
                "primary_window": {
                    "used_percent": "25.9",
                    "reset_at": "1893456000"
                },
                "secondary_window": {
                    "used_percent": 60.7,
                    "reset_at": 1_893_888_000.0
                }
            }
        }))
        .expect("usage payload");

        let view = response
            .into_view(UsageSource::LiveAccessToken, None, None, None)
            .expect("usage view");

        assert_eq!(view.five_hour.expect("five-hour window").used_percent, 25);
        assert_eq!(view.weekly.expect("weekly window").used_percent, 60);
    }

    #[test]
    fn malformed_primary_window_does_not_discard_weekly() {
        let response: UsageResponse = serde_json::from_value(json!({
            "rate_limit": {
                "primary_window": { "used_percent": "high", "reset_at": "soon" },
                "secondary_window": {
                    "used_percent": 60,
                    "reset_at": 1_893_888_000_i64
                }
            }
        }))
        .expect("usage payload");

        let view = response
            .into_view(UsageSource::LiveAccessToken, None, None, None)
            .expect("usage view");

        assert!(view.five_hour.is_none());
        assert_eq!(view.weekly.expect("weekly window").remaining_percent, 40);
    }

    #[test]
    fn malformed_optional_blocks_do_not_fail_the_response() {
        let response: UsageResponse = serde_json::from_value(json!({
            "email": "ada@example.com",
            "plan_type": "pro",
            "rate_limit": "garbage",
            "credits": 42,
            "rate_limit_reset_credits": {"available_count": "many"},
            "additional_rate_limits": [{"rate_limit": {"primary_window": null}}]
        }))
        .expect("usage payload");

        let view = response
            .into_view(UsageSource::LiveAccessToken, None, None, None)
            .expect("usage view");

        assert!(view.five_hour.is_none());
        assert!(view.weekly.is_none());
        assert!(view.credits.is_none());
        assert!(view.banked_resets.is_none());
        assert_eq!(view.plan_label.as_deref(), Some("Pro"));
    }

    #[test]
    fn credits_without_balance_are_unread_not_zero() {
        let response: UsageResponse = serde_json::from_value(json!({
            "account_id": "acct-workspace",
            "credits": { "has_credits": true, "unlimited": false }
        }))
        .expect("usage payload");

        assert!(response.needs_workspace_balance());
        assert_eq!(
            response.workspace_balance_account_id(Some("acct-workspace")),
            Some("acct-workspace".to_owned())
        );
        assert_eq!(
            response.workspace_balance_account_id(Some("acct-other")),
            None
        );

        let view = response
            .into_view(UsageSource::LiveAccessToken, None, None, None)
            .expect("usage view");
        let credits = view.credits.expect("credits view");
        assert!(credits.has_credits);
        assert!(credits.balance.is_empty());
    }

    #[test]
    fn workspace_balance_fills_missing_credit_balance() {
        let response: UsageResponse = serde_json::from_value(json!({
            "account_id": "acct-workspace",
            "credits": { "has_credits": true, "unlimited": false }
        }))
        .expect("usage payload");

        let view = response
            .into_view(UsageSource::LiveAccessToken, None, None, Some(37.5))
            .expect("usage view");

        assert_eq!(view.credits.expect("credits view").balance, "37.5");
    }

    #[test]
    fn workspace_balance_response_accepts_string_and_rejects_garbage() {
        let parsed: WorkspaceBalanceResponse = serde_json::from_value(json!({
            "balance": " 42.5 "
        }))
        .expect("string balance");
        assert_eq!(parsed.balance, Some(42.5));

        let negative: WorkspaceBalanceResponse = serde_json::from_value(json!({
            "balance": -3
        }))
        .expect("negative balance");
        assert_eq!(negative.balance, Some(0.0));

        let missing: WorkspaceBalanceResponse =
            serde_json::from_value(json!({"other": 1})).expect("missing balance");
        assert_eq!(missing.balance, None);
    }

    #[test]
    fn individual_limit_surfaces_monthly_credit_cap() {
        let response: UsageResponse = serde_json::from_value(json!({
            "spend_control": {
                "individual_limit": {
                    "limit": "1000",
                    "used": 250.5,
                    "remaining_percent": "74.95",
                    "resets_at": 1_893_888_000_i64
                }
            }
        }))
        .expect("usage payload");

        let view = response
            .into_view(UsageSource::LiveAccessToken, None, None, None)
            .expect("usage view");

        let credits = view.credits.expect("cap-only credits view");
        assert!(!credits.has_credits);
        let limit = credits.credit_limit.expect("credit limit");
        assert_eq!(limit.limit, 1000.0);
        assert_eq!(limit.used, Some(250.5));
        assert_eq!(limit.remaining_percent, 74.95);
        assert_eq!(
            limit.resets_at.map(|value| value.unix_timestamp()),
            Some(1_893_888_000)
        );
    }

    #[test]
    fn individual_limit_derives_used_from_remaining_percent() {
        let response: UsageResponse = serde_json::from_value(json!({
            "rate_limit": {
                "primary_window": { "used_percent": 10, "reset_at": 1_893_456_000_i64 },
                "individualLimit": { "limit": 500, "remainingPercent": 60 }
            }
        }))
        .expect("usage payload");

        let view = response
            .into_view(UsageSource::LiveAccessToken, None, None, None)
            .expect("usage view");

        let limit = view
            .credits
            .expect("credits view")
            .credit_limit
            .expect("credit limit");
        assert_eq!(limit.used, Some(200.0));
    }

    #[test]
    fn percent_encode_path_segment_keeps_unreserved_only() {
        assert_eq!(percent_encode_path_segment("acct-123_ok"), "acct-123_ok");
        assert_eq!(
            percent_encode_path_segment("a/b?c#d%e"),
            "a%2Fb%3Fc%23d%25e"
        );
    }

    #[test]
    fn fresh_session_without_jwt_exp_skips_proactive_refresh() {
        let auth = SnapshotAuth {
            access_token: "not-a-jwt".to_owned(),
            refresh_token: Some("refresh".to_owned()),
            id_token: None,
            account_id: None,
            last_refresh: Some(OffsetDateTime::now_utc() - Duration::days(1)),
            changed: false,
        };
        assert!(!needs_proactive_refresh(&auth));
    }

    #[test]
    fn parses_luna_reserve_from_additional_rate_limits_and_upsell() {
        let response: UsageResponse = serde_json::from_value(json!({
            "additional_rate_limits": [
                {
                    "limit_name": "gpt-reserve",
                    "normal_model_slug": "gpt-5.6-luna",
                    "rate_limit": {
                        "allowed": true,
                        "primary_window": {
                            "used_percent": 0,
                            "reset_at": 1_790_220_153_i64
                        }
                    }
                }
            ],
            "rate_limit_upsell": {
                "banner_type": "luna_reserve"
            }
        }))
        .expect("usage payload");

        let view = response
            .into_view(UsageSource::LiveAccessToken, None, None, None)
            .expect("usage view");

        let luna = view.luna_reserve.expect("luna reserve view");
        assert!(luna.allowed);
        assert_eq!(luna.used_percent, Some(0));
        assert_eq!(luna.model_slug.as_deref(), Some("gpt-5.6-luna"));
        assert!(luna.reset_at.is_some());
    }
}
