use anyhow::{Context, Error, Result};
use console::{Key, Term, style};
use dialoguer::{Select, theme::ColorfulTheme};
use time::OffsetDateTime;
use uuid::Uuid;

use crate::model::{
    AccountView, AutoStartUsageWindowsRunOutput, ListOutput, RunningCodexProcess, SaveAction,
    StatusOutput,
};
use crate::process::format_process_table;
use crate::secrets::SecretStore;
use crate::time_display::format_local_reset_at;
use crate::usage::{usage_error_label, usage_error_requires_login};

use super::{App, InteractiveExit, InteractiveMode, account_view_matches_identity};

impl<S> App<S>
where
    S: SecretStore,
{
    pub fn interactive(
        &self,
        mode: InteractiveMode,
        force_running: bool,
    ) -> Result<InteractiveExit> {
        let mut default_selection = 0usize;
        if matches!(mode, InteractiveMode::Persistent) {
            self.refresh_saved_usage_cache()?;
        }
        let mut feedback = Vec::new();
        loop {
            let status = self.status()?;
            let list = self.list()?;
            let current_saved = status.current_account.as_ref().and_then(|identity| {
                list.accounts
                    .iter()
                    .find(|account| account_view_matches_identity(account, identity))
                    .map(|account| account.id)
            });
            let auto_start_usage_windows_enabled = matches!(mode, InteractiveMode::Persistent)
                && self.auto_start_usage_windows_status()?.enabled;

            let menu = build_menu(
                mode,
                &status,
                &list,
                current_saved,
                auto_start_usage_windows_enabled,
            );
            let selection = match mode {
                InteractiveMode::Persistent => {
                    select_persistent_entry(&menu, default_selection, &feedback)?
                }
                InteractiveMode::ActivateOnce | InteractiveMode::DeleteOnce => {
                    let labels = menu.labels();
                    let theme = ColorfulTheme::default();
                    let mut select = Select::with_theme(&theme);
                    if !menu.prompt.is_empty() {
                        select = select.with_prompt(menu.prompt);
                    }
                    select
                        .items(&labels)
                        .default(default_selection.min(menu.len().saturating_sub(1)))
                        .interact()?
                }
            };
            default_selection = selection;
            feedback.clear();

            match menu.action(selection) {
                InteractiveAction::SaveCurrent => {
                    let output = match self.save_current() {
                        Ok(output) => output,
                        Err(error) => {
                            if matches!(mode, InteractiveMode::Persistent) {
                                feedback =
                                    error_feedback("Saving the current account failed.", error);
                                continue;
                            }
                            return Err(error);
                        }
                    };
                    feedback.push(format!(
                        "{} {} ({})",
                        match output.action {
                            SaveAction::Created => "Saved",
                            SaveAction::Refreshed => "Refreshed",
                        },
                        output.account.email,
                        output.account.id
                    ));
                }
                InteractiveAction::Activate(account_id) => {
                    let warnings = self.activation_preflight_warnings();
                    let showed_preflight = !warnings.is_empty();
                    if showed_preflight && !confirm_activation(&warnings)? {
                        continue;
                    }
                    let output = match self
                        .activate_with_running_policy(account_id, force_running || showed_preflight)
                    {
                        Ok(output) => output,
                        Err(error) => {
                            if matches!(mode, InteractiveMode::Persistent) {
                                let rendered_error = format!("{error:#}");
                                feedback = error_feedback_rendered(
                                    "Account activation failed.",
                                    &rendered_error,
                                );
                                if showed_preflight
                                    && error_indicates_running_process_instability(&rendered_error)
                                {
                                    feedback.push(
                                        "Codex was still running during activation. Close those processes fully and retry."
                                            .to_owned(),
                                    );
                                }
                                continue;
                            }
                            return Err(error);
                        }
                    };
                    feedback.push(format!(
                        "Activated {} ({})",
                        output.account.email, output.account.id
                    ));
                    if showed_preflight {
                        feedback.push(
                            "Codex was still running during activation. If the account does not change in Codex, close those processes fully and retry."
                                .to_owned(),
                        );
                    }
                    if !showed_preflight && !output.warnings.is_empty() {
                        feedback.extend(process_summary_lines("Codex processes", &output.warnings));
                    }
                    if matches!(mode, InteractiveMode::ActivateOnce) {
                        break;
                    }
                }
                InteractiveAction::Delete(account_id) => {
                    let account = list
                        .accounts
                        .iter()
                        .find(|account| account.id == account_id)
                        .context("selected account no longer exists")?;
                    if !confirm_delete(account)? {
                        continue;
                    }
                    let output = match self.delete(account_id) {
                        Ok(output) => output,
                        Err(error) => {
                            if matches!(mode, InteractiveMode::Persistent) {
                                feedback =
                                    error_feedback("Deleting the saved account failed.", error);
                                continue;
                            }
                            return Err(error);
                        }
                    };
                    feedback.push(format!(
                        "Deleted saved snapshot {}",
                        output.deleted_account_id
                    ));
                    if matches!(mode, InteractiveMode::DeleteOnce) {
                        break;
                    }
                }
                InteractiveAction::DeletePrompt => {
                    let account_id = prompt_for_account_delete(&list.accounts)?;
                    let account = list
                        .accounts
                        .iter()
                        .find(|account| account.id == account_id)
                        .context("selected account no longer exists")?;
                    if !confirm_delete(account)? {
                        continue;
                    }
                    let output = match self.delete(account_id) {
                        Ok(output) => output,
                        Err(error) => {
                            if matches!(mode, InteractiveMode::Persistent) {
                                feedback =
                                    error_feedback("Deleting the saved account failed.", error);
                                continue;
                            }
                            return Err(error);
                        }
                    };
                    feedback.push(format!(
                        "Deleted saved snapshot {}",
                        output.deleted_account_id
                    ));
                }
                InteractiveAction::ShowStatus => {
                    feedback = interactive_status_lines(&status);
                }
                InteractiveAction::SetAutoStartUsageWindows(enabled) => {
                    match self.set_auto_start_usage_windows(enabled) {
                        Ok(output) => feedback.push(format!(
                            "Auto-start usage windows {}.",
                            if output.enabled {
                                "enabled"
                            } else {
                                "disabled"
                            }
                        )),
                        Err(error) => {
                            feedback =
                                error_feedback("Updating auto-start usage windows failed.", error);
                            continue;
                        }
                    }
                    if enabled {
                        match self.auto_start_usage_windows_once(true) {
                            Ok(output) => {
                                feedback.extend(auto_start_usage_window_feedback(&output))
                            }
                            Err(error) => {
                                feedback =
                                    error_feedback("Auto-start usage window check failed.", error);
                            }
                        }
                    }
                }
                InteractiveAction::Quit => break,
            }
        }
        Ok(InteractiveExit::Quit)
    }
}

