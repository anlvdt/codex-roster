use anyhow::{Context, Result, anyhow};
use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::Value;

use crate::model::DisplayIdentity;

pub fn parse_identity_from_auth_json(auth_json_bytes: &[u8]) -> Result<DisplayIdentity> {
    let auth_json: Value =
        serde_json::from_slice(auth_json_bytes).context("failed to parse auth.json")?;
    let tokens = auth_json.get("tokens");
    let id_token = tokens
        .and_then(|tokens| tokens.get("id_token"))
        .and_then(Value::as_str)
        .context("auth.json did not contain tokens.id_token")?;
    let mut identity = parse_identity_from_id_token(id_token)?;
    if let Some(account_id) = tokens
        .and_then(|tokens| tokens.get("account_id"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
    {
        identity.workspace_id = Some(account_id.to_owned());
    }
    Ok(identity)
}

pub fn parse_identity_from_id_token(id_token: &str) -> Result<DisplayIdentity> {
    let mut parts = id_token.split('.');
    let _header = parts.next().context("JWT header missing")?;
    let payload = parts.next().context("JWT payload missing")?;
    let payload_bytes = URL_SAFE_NO_PAD
        .decode(payload)
        .or_else(|_| {
            let padding = "=".repeat((4 - payload.len() % 4) % 4);
            URL_SAFE_NO_PAD.decode(format!("{payload}{padding}"))
        })
        .context("failed to decode JWT payload")?;
    let claims: Value =
        serde_json::from_slice(&payload_bytes).context("failed to parse JWT payload")?;
    let email = claims
        .get("email")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .ok_or_else(|| anyhow!("JWT payload did not contain email"))?
        .to_owned();
    let subject = claims.get("sub").and_then(Value::as_str).map(str::to_owned);
    let name = claims
        .get("name")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned);
    let openai_auth = claims
        .get("https://api.openai.com/auth")
        .and_then(Value::as_object);
    // This is the ChatGPT subscription claim, not a separate Codex entitlement.
    let plan_label = openai_auth
        .and_then(|auth| auth.get("chatgpt_plan_type"))
        .and_then(Value::as_str)
        .and_then(normalize_plan_label);
    let workspace_id = openai_auth
        .and_then(|auth| auth.get("chatgpt_account_id"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned);
    let workspace_name =
        openai_auth.and_then(|auth| extract_workspace_name(auth, plan_label.as_deref()));
    Ok(DisplayIdentity {
        email,
        subject,
        name,
        plan_label,
        workspace_id,
        workspace_name,
    })
}

fn is_workspace_plan(plan_label: Option<&str>) -> bool {
    matches!(
        plan_label
            .map(|value| value.to_ascii_lowercase())
            .as_deref(),
        Some("team" | "business" | "enterprise" | "edu")
    )
}

fn non_empty_trimmed(value: Option<&Value>) -> Option<String> {
    value
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
}

fn extract_workspace_name(
    auth: &serde_json::Map<String, Value>,
    plan_label: Option<&str>,
) -> Option<String> {
    let direct = non_empty_trimmed(auth.get("workspace_name"))
        .or_else(|| non_empty_trimmed(auth.get("chatgpt_workspace_name")))
        .or_else(|| non_empty_trimmed(auth.get("organization_title")));
    if let Some(title) = direct {
        if !title.eq_ignore_ascii_case("personal") || is_workspace_plan(plan_label) {
            return Some(title);
        }
        return None;
    }

    let orgs = auth.get("organizations").and_then(Value::as_array)?;
    let default_title = orgs
        .iter()
        .find(|org| org.get("is_default").and_then(Value::as_bool) == Some(true))
        .and_then(|org| non_empty_trimmed(org.get("title")));
    if let Some(title) = default_title {
        if title.eq_ignore_ascii_case("personal") && !is_workspace_plan(plan_label) {
            return None;
        }
        return Some(title);
    }

    if orgs.len() == 1 {
        let only_title = non_empty_trimmed(orgs[0].get("title"))?;
        if only_title.eq_ignore_ascii_case("personal") && !is_workspace_plan(plan_label) {
            return None;
        }
        return Some(only_title);
    }

    if is_workspace_plan(plan_label) {
        let non_personal: Vec<String> = orgs
            .iter()
            .filter_map(|org| non_empty_trimmed(org.get("title")))
            .filter(|title| !title.eq_ignore_ascii_case("personal"))
            .collect();
        if non_personal.len() == 1 {
            return non_personal.into_iter().next();
        }
    }
    None
}

fn normalize_plan_label(raw: &str) -> Option<String> {
    let normalized = raw.replace(['-', '_'], " ").trim().to_ascii_lowercase();
    if normalized.is_empty() {
        return None;
    }
    let label = match normalized.as_str() {
        "free" => "Free".to_owned(),
        "go" => "Go".to_owned(),
        "plus" => "Plus".to_owned(),
        "pro" => "Pro".to_owned(),
        "pro lite" => "Pro Lite".to_owned(),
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
    };
    Some(label)
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::engine::general_purpose::URL_SAFE_NO_PAD;

    fn token(payload: &str) -> String {
        let header = URL_SAFE_NO_PAD.encode(r#"{"alg":"none"}"#);
        let payload = URL_SAFE_NO_PAD.encode(payload);
        format!("{header}.{payload}.")
    }

    #[test]
    fn parses_email_and_plan() {
        let token = token(
            r#"{"email":"person@example.com","sub":"abc","name":"Jane","https://api.openai.com/auth":{"chatgpt_plan_type":"pro_lite"}}"#,
        );
        let identity = parse_identity_from_id_token(&token).expect("identity");
        assert_eq!(identity.email, "person@example.com");
        assert_eq!(identity.subject.as_deref(), Some("abc"));
        assert_eq!(identity.plan_label.as_deref(), Some("Pro Lite"));
    }

    #[test]
    fn parses_business_workspace_from_auth_json_and_orgs() {
        let id_token = token(
            r#"{
                "email": "member@example.invalid",
                "sub": "user-sub-1",
                "name": "Member",
                "https://api.openai.com/auth": {
                    "chatgpt_plan_type": "business",
                    "chatgpt_account_id": "ws-claim-fallback",
                    "organizations": [
                        {"id": "org-p", "title": "Personal", "is_default": false},
                        {"id": "org-b", "title": "Acme Corp", "is_default": true}
                    ]
                }
            }"#,
        );
        let auth_json = serde_json::json!({
            "tokens": {
                "id_token": id_token,
                "account_id": "ws-business-123"
            }
        });
        let identity = parse_identity_from_auth_json(auth_json.to_string().as_bytes())
            .expect("business identity");
        assert_eq!(identity.plan_label.as_deref(), Some("Business"));
        assert_eq!(identity.workspace_id.as_deref(), Some("ws-business-123"));
        assert_eq!(identity.workspace_name.as_deref(), Some("Acme Corp"));
    }

    #[test]
    fn hides_personal_org_title_for_personal_plans() {
        let id_token = token(
            r#"{
                "email": "personal@example.invalid",
                "sub": "user-sub-2",
                "https://api.openai.com/auth": {
                    "chatgpt_plan_type": "plus",
                    "chatgpt_account_id": "ws-personal-456",
                    "organizations": [
                        {"id": "org-p", "title": "Personal", "is_default": true}
                    ]
                }
            }"#,
        );
        let identity = parse_identity_from_id_token(&id_token).expect("personal identity");
        assert_eq!(identity.plan_label.as_deref(), Some("Plus"));
        assert_eq!(identity.workspace_id.as_deref(), Some("ws-personal-456"));
        assert_eq!(identity.workspace_name, None);
    }
}
