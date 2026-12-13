use serde::{Deserialize, Serialize};
use time::OffsetDateTime;
use uuid::Uuid;

pub const SNAPSHOT_SCHEMA_VERSION: u32 = 1;
pub const METADATA_SCHEMA_VERSION: u32 = 1;
pub const AUTH_FILES: [&str; 2] = ["auth.json", "cap_sid"];

#[derive(Clone, Copy, Debug, Default, Serialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "snake_case")]
pub enum AiProvider {
    #[default]
    OpenAi,
    Claude,
    Cursor,
    Grok,
}

impl<'de> Deserialize<'de> for AiProvider {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let value = String::deserialize(deserializer)?;
        match value.trim().to_ascii_lowercase().as_str() {
            "open_ai" | "openai" | "codex" => Ok(Self::OpenAi),
            "claude" | "anthropic" => Ok(Self::Claude),
            "cursor" => Ok(Self::Cursor),
            "grok" | "grok_build" | "xai" => Ok(Self::Grok),
            _ => Err(serde::de::Error::unknown_variant(
                &value,
                &["open_ai", "claude", "cursor", "grok"],
            )),
        }
    }
}

impl std::fmt::Display for AiProvider {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::OpenAi => "OpenAI / Codex",
            Self::Claude => "Claude Code",
            Self::Cursor => "Cursor",
            Self::Grok => "Grok Build",
        })
    }
}

impl AiProvider {
    pub const ALL: [Self; 4] = [Self::OpenAi, Self::Claude, Self::Cursor, Self::Grok];