#[derive(Clone, Copy)]
pub(crate) enum InteractiveAction {
    SaveCurrent,
    Activate(Uuid),
    Delete(Uuid),
    DeletePrompt,
    ShowStatus,
    SetAutoStartUsageWindows(bool),
    Quit,
}

pub(crate) struct InteractiveItem {
    pub(crate) label: String,
    pub(crate) action: InteractiveAction,
}

pub(crate) struct InteractiveMenu {
    pub(crate) prompt: &'static str,
    pub(crate) current_status_label: Option<String>,
    pub(crate) accounts: Vec<InteractiveItem>,
    pub(crate) actions: Vec<InteractiveItem>,
}

struct PersistentRenderState {
    total_lines: usize,
    row_lines: Vec<usize>,
    clipped: bool,
}

#[derive(Clone, Copy, Default)]
struct AccountLabelWidths {
    email: usize,
    plan: usize,
    remaining: usize,
    reset: usize,
}

impl InteractiveMenu {
    pub(crate) fn len(&self) -> usize {
        self.accounts.len() + self.actions.len()
    }

    fn labels(&self) -> Vec<&str> {
        self.accounts
            .iter()
            .chain(self.actions.iter())
            .map(|item| item.label.as_str())
            .collect()
    }

    pub(crate) fn action(&self, index: usize) -> InteractiveAction {
        if index < self.accounts.len() {
            self.accounts[index].action
        } else {
            self.actions[index - self.accounts.len()].action
        }
    }

    fn label(&self, index: usize) -> &str {
        if index < self.accounts.len() {
            &self.accounts[index].label
        } else {
            &self.actions[index - self.accounts.len()].label
        }
    }

    fn first_action_index(&self) -> Option<usize> {
        (!self.actions.is_empty()).then_some(self.accounts.len())
    }
}

fn render_account_label(account: &AccountView, widths: AccountLabelWidths) -> String {
    let email = format!("{:<width$}", account.email, width = widths.email);
    let plan = format!(
        "{:<width$}",
        account
            .plan_label
            .as_ref()
            .map(|plan| format!("Plan: {plan}"))
            .unwrap_or_default(),
        width = widths.plan
    );

    let (remaining, reset) = account_usage_labels(account);
    let remaining = format!("{:<width$}", remaining, width = widths.remaining);
    let reset = format!("{:<width$}", reset, width = widths.reset);

    [email, plan, remaining, reset]
        .into_iter()
        .filter(|part| !part.trim().is_empty())
        .collect::<Vec<_>>()
        .join("  ")
}

fn account_usage_labels(account: &AccountView) -> (String, String) {
    if account
        .usage_error
        .as_deref()
        .is_some_and(usage_error_requires_login)
    {
        return (
            usage_error_label(account.usage_error.as_deref().unwrap_or_default()).to_owned(),
            String::new(),
        );
    }

    if let Some(usage) = &account.usage {
        let now = OffsetDateTime::now_utc();
        let mut remaining = Vec::new();
        let mut resets = Vec::new();
        for (label, window) in [
            (usage.primary_window_label(), usage.five_hour.as_ref()),
            ("Weekly", usage.weekly.as_ref()),
        ] {
            let Some(window) = window else { continue };
            if window.reset_at <= now {
                remaining.push(format!("{label} Remaining: passed"));
            } else {
                remaining.push(format!(
                    "{label} Remaining: {}%",
                    crate::model::display_remaining_percent(window)
                ));
                resets.push(format!(
                    "{label} Reset: {}",
                    format_local_reset_at(window.reset_at)
                ));
            }
        }
        if !remaining.is_empty() {
            return (remaining.join(" | "), resets.join(" | "));
        }
    }

    account
        .usage_error
        .as_deref()
        .map(|error| (usage_error_label(error).to_owned(), String::new()))
        .unwrap_or_default()
}

fn account_label_widths(accounts: &[&AccountView]) -> AccountLabelWidths {
    let mut widths = AccountLabelWidths::default();
    for account in accounts {
        widths.email = widths.email.max(account.email.len());
        widths.plan = widths.plan.max(
            account
                .plan_label
                .as_ref()
                .map(|plan| format!("Plan: {plan}").len())
                .unwrap_or(0),
        );
        let (remaining, reset) = account_usage_labels(account);
        widths.remaining = widths.remaining.max(remaining.len());
        widths.reset = widths.reset.max(reset.len());
    }
    widths
}

pub(crate) fn build_menu(
    mode: InteractiveMode,
    status: &StatusOutput,
    list: &ListOutput,
    current_saved: Option<Uuid>,
    auto_start_usage_windows_enabled: bool,
) -> InteractiveMenu {
    let active_account = current_saved
        .and_then(|saved_id| list.accounts.iter().find(|account| account.id == saved_id));
    let mut label_accounts = list.accounts.iter().collect::<Vec<_>>();
    if let Some(active_account) = active_account
        && !label_accounts
            .iter()
            .any(|account| account.id == active_account.id)
    {
        label_accounts.push(active_account);
    }
    let widths = account_label_widths(&label_accounts);

    let mut accounts = Vec::new();
    for account in list.accounts.iter().filter(|account| {
        !matches!(
            mode,
            InteractiveMode::Persistent | InteractiveMode::ActivateOnce
        ) || !account.is_active
    }) {
        accounts.push(InteractiveItem {
            label: render_account_label(account, widths),
            action: match mode {
                InteractiveMode::Persistent | InteractiveMode::ActivateOnce => {
                    InteractiveAction::Activate(account.id)
                }
                InteractiveMode::DeleteOnce => InteractiveAction::Delete(account.id),
            },
        });
    }

    let mut actions = Vec::new();
    let current_status_label = active_account
        .map(|account| render_account_label(account, widths))
        .or_else(|| {
            status.current_account.as_ref().map(|current| {
                format!(
                    "{}{}",
                    current.email,
                    if current_saved.is_some() {
                        " [saved]"
                    } else {
                        " [not saved]"
                    }
                )
            })
        });

    if matches!(mode, InteractiveMode::Persistent) {
        if let Some(current) = status.current_account.as_ref() {
            actions.push(InteractiveItem {
                label: if current_saved.is_some() {
                    format!("Refresh saved snapshot for {}", current.email)
                } else {
                    format!("Add current account {} to switcher", current.email)
                },
                action: InteractiveAction::SaveCurrent,
            });
        }
        if !list.accounts.is_empty() {
            actions.push(InteractiveItem {
                label: "Delete saved account".to_owned(),
                action: InteractiveAction::DeletePrompt,
            });
        }
        actions.push(InteractiveItem {
            label: if auto_start_usage_windows_enabled {
                "Disable auto-start usage windows".to_owned()
            } else {
                "Enable auto-start usage windows".to_owned()
            },
            action: InteractiveAction::SetAutoStartUsageWindows(!auto_start_usage_windows_enabled),
        });
        actions.push(InteractiveItem {
            label: "Show status".to_owned(),
            action: InteractiveAction::ShowStatus,
        });
    }
    actions.push(InteractiveItem {
        label: "Quit".to_owned(),
        action: InteractiveAction::Quit,
    });

    let prompt = match mode {
        InteractiveMode::Persistent | InteractiveMode::ActivateOnce => "",
        InteractiveMode::DeleteOnce => "Which saved account do you want to delete?",
    };

    InteractiveMenu {
        prompt,
        current_status_label,
        accounts,
        actions,
    }
}

/// Keys that must end an interactive menu: `q`, Esc and Ctrl-C. Ctrl-C has to
/// be handled explicitly because `console` puts the terminal in raw mode, which
/// disables the kernel's SIGINT generation (audit TUI-02).
fn is_quit_key(key: &Key) -> bool {
    matches!(key, Key::Escape | Key::Char('q') | Key::Char('\u{3}'))
}

/// Rows moved by one PageUp/PageDown press.
const TUI_PAGE_STEP: usize = 10;

/// Ask for a search term and return the first matching row index.
///
/// Returns `None` when the prompt is empty or nothing matches, so the caller can
/// simply redraw the unchanged menu.
fn prompt_for_search(
    term: &Term,
    menu: &InteractiveMenu,
    render_state: &mut PersistentRenderState,
) -> Result<Option<usize>> {
    if render_state.total_lines > 0 {
        term.clear_last_lines(render_state.total_lines)?;
    }
    term.show_cursor()?;
    let query = term.read_line_initial_text("")?;
    Ok(first_matching_label(&menu.labels(), &query))
}

/// Case-insensitive substring match over row labels. Empty queries match
/// nothing, so pressing `/` then Enter never jumps unexpectedly.
fn first_matching_label(labels: &[&str], query: &str) -> Option<usize> {
    let query = query.trim().to_lowercase();
    if query.is_empty() {
        return None;
    }
    labels
        .iter()
        .position(|label| label.to_lowercase().contains(&query))
}

/// Restores the terminal cursor on every exit path, including `?` errors and
/// panics unwinding out of the menu (audit TUI-02).
struct CursorRestore;

impl Drop for CursorRestore {
    fn drop(&mut self) {
        let _ = Term::stderr().show_cursor();
    }
}

fn select_persistent_entry(
    menu: &InteractiveMenu,
    default_selection: usize,
    feedback: &[String],
) -> Result<usize> {
    let term = Term::stderr();
    let mut selection = default_selection.min(menu.len().saturating_sub(1));
    term.hide_cursor()?;
    let _cursor_guard = CursorRestore;
    let mut rendered_size = term.size();
    let mut render_state = render_persistent_menu(&term, menu, selection, feedback)?;
    loop {
        let key = term.read_key()?;
        let current_size = term.size();
        if current_size != rendered_size {
            // A resize may reflow already printed rows. Their old physical
            // positions cannot be used for selective rewrites or clearing.
            term.clear_screen()?;
            render_state = render_persistent_menu(&term, menu, selection, feedback)?;
            rendered_size = current_size;
        }
        match key {
            Key::ArrowUp | Key::Char('k') => {
                let next = if selection == 0 {
                    menu.len().saturating_sub(1)
                } else {
                    selection - 1
                };
                update_persistent_selection(
                    &term,
                    menu,
                    &mut render_state,
                    selection,
                    next,
                    feedback,
                )?;
                selection = next;
            }
            Key::ArrowDown | Key::Char('j') => {
                let next = (selection + 1) % menu.len().max(1);
                update_persistent_selection(
                    &term,
                    menu,
                    &mut render_state,
                    selection,
                    next,
                    feedback,
                )?;
                selection = next;
            }
            Key::ArrowLeft | Key::ArrowRight | Key::Tab => {
                let next = jump_section(menu, selection);
                update_persistent_selection(
                    &term,
                    menu,
                    &mut render_state,
                    selection,
                    next,
                    feedback,
                )?;
                selection = next;
            }
            // Long rosters need paging, not just single steps (audit TUI-05).
            Key::Home | Key::Char('g') => {
                update_persistent_selection(
                    &term,
                    menu,
                    &mut render_state,
                    selection,
                    0,
                    feedback,
                )?;
                selection = 0;
            }
            Key::End | Key::Char('G') => {
                let next = menu.len().saturating_sub(1);
                update_persistent_selection(
                    &term,
                    menu,
                    &mut render_state,
                    selection,
                    next,
                    feedback,
                )?;
                selection = next;
            }
            Key::PageUp => {
                let next = selection.saturating_sub(TUI_PAGE_STEP);
                update_persistent_selection(
                    &term,
                    menu,
                    &mut render_state,
                    selection,
                    next,
                    feedback,
                )?;
                selection = next;
            }
            Key::PageDown => {
                let next = (selection + TUI_PAGE_STEP).min(menu.len().saturating_sub(1));
                update_persistent_selection(
                    &term,
                    menu,
                    &mut render_state,
                    selection,
                    next,
                    feedback,
                )?;
                selection = next;
            }
            Key::Char('/') => {
                // Search jumps to the first matching row instead of filtering the
                // rendered list, so the selective-rewrite state stays valid.
                if let Some(match_index) = prompt_for_search(&term, menu, &mut render_state)? {
                    update_persistent_selection(
                        &term,
                        menu,
                        &mut render_state,
                        selection,
                        match_index,
                        feedback,
                    )?;
                    selection = match_index;
                } else {
                    render_state = render_persistent_menu(&term, menu, selection, feedback)?;
                }
            }
            Key::Enter => {
                if render_state.total_lines > 0 {
                    term.clear_last_lines(render_state.total_lines)?;
                }
                term.show_cursor()?;
                return Ok(selection);
            }
            key if is_quit_key(&key) => {
                if render_state.total_lines > 0 {
                    term.clear_last_lines(render_state.total_lines)?;
                }
                term.show_cursor()?;
                return Ok(menu.len().saturating_sub(1));
            }
            // A non-TTY stdin (or a closed pipe) returns Unknown immediately;
            // sleeping keeps the loop from burning a core (audit SAF-01).
            Key::Unknown => std::thread::sleep(std::time::Duration::from_millis(50)),
            _ => {}
        }
    }
}