    pub const fn slug(self) -> &'static str {
        match self {
            Self::OpenAi => "open_ai",
            Self::Claude => "claude",
            Self::Cursor => "cursor",
            Self::Grok => "grok",
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum EnvironmentKind {
    Windows,
    Wsl,
    Linux,
    Macos,
}

impl std::fmt::Display for EnvironmentKind {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let value = match self {
            Self::Windows => "windows",
            Self::Wsl => "wsl",
            Self::Linux => "linux",
            Self::Macos => "macos",
        };
        f.write_str(value)
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct SnapshotBlob {
    pub schema_version: u32,
    pub files: Vec<SnapshotFile>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct SnapshotFile {
    pub name: String,
    pub bytes_base64: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq, Eq)]
pub struct DisplayIdentity {
    pub email: String,
    pub subject: Option<String>,
    pub name: Option<String>,
    pub plan_label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_name: Option<String>,
}

pub(crate) fn normalized_workspace_id(value: Option<&str>) -> Option<&str> {
    value.map(str::trim).filter(|value| !value.is_empty())
}

pub(crate) fn plan_workspace_band(plan_label: Option<&str>) -> Option<&'static str> {
    let normalized = plan_label?.replace(['-', '_'], " ");
    let normalized = normalized.trim().to_ascii_lowercase();
    if normalized.is_empty() {
        return None;
    }
    match normalized.as_str() {
        "free" | "go" | "plus" | "pro" | "pro lite" => Some("personal"),
        "business" => Some("business"),
        "team" => Some("team"),
        "enterprise" => Some("enterprise"),
        "edu" | "k12" => Some("edu"),
        _ => None,
    }
}

impl DisplayIdentity {
    pub fn matches(&self, other: &Self) -> bool {
        let user_matches = match (&self.subject, &other.subject) {
            (Some(left), Some(right)) => left == right,
            _ => self.email.eq_ignore_ascii_case(&other.email),
        };
        if !user_matches {
            return false;
        }
        match (
            normalized_workspace_id(self.workspace_id.as_deref()),
            normalized_workspace_id(other.workspace_id.as_deref()),
        ) {
            (Some(left), Some(right)) => left == right,
            _ => match (
                plan_workspace_band(self.plan_label.as_deref()),
                plan_workspace_band(other.plan_label.as_deref()),
            ) {
                (Some(left), Some(right)) => left == right,
                _ => true,
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{AiProvider, DisplayIdentity, EnvironmentKind, SavedAccountMetadata};

    fn identity(email: &str, subject: Option<&str>) -> DisplayIdentity {
        DisplayIdentity {
            email: email.to_owned(),
            subject: subject.map(str::to_owned),
            name: None,
            plan_label: None,
            workspace_id: None,
            workspace_name: None,
        }
    }

    fn workspace_identity(
        email: &str,
        subject: Option<&str>,
        workspace_id: Option<&str>,
    ) -> DisplayIdentity {
        DisplayIdentity {
            workspace_id: workspace_id.map(str::to_owned),
            ..identity(email, subject)
        }
    }

    #[test]
    fn matches_falls_back_to_email_when_either_subject_is_missing() {
        assert!(
            identity("person@example.com", Some("sub-1"))
                .matches(&identity("PERSON@example.com", None))
        );
        assert!(
            identity("person@example.com", None)
                .matches(&identity("PERSON@example.com", Some("sub-1")))
        );
        assert!(
            identity("person@example.com", None).matches(&identity("PERSON@example.com", None))
        );
        assert!(
            !identity("person@example.com", Some("sub-1"))
                .matches(&identity("other@example.com", None))
        );
    }

    #[test]
    fn matches_distinguishes_distinct_workspaces_for_same_subject() {
        let personal = workspace_identity("person@example.com", Some("sub-1"), Some("ws-personal"));
        let business = workspace_identity("person@example.com", Some("sub-1"), Some("ws-business"));
        let same_business =
            workspace_identity("person@example.com", Some("sub-1"), Some("ws-business"));
        let legacy_none = workspace_identity("person@example.com", Some("sub-1"), None);

        assert!(!personal.matches(&business));
        assert!(business.matches(&same_business));
        assert!(business.matches(&legacy_none));
        assert!(legacy_none.matches(&personal));
    }

    #[test]
    fn matches_separates_free_team_and_business_bands_when_workspace_id_missing() {
        let free = DisplayIdentity {
            plan_label: Some("Free".to_owned()),
            ..identity("person@example.com", Some("sub-1"))
        };
        let plus = DisplayIdentity {
            plan_label: Some("Plus".to_owned()),
            ..identity("person@example.com", Some("sub-1"))
        };
        let pro = DisplayIdentity {
            plan_label: Some("Pro".to_owned()),
            ..identity("person@example.com", Some("sub-1"))
        };
        let team = DisplayIdentity {
            plan_label: Some("Team".to_owned()),
            ..identity("person@example.com", Some("sub-1"))
        };
        let business = DisplayIdentity {
            plan_label: Some("Business".to_owned()),
            ..identity("person@example.com", Some("sub-1"))
        };

        assert!(!free.matches(&team));
        assert!(!free.matches(&business));
        assert!(!team.matches(&business));
        assert!(plus.matches(&pro));
        assert!(free.matches(&plus));
    }

    #[test]
    fn provider_tags_decode_explicitly() {
        let provider: AiProvider = serde_json::from_str("\"cursor\"").expect("provider");
        assert_eq!(provider, AiProvider::Cursor);
        let legacy_openai: AiProvider = serde_json::from_str("\"codex\"").expect("legacy openai");
        assert_eq!(legacy_openai, AiProvider::OpenAi);
        let xai: AiProvider = serde_json::from_str("\"xai\"").expect("xai alias");
        assert_eq!(xai, AiProvider::Grok);
        assert_eq!(
            serde_json::to_string(&legacy_openai).expect("serialize provider"),
            "\"open_ai\""
        );
        assert!(serde_json::from_str::<AiProvider>("\"future_provider\"").is_err());
    }

    #[test]
    fn legacy_saved_account_provider_tags_normalize_to_openai() {
        let metadata = SavedAccountMetadata {
            id: uuid::Uuid::nil(),
            environment: EnvironmentKind::Macos,
            provider: AiProvider::OpenAi,
            email: "person@example.com".to_owned(),
            subject: Some("subject-1".to_owned()),
            name: None,
            custom_label: None,
            plan_label: None,
            workspace_id: None,
            workspace_name: None,
            secret_key: "secret-key".to_owned(),
            created_at: time::OffsetDateTime::UNIX_EPOCH,
            updated_at: time::OffsetDateTime::UNIX_EPOCH,
            last_activated_at: None,
            archived: false,
            cached_usage: None,
            cached_usage_error: None,
        };
        let mut value = serde_json::to_value(metadata).expect("serialize legacy metadata");
        value["provider"] = serde_json::Value::String("cursor".to_owned());

        let decoded: SavedAccountMetadata =
            serde_json::from_value(value).expect("deserialize legacy metadata");

        assert_eq!(decoded.provider, AiProvider::OpenAi);
    }
}

fn deserialize_legacy_openai_provider<'de, D>(deserializer: D) -> Result<AiProvider, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let _ = String::deserialize(deserializer)?;
    Ok(AiProvider::OpenAi)
}

/// Serde helpers for timestamps that must be **written** as RFC3339 but still
/// **read** the legacy 9-integer array form that earlier versions wrote into
/// `metadata.json` (contract v2, audit P0-8/P1-3).
///
/// Serializing the array form was the biggest contract inconsistency: every
/// consumer other than the app's `RustDate` had to special-case it. Writing
/// RFC3339 makes the documented contract true, and the tolerant reader keeps
/// existing installs working.
pub mod time_compat {
    use serde::{Deserialize, Deserializer, Serializer};
    use time::OffsetDateTime;

    #[derive(Deserialize)]
    #[serde(untagged)]
    enum Raw {
        Text(String),
        Parts(Vec<i64>),
    }

    fn from_raw<E: serde::de::Error>(raw: Raw) -> Result<OffsetDateTime, E> {
        match raw {
            Raw::Text(text) => {
                OffsetDateTime::parse(&text, &time::format_description::well_known::Rfc3339)
                    .map_err(E::custom)
            }
            Raw::Parts(parts) => {
                if parts.len() != 9 {
                    return Err(E::custom("unsupported timestamp array"));
                }
                let date = time::Date::from_ordinal_date(parts[0] as i32, parts[1] as u16)
                    .map_err(E::custom)?;
                let time = time::Time::from_hms_nano(
                    parts[2] as u8,
                    parts[3] as u8,
                    parts[4] as u8,
                    parts[5] as u32,
                )
                .map_err(E::custom)?;
                let offset =
                    time::UtcOffset::from_hms(parts[6] as i8, parts[7] as i8, parts[8] as i8)
                        .map_err(E::custom)?;
                Ok(time::PrimitiveDateTime::new(date, time).assume_offset(offset))
            }
        }
    }

    pub fn serialize<S: Serializer>(
        value: &OffsetDateTime,
        serializer: S,
    ) -> Result<S::Ok, S::Error> {
        time::serde::rfc3339::serialize(value, serializer)
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(
        deserializer: D,
    ) -> Result<OffsetDateTime, D::Error> {
        from_raw(Raw::deserialize(deserializer)?)
    }

    pub mod option {
        use super::{Raw, from_raw};
        use serde::{Deserialize, Deserializer, Serializer};
        use time::OffsetDateTime;

        pub fn serialize<S: Serializer>(
            value: &Option<OffsetDateTime>,
            serializer: S,
        ) -> Result<S::Ok, S::Error> {
            time::serde::rfc3339::option::serialize(value, serializer)
        }

        pub fn deserialize<'de, D: Deserializer<'de>>(
            deserializer: D,
        ) -> Result<Option<OffsetDateTime>, D::Error> {
            match Option::<Raw>::deserialize(deserializer)? {
                Some(raw) => from_raw(raw).map(Some),
                None => Ok(None),
            }
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SavedAccountMetadata {
    pub id: Uuid,
    pub environment: EnvironmentKind,
    #[serde(default, deserialize_with = "deserialize_legacy_openai_provider")]
    pub provider: AiProvider,
    pub email: String,
    pub subject: Option<String>,
    pub name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub custom_label: Option<String>,
    pub plan_label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_name: Option<String>,
    pub secret_key: String,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
    pub last_activated_at: Option<OffsetDateTime>,
    #[serde(default)]
    pub archived: bool,
    #[serde(default)]
    pub cached_usage: Option<AccountUsageView>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cached_usage_error: Option<String>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct MetadataIndex {
    pub schema_version: u32,
    #[serde(default)]
    pub write_generation: u64,
    pub accounts: Vec<SavedAccountMetadata>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct AccountView {
    pub id: Uuid,
    pub provider: AiProvider,
    pub email: String,
    pub subject: Option<String>,
    pub name: Option<String>,
    pub custom_label: Option<String>,
    pub plan_label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_name: Option<String>,
    pub environment: EnvironmentKind,
    pub is_active: bool,
    /// CLI JSON only: RFC3339 strings instead of the legacy 9-integer array.
    /// Storage keeps the array form (`SavedAccountMetadata` is untouched).
    #[serde(with = "time::serde::rfc3339")]
    pub created_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339")]
    pub updated_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339::option")]
    pub last_activated_at: Option<OffsetDateTime>,
    pub archived: bool,
    pub usage: Option<AccountUsageView>,
    pub usage_error: Option<String>,
}

/// One account proposed for removal by `dead-accounts`.
impl AccountUsageView {
    /// Short label for the API's *primary* rate-limit window. It is a 5-hour
    /// window on Plus/Pro, but Free/Go plans have no weekly limit and only a
    /// monthly one, so calling that window "5h" was wrong.
    pub fn primary_window_label(&self) -> &'static str {
        if let Some(kind) = self.primary_window_kind.as_deref() {
            return match kind {
                "monthly" => "monthly",
                "weekly" => "weekly",
                _ => "5h",
            };
        }
        // Caches written before this field existed carry no kind, so derive it
        // from the window's own span instead of mislabelling it "5h".
        match self.five_hour.as_ref() {
            Some(window) if window.reset_at - self.fetched_at > time::Duration::days(8) => {
                "monthly"
            }
            Some(window) if window.reset_at - self.fetched_at > time::Duration::hours(6) => {
                "weekly"
            }
            _ => "5h",
        }
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct DeadAccountEntry {
    pub account_id: Uuid,
    pub name: Option<String>,
    pub email: String,
    pub plan_label: Option<String>,
    pub archived: bool,
    pub is_active: bool,
    /// `account_deactivated` (OpenAI said the account is gone) or
    /// `auth_failure_stale` (keeps failing auth with nothing fetched for a while).
    pub reason: String,
    pub detail: String,
    #[serde(with = "time_compat::option")]
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_usage_at: Option<OffsetDateTime>,
    /// Commands the user can run. This report never removes anything itself.
    pub suggested_commands: Vec<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct DeadAccountReport {
    #[serde(with = "time_compat")]
    pub generated_at: OffsetDateTime,
    pub stale_after_days: i64,
    /// How many inactive accounts had their refresh token exchanged in this run
    /// (0 for the default read-only report).
    pub deep_checked: usize,
    /// Of those, how many still had a live grant (their error was cleared).
    pub deep_alive: usize,
    /// OpenAI explicitly reported these as deleted/deactivated.
    pub confirmed: Vec<DeadAccountEntry>,
    /// The saved grant is dead: OpenAI rejected the refresh token, so this
    /// snapshot can never sign in again without a fresh login.
    pub grant_rejected: Vec<DeadAccountEntry>,
    /// Corroborating evidence only: auth keeps failing and nothing was fetched
    /// for `stale_after_days`. Never proof on its own.
    pub suspects: Vec<DeadAccountEntry>,
    /// Explains what is *not* treated as evidence, so a Free/Go account with only
    /// a monthly limit is never mistaken for a dead one.
    pub note: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct StatusOutput {
    pub environment: EnvironmentKind,
    pub codex_root: String,
    pub current_account: Option<DisplayIdentity>,
    pub current_account_saved_id: Option<Uuid>,
    pub saved_accounts: usize,
    pub process_warnings: Vec<RunningCodexProcess>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub vibe_usage: Option<crate::vibe_usage::VibeUsageSummary>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub codex_model: Option<String>,
    /// Live Desktop/CLI activity strip (working / waiting / idle).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub activity: Option<crate::codex_activity::CodexActivitySummary>,
    /// Non-fatal problems worth surfacing to scripts and the app, for example a
    /// failed automatic account-list backup (audit R2/A2).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub warnings: Vec<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct ListOutput {
    pub environment: EnvironmentKind,
    pub accounts: Vec<AccountView>,
}

#[derive(Clone, Debug, Serialize)]
pub struct UsageOutput {
    pub environment: EnvironmentKind,
    pub account: DisplayIdentity,
    pub usage: AccountUsageView,
}

#[derive(Clone, Debug, Serialize)]
pub struct EnableLunaReserveOutput {
    pub status: String,
    pub account_email: String,
    pub model: String,
    pub previous_model: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct AutoStartUsageWindowsStatusOutput {
    pub enabled: bool,
    pub poll_seconds: u64,
}

#[derive(Clone, Debug, Serialize)]
pub struct AutoStartUsageWindowsRunOutput {
    pub enabled: bool,
    pub checked_accounts: usize,
    pub pinged_accounts: Vec<AutoStartUsageWindowAccountResult>,
    pub skipped: Vec<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct AutoSwitchOutput {
    pub enabled: bool,
    pub status: String,
    pub active_account_id: Option<Uuid>,
    pub candidate_account_id: Option<Uuid>,
    pub candidate_display_name: Option<String>,
    pub detail: Option<String>,
    /// A reset is available, but has not been redeemed into immediately usable quota.
    pub banked_reset_count: i64,
    /// Target-account resume hint after a successful switch (optional).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_resume: Option<SessionResumeHint>,
    /// True when the active account has no current known usage window and a
    /// live probe failed or was impossible. Decisions must not switch in this state.
    #[serde(default)]
    pub usage_unknown: bool,
    /// Non-fatal notes recorded after a successful credential swap, for example
    /// when bookkeeping failed but the switch itself succeeded.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub warnings: Vec<String>,
    /// Present once a candidate was scored (apply/status), explaining the pick.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub candidate_switch_score: Option<SwitchScoreBreakdown>,
    /// How long the monitor may wait before probing again. `None` means "use the
    /// default cadence"; a value lets the worker sleep until something can
    /// actually change instead of polling on a fixed clock (audit A1/U8).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next_probe_seconds: Option<u64>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub struct SessionResumeHint {
    pub enabled: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account_id: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rollout_path: Option<String>,
    /// disabled | missing | ready | ready_cli | cwd_gone | rollout_gone
    pub status: String,
    /// Other interrupted threads captured in the same account switch.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub additional_sessions: Vec<SessionResumeHint>,
}

#[derive(Clone, Debug, Serialize)]
pub struct AutoResumeSessionStatusOutput {
    pub enabled: bool,
}

#[derive(Clone, Debug, Serialize)]
pub struct AutoStartUsageWindowAccountResult {
    pub account_id: Uuid,
    pub email: String,
    pub status: String,
    pub detail: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct SaveOutput {
    pub account: AccountView,
    pub action: SaveAction,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum SaveAction {
    Created,
    Refreshed,
}

#[derive(Clone, Debug, Serialize)]
pub struct ImportJsonOutput {
    pub format: String,
    pub created: usize,
    pub updated: usize,
    pub accounts: Vec<AccountView>,
}

#[derive(Clone, Debug, Serialize)]
pub struct ActivateOutput {
    pub account: AccountView,
    pub previous_account_id: Option<Uuid>,
    pub warnings: Vec<RunningCodexProcess>,
    /// Resume hint for the account just activated (when Auto-resume is on).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_resume: Option<SessionResumeHint>,
}

#[derive(Clone, Debug, Serialize, PartialEq, Eq)]
pub struct RunningCodexProcess {
    pub pid: u32,
    pub executable: String,
    pub role: String,
    pub summary: Option<String>,
    /// "desktop" (ChatGPT/Codex.app/plugin) or "cli". Optional for older tests.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub origin: Option<String>,
}

/// Why one candidate outranks another. Exposed in `auto-switch --json` so the
/// choice is explainable instead of a bare number (audit U5).
#[derive(Clone, Debug, Serialize)]
pub struct SwitchScoreBreakdown {
    pub score: i64,
    pub quota_component: i64,
    pub plan_bonus: i64,
    pub reset_bonus: i64,
    pub freshness_penalty: i64,
    pub banked_bonus: i64,
    pub reason: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct WindowForecast {
    /// `five_hour` | `weekly`
    pub window: String,
    pub remaining_percent: f64,
    pub burn_per_minute: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub time_to_empty_minutes: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ci_low_minutes: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ci_high_minutes: Option<f64>,
    /// `high` | `medium` | `low`
    pub confidence: String,
    pub sample_count: usize,
}

#[derive(Clone, Debug, Serialize)]
pub struct QuotaForecastOutput {
    pub account_id: Option<Uuid>,
    #[serde(with = "time::serde::rfc3339")]
    pub generated_at: OffsetDateTime,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub five_hour: Option<WindowForecast>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub weekly: Option<WindowForecast>,
}

#[derive(Clone, Debug, Serialize)]
pub struct DoctorCheck {
    pub id: String,
    /// `ok` | `warn` | `fail`
    pub status: String,
    pub detail: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub hint: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct DoctorOutput {
    pub version: String,
    pub checks: Vec<DoctorCheck>,
}

#[derive(Clone, Debug, Serialize)]
pub struct DeleteOutput {
    pub deleted_account_id: Uuid,
}

#[derive(Clone, Debug, Serialize)]
pub struct LegacyRecoveryOutput {
    pub recovered_accounts: usize,
    pub imported_accounts: usize,
    pub skipped_accounts: usize,
}

#[derive(Clone, Debug, Serialize)]
pub struct TokenUsageSummaryOutput {
    pub today: u64,
    pub last_7_days: u64,
    pub last_30_days: u64,
    pub last_365_days: u64,
    pub all_time: u64,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub cached_input_tokens: u64,
    pub cache_write_input_tokens: u64,
    pub reasoning_output_tokens: u64,
    pub cache_hit_percent: u8,
    pub daily: Vec<TokenUsageDayOutput>,
    pub by_model: Vec<TokenUsageBreakdownOutput>,
    pub by_project: Vec<TokenUsageBreakdownOutput>,
    pub sessions_scanned: usize,
    pub token_events: usize,
    #[serde(default)]
    pub estimated_cost_usd: f64,
    #[serde(default)]
    pub today_cost_usd: f64,
    #[serde(default)]
    pub last_7_days_cost_usd: f64,
    #[serde(default)]
    pub last_30_days_cost_usd: f64,
    #[serde(default)]
    pub main_sessions: usize,
    #[serde(default)]
    pub subagent_sessions: usize,
}

#[derive(Clone, Debug, Serialize)]
pub struct TokenUsageDayOutput {
    pub date: String,
    pub tokens: u64,
    #[serde(default)]
    pub cost_usd: f64,
}

#[derive(Clone, Debug, Serialize)]
pub struct TokenUsageBreakdownOutput {
    pub label: String,
    pub tokens: u64,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub cached_input_tokens: u64,
    pub cache_write_input_tokens: u64,
    pub reasoning_output_tokens: u64,
    pub token_events: usize,
    #[serde(default)]
    pub estimated_cost_usd: f64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct AccountUsageView {
    pub source: UsageSource,
    #[serde(with = "time_compat")]
    pub fetched_at: OffsetDateTime,
    pub five_hour: Option<UsageWindowView>,
    pub weekly: Option<UsageWindowView>,
    pub credits: Option<CreditsView>,
    /// Per-account Codex rate-limit reset credits. This is distinct from
    /// ChatGPT spend credits and from community-wide reset announcements.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub banked_resets: Option<BankedResetSummaryView>,
    /// Plan returned by this usage fetch. Distinct from roster metadata so
    /// auto-switch does not trust a stale Plus/Pro label when the API omitted it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub plan_label: Option<String>,
    /// End of the currently active ChatGPT subscription period reported by
    /// OpenAI's ID-token claim. This is separate from OAuth token expiry.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[serde(with = "time_compat::option")]
    pub subscription_active_until: Option<OffsetDateTime>,
    /// Luna Reserve fallback status. Present when an account has access to the
    /// GPT-5.6 Luna reserve pool after primary model exhaustion.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub luna_reserve: Option<LunaReserveView>,
    /// What the API's *primary* rate-limit window actually is, derived from its
    /// span: `five_hour`, `weekly` or `monthly`. Plus/Pro expose a 5-hour window;
    /// Free/Go have no weekly limit and only a monthly one, so labelling their
    /// window "5h" was wrong.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub primary_window_kind: Option<String>,
    /// Whether the 5-hour window was present and parsable in the source payload.
    /// Missing fields deserialize as false so old caches force a refetch.
    #[serde(default)]
    pub five_hour_known: bool,
    /// Whether the weekly window was present and parsable in the source payload.
    #[serde(default)]
    pub weekly_known: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct LunaReserveView {
    pub allowed: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub used_percent: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[serde(with = "time_compat::option")]
    pub reset_at: Option<OffsetDateTime>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model_slug: Option<String>,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ProviderCapability {
    ReadIdentity,
    MonitorUsage,
    LocalActivity,
    TokenHistory,
    SnapshotAuth,
    SwitchAccount,
    AutoSwitch,
    RelaunchApp,
    ApiBilling,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ProviderUsageStatus {
    Ok,
    Stale,
    NeedsAuth,
    AccessDenied,
    CredentialExpired,
    RateLimited,
    Unsupported,
    Error,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum UsageFidelity {
    Official,
    Derived,
    Manual,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct ProviderUsageWindowView {
    pub key: String,
    pub label: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub used_percent: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub remaining_percent: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[serde(with = "time_compat::option")]
    pub reset_at: Option<OffsetDateTime>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub used: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub limit: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub unit: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expected_used_percent: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ahead_of_pace: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[serde(with = "time_compat::option")]
    pub projected_exhaustion_at: Option<OffsetDateTime>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub will_last_to_reset: Option<bool>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct ProviderUsageView {
    pub provider: AiProvider,
    #[serde(with = "time_compat")]
    pub fetched_at: OffsetDateTime,
    pub status: ProviderUsageStatus,
    pub fidelity: UsageFidelity,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub headline_window: Option<String>,
    #[serde(default)]
    pub windows: Vec<ProviderUsageWindowView>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub plan_label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct ProviderStateView {
    pub provider: AiProvider,
    pub available: bool,
    pub capabilities: Vec<ProviderCapability>,
    pub identity: Option<DisplayIdentity>,
    pub saved_accounts: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current_account_saved_id: Option<Uuid>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub usage: Option<ProviderUsageView>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub usage_error: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct ProviderStatusOutput {
    pub environment: EnvironmentKind,
    pub providers: Vec<ProviderStateView>,
}

#[derive(Clone, Debug, Serialize)]
pub struct ProviderUsageOutput {
    pub environment: EnvironmentKind,
    pub account: DisplayIdentity,
    pub usage: ProviderUsageView,
}

#[derive(Clone, Debug, Serialize)]
pub struct ProviderAccountView {
    pub id: Uuid,
    pub provider: AiProvider,
    pub email: String,
    pub subject: Option<String>,
    pub name: Option<String>,
    pub custom_label: Option<String>,
    pub plan_label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_name: Option<String>,
    pub environment: EnvironmentKind,
    pub is_active: bool,
    #[serde(with = "time::serde::rfc3339")]
    pub created_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339")]
    pub updated_at: OffsetDateTime,
    #[serde(with = "time::serde::rfc3339::option")]
    pub last_activated_at: Option<OffsetDateTime>,
    pub usage: Option<ProviderUsageView>,
    pub usage_error: Option<String>,
    #[serde(default)]
    pub can_activate: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub activation_block_reason: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct ProviderListOutput {
    pub environment: EnvironmentKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub provider: Option<AiProvider>,
    pub accounts: Vec<ProviderAccountView>,
}

#[derive(Clone, Copy, Debug, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum ClaudeAutoSwitchStrategy {
    #[default]
    Best,
    ConsumeFirst,
}

#[derive(Clone, Debug, Serialize)]
pub struct ProviderAutoSwitchOutput {
    pub provider: AiProvider,
    pub enabled: bool,
    pub status: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trigger: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub active_account_id: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub candidate_account_id: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub candidate_display_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    pub threshold_percent: u8,
    pub hysteresis_percent: u8,
    pub cooldown_seconds: u64,
    pub strategy: ClaudeAutoSwitchStrategy,
}

#[derive(Clone, Debug, Serialize)]
pub struct ProviderSaveOutput {
    pub account: ProviderAccountView,
    pub action: SaveAction,
}

#[derive(Clone, Debug, Serialize)]
pub struct ProviderDeleteOutput {
    pub id: Uuid,
    pub email: String,
    pub status: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct ProviderActivateOutput {
    pub account: ProviderAccountView,
    pub previous_account_id: Option<Uuid>,
    pub requires_relaunch: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub warnings: Vec<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct UsageWindowView {
    pub used_percent: u8,
    pub remaining_percent: u8,
    #[serde(with = "time_compat")]
    pub reset_at: OffsetDateTime,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct CreditsView {
    pub has_credits: bool,
    pub unlimited: bool,
    /// Displayable spend balance. An empty string means the backend did not
    /// publish a readable balance for this fetch — it is not a real zero.
    pub balance: String,
    /// Monthly spend-control cap (team/enterprise workspaces report the credit
    /// pool here instead of a personal balance).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub credit_limit: Option<CreditLimitView>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct CreditLimitView {
    pub used: Option<f64>,
    pub limit: f64,
    pub remaining_percent: f64,
    #[serde(with = "time_compat::option")]
    pub resets_at: Option<OffsetDateTime>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct BankedResetSummaryView {
    pub available_count: i64,
    /// `None` means the authenticated usage response only exposed the count.
    /// The backend may cap this list below `available_count`.
    pub credits: Option<Vec<BankedResetCreditView>>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct BankedResetCreditView {
    pub id: String,
    pub reset_type: String,
    pub status: String,
    #[serde(with = "time_compat")]
    pub granted_at: OffsetDateTime,
    #[serde(with = "time_compat::option")]
    pub expires_at: Option<OffsetDateTime>,
    pub title: Option<String>,
    pub description: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UsageSource {
    LiveAccessToken,
    LiveRefreshToken,
    SavedAccessToken,
    SavedRefreshToken,
}

/// Returns the display remaining percent for a window.
/// Depleted windows (remaining <= 1) display as 0; otherwise the remaining percent.
pub fn display_remaining_percent(window: &UsageWindowView) -> u8 {
    if window.remaining_percent <= 1 {
        0
    } else {
        window.remaining_percent
    }
}

#[cfg(test)]
mod time_compat_tests {
    use serde::{Deserialize, Serialize};
    use time::OffsetDateTime;

    #[derive(Debug, PartialEq, Serialize, Deserialize)]
    struct Holder {
        #[serde(with = "super::time_compat")]
        at: OffsetDateTime,
    }

    #[derive(Debug, PartialEq, Serialize, Deserialize)]
    struct OptionalHolder {
        #[serde(with = "super::time_compat::option")]
        at: Option<OffsetDateTime>,
    }

    #[test]
    fn legacy_array_timestamps_are_read_and_rewritten_as_rfc3339() {
        let legacy = r#"{"at":[2026,291,5,32,48,854254000,0,0,0]}"#;
        let parsed: Holder = serde_json::from_str(legacy).expect("legacy 9-integer array");
        let encoded = serde_json::to_string(&parsed).expect("encode");
        assert!(
            encoded.contains("2026-10-18T05:32:48"),
            "must be rewritten as RFC3339: {encoded}"
        );
        let round: Holder = serde_json::from_str(&encoded).expect("rfc3339 round trip");
        assert_eq!(round, parsed);
    }

    #[test]
    fn optional_timestamps_accept_null_array_and_string() {
        let none: OptionalHolder = serde_json::from_str(r#"{"at":null}"#).expect("null");
        assert_eq!(none.at, None);
        let array: OptionalHolder =
            serde_json::from_str(r#"{"at":[2026,291,5,32,48,854254000,0,0,0]}"#).expect("array");
        assert!(array.at.is_some());
        let text: OptionalHolder =
            serde_json::from_str(r#"{"at":"2026-10-18T05:32:48.854254Z"}"#).expect("string");
        assert_eq!(text.at, array.at);
    }
}