pub(crate) fn jump_section(menu: &InteractiveMenu, selection: usize) -> usize {
    if selection < menu.accounts.len() {
        menu.first_action_index().unwrap_or(selection)
    } else if !menu.accounts.is_empty() {
        0
    } else {
        selection
    }
}

fn render_persistent_menu(
    term: &Term,
    menu: &InteractiveMenu,
    selection: usize,
    feedback: &[String],
) -> Result<PersistentRenderState> {
    let (rows, columns) = term.size();
    let (lines, state) = persistent_menu_viewport(menu, selection, feedback, rows, columns);
    for line in lines {
        term.write_line(&line)?;
    }
    Ok(state)
}

fn fit_persistent_line(value: &str, columns: u16) -> String {
    // Keep one column spare so reaching the right edge never triggers an
    // automatic wrap. console handles ANSI styles and Unicode display widths.
    let width = usize::from(columns).saturating_sub(1);
    if width == 0 {
        return String::new();
    }
    let single_line = value.replace(['\n', '\r', '\t'], " ");
    console::truncate_str(&single_line, width, "…").into_owned()
}

fn persistent_menu_lines(
    menu: &InteractiveMenu,
    selection: usize,
    feedback: &[String],
    columns: u16,
) -> (Vec<String>, PersistentRenderState) {
    let mut lines = Vec::new();
    let mut row_lines = Vec::with_capacity(menu.len());
    for line in feedback {
        lines.push(line.clone());
    }
    if !feedback.is_empty() {
        lines.push(String::new());
    }
    if !menu.prompt.is_empty() {
        lines.push(style(menu.prompt).bold().to_string());
    }
    lines.push(render_section_heading("Active Account"));
    if let Some(current_status_label) = &menu.current_status_label {
        lines.push(
            style(format!("  {current_status_label}"))
                .white()
                .to_string(),
        );
    } else {
        lines.push(style("  (not logged in)").white().to_string());
    }
    lines.push(render_section_heading("Saved Accounts"));
    if menu.accounts.is_empty() {
        lines.push(style("  (no saved accounts)").dim().to_string());
    } else {
        for index in 0..menu.accounts.len() {
            row_lines.push(lines.len());
            lines.push(render_menu_row(menu, selection, index));
        }
    }
    lines.push(render_section_heading("Actions"));
    for index in menu.accounts.len()..menu.len() {
        row_lines.push(lines.len());
        lines.push(render_menu_row(menu, selection, index));
    }
    lines.push(render_divider());
    lines.push(
        style("Arrows or j/k move. PgUp/PgDn page, Home/End jump. / searches. Tab jumps sections. Enter selects. q exits.")
            .dim()
            .to_string(),
    );
    let state = PersistentRenderState {
        total_lines: lines.len(),
        row_lines,
        clipped: false,
    };
    let lines = lines
        .into_iter()
        .map(|line| fit_persistent_line(&line, columns))
        .collect();
    (lines, state)
}

fn persistent_menu_viewport(
    menu: &InteractiveMenu,
    selection: usize,
    feedback: &[String],
    rows: u16,
    columns: u16,
) -> (Vec<String>, PersistentRenderState) {
    let (mut lines, mut state) = persistent_menu_lines(menu, selection, feedback, columns);
    // The newline after the last row needs a spare physical row. Otherwise
    // scrolling removes the first row and cursor-up can no longer reach it.
    let capacity = usize::from(rows).saturating_sub(1);
    if lines.len() > capacity {
        let selected_row = state.row_lines.get(selection).copied().unwrap_or(0);
        let start = selected_row
            .saturating_sub(capacity / 2)
            .min(lines.len().saturating_sub(capacity));
        lines = lines.into_iter().skip(start).take(capacity).collect();
        for row in &mut state.row_lines {
            *row = row
                .checked_sub(start)
                .filter(|row| *row < capacity)
                .unwrap_or(usize::MAX);
        }
        state.total_lines = lines.len();
        state.clipped = true;
    }
    (lines, state)
}

fn render_menu_row(menu: &InteractiveMenu, selection: usize, index: usize) -> String {
    render_menu_row_explicit(menu, index, selection == index)
}

fn render_section_heading(title: &str) -> String {
    style(title).blue().bold().to_string()
}

fn render_divider() -> String {
    style("--------------------------------------------------")
        .dim()
        .to_string()
}

fn update_persistent_selection(
    term: &Term,
    menu: &InteractiveMenu,
    render_state: &mut PersistentRenderState,
    previous: usize,
    next: usize,
    feedback: &[String],
) -> Result<()> {
    if previous == next {
        return Ok(());
    }
    if render_state.clipped {
        term.clear_last_lines(render_state.total_lines)?;
        *render_state = render_persistent_menu(term, menu, next, feedback)?;
        return Ok(());
    }
    rewrite_menu_row(term, menu, render_state, previous, false)?;
    rewrite_menu_row(term, menu, render_state, next, true)?;
    Ok(())
}

fn rewrite_menu_row(
    term: &Term,
    menu: &InteractiveMenu,
    render_state: &PersistentRenderState,
    index: usize,
    selected: bool,
) -> Result<()> {
    let line_index = render_state.row_lines[index];
    let lines_up = render_state.total_lines.saturating_sub(line_index);
    term.move_cursor_up(lines_up)?;
    term.clear_line()?;
    term.write_line(&fit_persistent_line(
        &render_menu_row_explicit(menu, index, selected),
        term.size().1,
    ))?;
    term.move_cursor_down(lines_up.saturating_sub(1))?;
    Ok(())
}

fn render_menu_row_explicit(menu: &InteractiveMenu, index: usize, selected: bool) -> String {
    let label = menu.label(index);
    if selected {
        style(format!("> {label}")).cyan().bold().to_string()
    } else {
        format!("  {label}")
    }
}

fn prompt_for_account_delete(accounts: &[AccountView]) -> Result<Uuid> {
    let widths = account_label_widths(&accounts.iter().collect::<Vec<_>>());
    let labels = accounts
        .iter()
        .map(|account| render_account_label(account, widths))
        .collect::<Vec<_>>();
    let selection = Select::with_theme(&ColorfulTheme::default())
        .with_prompt("Which saved account do you want to delete?")
        .items(&labels)
        .default(0)
        .interact()?;
    Ok(accounts[selection].id)
}

fn confirm_delete(account: &AccountView) -> Result<bool> {
    let widths = account_label_widths(&[account]);
    confirm_with_menu(
        "Delete saved snapshot?",
        &[
            render_account_label(account, widths),
            format!("Snapshot id: {}", account.id),
        ],
        &[],
        "Yes, delete",
        "No, keep it",
        false,
    )
}

fn confirm_activation(warnings: &[RunningCodexProcess]) -> Result<bool> {
    let body = vec![
        "Codex or ChatGPT Desktop still appears to be running.".to_owned(),
        "Quit Desktop first for a reliable swap. Force skips leftover Desktop helpers only — a live `codex` CLI still blocks."
            .to_owned(),
    ];
    let details = process_summary_lines("Codex processes", warnings);
    confirm_with_menu(
        "Continue with account activation?",
        &body,
        &details,
        "Yes, force activation",
        "No, cancel",
        false,
    )
}

fn interactive_status_lines(status: &StatusOutput) -> Vec<String> {
    let mut lines = vec![
        "Status".to_owned(),
        format!("Environment: {}", status.environment),
        format!("Codex root: {}", status.codex_root),
    ];
    match &status.current_account {
        Some(account) => {
            lines.push(format!("Current account: {}", account.email));
            if let Some(plan) = &account.plan_label {
                lines.push(format!("Plan: {plan}"));
            }
        }
        None => lines.push("Current account: not logged in".to_owned()),
    }
    lines.push(format!("Saved accounts: {}", status.saved_accounts));
    if let Some(usage) = &status.vibe_usage {
        lines.push(format!(
            "VibeCafe ({}d): {} tokens · ${:.2} estimated · {} sessions · {:.1}h active",
            usage.days,
            usage.total_tokens,
            usage.estimated_cost_usd,
            usage.sessions,
            usage.active_seconds as f64 / 3600.0
        ));
        lines.push(format!("VibeCafe updated: {}", usage.fetched_at));
    }
    if !status.process_warnings.is_empty() {
        lines.extend(process_summary_lines(
            "Codex processes",
            &status.process_warnings,
        ));
    }
    lines
}

fn process_summary_lines(title: &str, processes: &[RunningCodexProcess]) -> Vec<String> {
    let mut lines = vec![format!("{title}:")];
    lines.extend(format_process_table(processes));
    lines
}

fn auto_start_usage_window_feedback(output: &AutoStartUsageWindowsRunOutput) -> Vec<String> {
    let mut lines = vec![format!(
        "Checked {} saved accounts for due weekly windows.",
        output.checked_accounts
    )];
    if output.pinged_accounts.is_empty() && output.skipped.is_empty() {
        lines.push("No due weekly windows found.".to_owned());
    }
    for account in &output.pinged_accounts {
        lines.push(match &account.detail {
            Some(detail) => format!("{}: {} ({detail})", account.email, account.status),
            None => format!("{}: {}", account.email, account.status),
        });
    }
    for skipped in &output.skipped {
        lines.push(format!("Skipped: {skipped}"));
    }
    lines
}

fn error_feedback(prefix: &str, error: Error) -> Vec<String> {
    error_feedback_rendered(prefix, &format!("{error:#}"))
}

fn error_feedback_rendered(prefix: &str, rendered_error: &str) -> Vec<String> {
    let mut lines = vec![prefix.to_owned()];
    for (index, line) in rendered_error.lines().enumerate() {
        lines.push(if index == 0 {
            format!("Error: {line}")
        } else {
            format!("  {line}")
        });
    }
    lines
}

fn error_indicates_running_process_instability(rendered_error: &str) -> bool {
    rendered_error.contains("managed auth files no longer match")
        || rendered_error.contains("changed again after activation")
}

fn confirm_with_menu(
    prompt: &str,
    body_lines: &[String],
    trailing_lines: &[String],
    yes_label: &str,
    no_label: &str,
    default_yes: bool,
) -> Result<bool> {
    let term = Term::stderr();
    let mut selection = usize::from(default_yes);
    let options = [no_label, yes_label];
    let mut rendered_lines = 0usize;
    term.hide_cursor()?;
    let _cursor_guard = CursorRestore;
    loop {
        if rendered_lines > 0 {
            term.clear_last_lines(rendered_lines)?;
        }
        rendered_lines = 0;
        term.write_line(&style(prompt).bold().to_string())?;
        rendered_lines += 1;
        for line in body_lines {
            term.write_line(line)?;
            rendered_lines += 1;
        }
        if !body_lines.is_empty() || !trailing_lines.is_empty() {
            term.write_line("")?;
            rendered_lines += 1;
        }
        for (index, option) in options.iter().enumerate() {
            term.write_line(&render_confirm_option(option, selection == index))?;
            rendered_lines += 1;
        }
        if !trailing_lines.is_empty() {
            term.write_line("")?;
            rendered_lines += 1;
            for line in trailing_lines {
                term.write_line(line)?;
                rendered_lines += 1;
            }
        }
        match term.read_key()? {
            Key::ArrowUp
            | Key::ArrowDown
            | Key::ArrowLeft
            | Key::ArrowRight
            | Key::Tab
            | Key::Char('j')
            | Key::Char('k') => selection = 1 - selection,
            Key::Enter => {
                term.clear_last_lines(rendered_lines)?;
                term.show_cursor()?;
                return Ok(selection == 1);
            }
            key if is_quit_key(&key) => {
                term.clear_last_lines(rendered_lines)?;
                term.show_cursor()?;
                return Ok(false);
            }
            Key::Unknown => std::thread::sleep(std::time::Duration::from_millis(50)),
            _ => {}
        }
    }
}

fn render_confirm_option(label: &str, selected: bool) -> String {
    if selected {
        style(format!("> {label}")).cyan().bold().to_string()
    } else {
        format!("  {label}")
    }
}

#[cfg(test)]
mod tests {
    use tempfile::tempdir;
    use time::OffsetDateTime;

    use super::*;
    use crate::app::should_verify_activation_stability;
    use crate::codex::auth_json_fixture;
    use crate::env::AppEnv;
    use crate::model::{
        AccountUsageView, DisplayIdentity, EnvironmentKind, SnapshotBlob, UsageSource,
        UsageWindowView,
    };
    use crate::repository::SnapshotRepository;
    use crate::secrets::test_support::MemorySecretStore;

    #[test]
    fn search_matches_case_insensitively_and_ignores_empty_queries() {
        let labels = [
            "alice@example.com [active]",
            "bob@example.com",
            "carol@other.org",
        ];
        assert_eq!(first_matching_label(&labels, "BOB"), Some(1));
        assert_eq!(first_matching_label(&labels, "other.org"), Some(2));
        assert_eq!(first_matching_label(&labels, "  alice  "), Some(0));
        assert_eq!(first_matching_label(&labels, ""), None);
        assert_eq!(first_matching_label(&labels, "   "), None);
        assert_eq!(first_matching_label(&labels, "nobody"), None);
    }

    #[test]
    fn ctrl_c_escape_and_q_all_quit_the_menu() {
        assert!(is_quit_key(&Key::Char('\u{3}')), "Ctrl-C must quit");
        assert!(is_quit_key(&Key::Escape));
        assert!(is_quit_key(&Key::Char('q')));
        assert!(!is_quit_key(&Key::Char('j')));
        assert!(!is_quit_key(&Key::Unknown));
        assert!(!is_quit_key(&Key::Enter));
    }

    #[test]
    fn persistent_menu_keeps_unicode_rows_and_selection_aligned_across_width_changes() {
        let menu = InteractiveMenu {
            prompt: "Select an account with a long prompt",
            current_status_label: Some(
                "用户@example.com Plan: Pro 5h Remaining: 25% Weekly Remaining: 50%".to_owned(),
            ),
            accounts: vec![
                InteractiveItem {
                    label: "用户@example.com 5h Reset: tomorrow Weekly Reset: next week".to_owned(),
                    action: InteractiveAction::Activate(Uuid::nil()),
                },
                InteractiveItem {
                    label: "cafe\u{301}@example.com Plan: Plus Remaining: 30%".to_owned(),
                    action: InteractiveAction::Activate(Uuid::nil()),
                },
            ],
            actions: vec![InteractiveItem {
                label: "Quit".to_owned(),
                action: InteractiveAction::Quit,
            }],
        };
        let feedback = vec![
            "\x1b[31mLong feedback with 用户 and cafe\u{301}\x1b[0m\nsecond line\ttext".to_owned(),
        ];
        let (wide, wide_state) = persistent_menu_lines(&menu, 1, &feedback, 120);
        let (narrow, narrow_state) = persistent_menu_lines(&menu, 1, &feedback, 24);
        let (expanded, expanded_state) = persistent_menu_lines(&menu, 1, &feedback, 120);
        assert_eq!(wide, expanded, "resize redraw restores unclipped text");
        assert_eq!(wide_state.row_lines, narrow_state.row_lines);
        assert_eq!(wide_state.row_lines, expanded_state.row_lines);
        for (lines, state, columns) in [(&wide, &wide_state, 120), (&narrow, &narrow_state, 24)] {
            assert_eq!(state.total_lines, lines.len());
            for line in lines {
                assert!(console::measure_text_width(line) < columns);
                assert!(!line.contains(['\n', '\r', '\t']));
            }
            assert!(console::strip_ansi_codes(&lines[state.row_lines[1]]).starts_with("> "));
            assert!(console::strip_ansi_codes(&lines[state.row_lines[0]]).starts_with("  "));
            // Initial rendering and later row rewrites use the same fitter.
            assert_eq!(
                lines[state.row_lines[1]],
                fit_persistent_line(&render_menu_row_explicit(&menu, 1, true), columns as u16)
            );
        }
    }

    #[test]
    fn persistent_line_handles_tiny_terminals_and_unicode_display_width() {
        for columns in 0..=8 {
            let line = fit_persistent_line("\x1b[32m用户 cafe\u{301} 🦀\x1b[0m", columns);
            assert!(console::measure_text_width(&line) <= usize::from(columns).saturating_sub(1));
        }
        assert_eq!(fit_persistent_line("用户", 5), "用户");
        assert_eq!(fit_persistent_line("用户", 4), "用…");
        assert_eq!(fit_persistent_line("cafe\u{301}", 5), "cafe\u{301}");
    }

    #[test]
    fn persistent_menu_fits_terminal_height_and_keeps_every_selection_visible() {
        let menu = InteractiveMenu {
            prompt: "Choose an account",
            current_status_label: Some("Active account".to_owned()),
            accounts: (0..30)
                .map(|index| InteractiveItem {
                    label: format!("account-{index}@example.com"),
                    action: InteractiveAction::Activate(Uuid::nil()),
                })
                .collect(),
            actions: vec![InteractiveItem {
                label: "Quit".to_owned(),
                action: InteractiveAction::Quit,
            }],
        };
        let feedback = vec!["Last operation completed".to_owned(); 10];
        for rows in [2, 3, 8, 24, 80] {
            for selection in 0..menu.len() {
                let (lines, state) =
                    persistent_menu_viewport(&menu, selection, &feedback, rows, 40);
                assert!(lines.len() < usize::from(rows));
                assert_eq!(state.total_lines, lines.len());
                let selected_row = state.row_lines[selection];
                assert!(selected_row < lines.len());
                assert_eq!(
                    lines[selected_row],
                    fit_persistent_line(&render_menu_row_explicit(&menu, selection, true), 40)
                );
                for (index, row) in state.row_lines.iter().enumerate() {
                    if *row != usize::MAX {
                        assert_eq!(
                            lines[*row],
                            fit_persistent_line(&render_menu_row(&menu, selection, index), 40)
                        );
                    }
                }
            }
        }
    }

    fn sample_status_with_email(email: &str, current_saved_id: Option<Uuid>) -> StatusOutput {
        StatusOutput {
            environment: EnvironmentKind::Windows,
            codex_root: "C:\\Users\\tester\\.codex".to_owned(),
            current_account: current_saved_id.map(|_| DisplayIdentity {
                email: email.to_owned(),
                subject: Some("sub-1".to_owned()),
                name: Some("Tester".to_owned()),
                plan_label: Some("Pro".to_owned()),
                workspace_id: None,
                workspace_name: None,
            }),
            current_account_saved_id: current_saved_id,
            saved_accounts: usize::from(current_saved_id.is_some()),
            process_warnings: Vec::new(),
            vibe_usage: None,
            codex_model: None,
            activity: None,
            warnings: Vec::new(),
        }
    }

    fn sample_status(current_saved_id: Option<Uuid>) -> StatusOutput {
        sample_status_with_email("person@example.com", current_saved_id)
    }

    fn sample_list(id: Uuid, is_active: bool) -> ListOutput {
        ListOutput {
            environment: EnvironmentKind::Windows,
            accounts: vec![AccountView {
                id,
                provider: crate::model::AiProvider::OpenAi,
                email: "person@example.com".to_owned(),
                subject: Some("sub-1".to_owned()),
                name: Some("Tester".to_owned()),
                custom_label: None,
                plan_label: Some("Pro".to_owned()),
                workspace_id: None,
                workspace_name: None,
                environment: EnvironmentKind::Windows,
                is_active,
                created_at: OffsetDateTime::UNIX_EPOCH,
                updated_at: OffsetDateTime::UNIX_EPOCH,
                last_activated_at: is_active.then_some(OffsetDateTime::UNIX_EPOCH),
                archived: false,
                usage: None,
                usage_error: None,
            }],
        }
    }

    #[test]
    fn account_label_includes_reset_time() {
        let id = Uuid::new_v4();
        let mut list = sample_list(id, false);
        let reset_at = OffsetDateTime::UNIX_EPOCH
            .replace_date(time::Date::from_calendar_date(2099, time::Month::May, 12).unwrap())
            .replace_time(time::Time::from_hms(13, 56, 0).unwrap());
        list.accounts[0].usage = Some(AccountUsageView {
            // The fixture's reset date is far in the future, so state the kind
            // explicitly; this test is about rendering the reset time, not about
            // deriving the label from the span.
            primary_window_kind: Some("five_hour".to_owned()),
            source: UsageSource::SavedAccessToken,
            fetched_at: OffsetDateTime::UNIX_EPOCH,
            five_hour: Some(UsageWindowView {
                used_percent: 39,
                remaining_percent: 61,
                reset_at,
            }),
            weekly: Some(UsageWindowView {
                used_percent: 77,
                remaining_percent: 23,
                reset_at,
            }),
            credits: None,
            banked_resets: None,
            plan_label: None,
            subscription_active_until: None,
            luna_reserve: None,
            five_hour_known: false,
            weekly_known: false,
        });

        let label = render_account_label(
            &list.accounts[0],
            account_label_widths(&[&list.accounts[0]]),
        );

        assert!(label.contains("5h Remaining: 61%"));
        assert!(label.contains("Weekly Remaining: 23%"));
        assert!(label.contains(&format!("5h Reset: {}", format_local_reset_at(reset_at))));
        assert!(label.contains(&format!(
            "Weekly Reset: {}",
            format_local_reset_at(reset_at)
        )));
    }

    #[test]
    fn account_label_marks_login_required_usage_error() {
        let id = Uuid::new_v4();
        let mut list = sample_list(id, false);
        list.accounts[0].usage = Some(AccountUsageView {
            primary_window_kind: None,
            source: UsageSource::SavedAccessToken,
            fetched_at: OffsetDateTime::UNIX_EPOCH,
            five_hour: None,
            weekly: Some(UsageWindowView {
                used_percent: 0,
                remaining_percent: 100,
                reset_at: OffsetDateTime::UNIX_EPOCH
                    .replace_date(
                        time::Date::from_calendar_date(2099, time::Month::May, 12).unwrap(),
                    )
                    .replace_time(time::Time::from_hms(13, 56, 0).unwrap()),
            }),
            credits: None,
            banked_resets: None,
            plan_label: None,
            subscription_active_until: None,
            luna_reserve: None,
            five_hour_known: false,
            weekly_known: false,
        });
        list.accounts[0].usage_error = Some("Login required: Codex auth expired.".to_owned());

        let label = render_account_label(
            &list.accounts[0],
            account_label_widths(&[&list.accounts[0]]),
        );

        assert!(label.contains("Login required"));
        assert!(!label.contains("Usage unavailable"));
        assert!(!label.contains("Weekly Remaining"));
    }

    #[test]
    fn account_label_keeps_cached_usage_for_transient_usage_error() {
        let id = Uuid::new_v4();
        let mut list = sample_list(id, false);
        list.accounts[0].usage = Some(AccountUsageView {
            primary_window_kind: None,
            source: UsageSource::SavedAccessToken,
            fetched_at: OffsetDateTime::UNIX_EPOCH,
            five_hour: None,
            weekly: Some(UsageWindowView {
                used_percent: 10,
                remaining_percent: 90,
                reset_at: OffsetDateTime::UNIX_EPOCH
                    .replace_date(
                        time::Date::from_calendar_date(2099, time::Month::May, 12).unwrap(),
                    )
                    .replace_time(time::Time::from_hms(13, 56, 0).unwrap()),
            }),
            credits: None,
            banked_resets: None,
            plan_label: None,
            subscription_active_until: None,
            luna_reserve: None,
            five_hour_known: false,
            weekly_known: false,
        });
        list.accounts[0].usage_error =
            Some("Usage unavailable: failed to query Codex usage".to_owned());

        let label = render_account_label(
            &list.accounts[0],
            account_label_widths(&[&list.accounts[0]]),
        );

        assert!(label.contains("Weekly Remaining: 90%"));
        assert!(!label.contains("Usage unavailable"));
    }

    #[test]
    fn activate_once_menu_hides_active_account() {
        let id = Uuid::new_v4();
        let menu = build_menu(
            InteractiveMode::ActivateOnce,
            &sample_status(Some(id)),
            &sample_list(id, true),
            Some(id),
            false,
        );
        assert_eq!(menu.prompt, "");
        assert_eq!(menu.accounts.len(), 0);
        assert_eq!(menu.len(), 1);
        assert!(matches!(menu.action(0), InteractiveAction::Quit));
    }

    #[test]
    fn delete_once_menu_only_lists_deletes_and_quit() {
        let id = Uuid::new_v4();
        let menu = build_menu(
            InteractiveMode::DeleteOnce,
            &sample_status(Some(id)),
            &sample_list(id, true),
            Some(id),
            false,
        );
        assert_eq!(menu.prompt, "Which saved account do you want to delete?");
        assert_eq!(menu.len(), 2);
        assert_eq!(menu.accounts.len(), 1);
        assert!(matches!(menu.action(0), InteractiveAction::Delete(actual) if actual == id));
        assert!(matches!(menu.action(1), InteractiveAction::Quit));
    }

    #[test]
    fn persistent_menu_keeps_refresh_in_actions() {
        let id = Uuid::new_v4();
        let menu = build_menu(
            InteractiveMode::Persistent,
            &sample_status(Some(id)),
            &sample_list(id, false),
            Some(id),
            false,
        );
        assert_eq!(menu.accounts.len(), 1);
        assert!(matches!(menu.action(1), InteractiveAction::SaveCurrent));
        assert_eq!(
            menu.actions[0].label,
            "Refresh saved snapshot for person@example.com"
        );
    }

    #[test]
    fn persistent_menu_shows_auto_start_usage_window_toggle() {
        let id = Uuid::new_v4();
        let disabled_menu = build_menu(
            InteractiveMode::Persistent,
            &sample_status(Some(id)),
            &sample_list(id, false),
            Some(id),
            false,
        );
        let disabled_toggle = disabled_menu
            .actions
            .iter()
            .find(|item| item.label == "Enable auto-start usage windows")
            .expect("enable toggle");
        assert!(matches!(
            disabled_toggle.action,
            InteractiveAction::SetAutoStartUsageWindows(true)
        ));

        let enabled_menu = build_menu(
            InteractiveMode::Persistent,
            &sample_status(Some(id)),
            &sample_list(id, false),
            Some(id),
            true,
        );
        let enabled_toggle = enabled_menu
            .actions
            .iter()
            .find(|item| item.label == "Disable auto-start usage windows")
            .expect("disable toggle");
        assert!(matches!(
            enabled_toggle.action,
            InteractiveAction::SetAutoStartUsageWindows(false)
        ));
    }

    #[test]
    fn activation_always_verifies_stability_even_without_live_processes() {
        let warnings = Vec::new();
        assert!(should_verify_activation_stability(true, &warnings));
        assert!(should_verify_activation_stability(false, &warnings));

        let warnings = vec![RunningCodexProcess {
            pid: 1,
            executable: "codex.exe".to_owned(),
            role: "process".to_owned(),
            summary: None,
            origin: None,
        }];
        assert!(should_verify_activation_stability(false, &warnings));
        assert!(should_verify_activation_stability(true, &warnings));
    }

    #[test]
    fn jump_section_switches_between_accounts_and_actions() {
        let id = Uuid::new_v4();
        let menu = build_menu(
            InteractiveMode::Persistent,
            &sample_status(Some(id)),
            &sample_list(id, false),
            Some(id),
            false,
        );
        assert_eq!(jump_section(&menu, 0), 1);
        assert_eq!(jump_section(&menu, 1), 0);
    }

    #[test]
    fn persistent_menu_hides_active_account_from_switch_targets() {
        let id = Uuid::new_v4();
        let menu = build_menu(
            InteractiveMode::Persistent,
            &sample_status(Some(id)),
            &sample_list(id, true),
            Some(id),
            false,
        );
        assert_eq!(menu.accounts.len(), 0);
        let current = menu
            .current_status_label
            .as_deref()
            .expect("current status label");
        assert!(current.contains("person@example.com"));
        assert!(current.contains("Plan: Pro"));
        assert!(!current.contains("Saved:"));
        assert!(!current.contains("Last Used:"));
        assert_eq!(
            menu.actions[0].label,
            "Refresh saved snapshot for person@example.com"
        );
    }

    #[test]
    fn persistent_menu_keeps_unsaved_current_account_out_of_saved_accounts() {
        let id = Uuid::new_v4();
        let status = StatusOutput {
            environment: EnvironmentKind::Windows,
            codex_root: "C:\\Users\\tester\\.codex".to_owned(),
            current_account: Some(DisplayIdentity {
                email: "other@example.com".to_owned(),
                subject: Some("sub-2".to_owned()),
                name: Some("Other".to_owned()),
                plan_label: Some("Plus".to_owned()),
                workspace_id: None,
                workspace_name: None,
            }),
            current_account_saved_id: None,
            saved_accounts: 1,
            process_warnings: Vec::new(),
            vibe_usage: None,
            codex_model: None,
            activity: None,
            warnings: Vec::new(),
        };
        let menu = build_menu(
            InteractiveMode::Persistent,
            &status,
            &sample_list(id, false),
            None,
            false,
        );
        assert_eq!(
            menu.current_status_label.as_deref(),
            Some("other@example.com [not saved]")
        );
        assert_eq!(menu.accounts.len(), 1);
        assert!(menu.accounts[0].label.contains("person@example.com"));
        assert!(!menu.accounts[0].label.contains("Saved:"));
        assert!(!menu.accounts[0].label.contains("Last Used:"));
        assert_eq!(
            menu.actions[0].label,
            "Add current account other@example.com to switcher"
        );
    }

    #[test]
    fn persistent_menu_reads_live_status_and_accounts() {
        let temp = tempdir().expect("tempdir");
        let env = AppEnv {
            kind: EnvironmentKind::Linux,
            home_dir: temp.path().to_path_buf(),
            codex_root: temp.path().join(".codex"),
            app_data_dir: temp.path().join("app"),
        };
        std::fs::create_dir_all(&env.codex_root).expect("codex root");
        std::fs::write(
            env.codex_root.join("auth.json"),
            auth_json_fixture("current@example.com", "sub-current", Some("pro")),
        )
        .expect("auth");
        std::fs::write(env.codex_root.join("cap_sid"), "sid-current").expect("cap");
        let repo = SnapshotRepository::new(&env.app_data_dir, MemorySecretStore::default());
        repo.save_snapshot(
            &env.kind,
            &DisplayIdentity {
                email: "saved@example.com".to_owned(),
                subject: Some("sub-1".to_owned()),
                name: None,
                plan_label: Some("Pro".to_owned()),
                workspace_id: None,
                workspace_name: None,
            },
            &SnapshotBlob {
                schema_version: 1,
                files: vec![],
            },
        )
        .expect("save");
        let app = App::new(env, repo);
        let status = app.status().expect("status");
        let list = app.list().expect("list");
        let menu = build_menu(InteractiveMode::Persistent, &status, &list, None, false);
        assert_eq!(menu.accounts.len(), 1);
        assert!(menu.actions.iter().any(|item| item.label == "Show status"));
    }
}
