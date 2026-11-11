//! Interactive loop: renders only on input, resize, or a new state from `Core`.

use std::io::stdout;
use std::sync::Arc;
use std::time::Duration;

use crossterm::event::{
    self, DisableFocusChange, DisableMouseCapture, EnableFocusChange, EnableMouseCapture, Event,
    KeyCode, KeyEventKind, KeyModifiers, MouseButton, MouseEventKind,
};
use crossterm::execute;
use crossterm::terminal::SetTitle;
use ratatui::layout::Rect;
use tokio::sync::mpsc;
use usagetray_core::pricing::CostMode;
use usagetray_core::state::{interval_label, REFRESH_CHOICES};
use usagetray_core::{Core, StateDto, UsageReport};

use crate::ui;

pub const RANGES: [&str; 4] = ["24h", "7d", "30d", "90d"];
pub const GROUPS: [&str; 4] = ["provider", "model", "agent", "device"];

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Tab {
    Limits,
    Usage,
    Settings,
}

impl Tab {
    pub const ALL: [Tab; 3] = [Tab::Limits, Tab::Usage, Tab::Settings];
    pub fn title(self) -> &'static str {
        match self {
            Tab::Limits => "Limits",
            Tab::Usage => "Usage",
            Tab::Settings => "Settings",
        }
    }
}

/// Clickable regions recorded during the last render.
#[derive(Clone)]
pub enum Hit {
    Tab(Tab),
    Start(String),
    Card(usize),
}

pub struct App {
    pub core: Arc<Core>,
    pub state: StateDto,
    pub tab: Tab,
    pub selected: usize,
    pub scroll: u16,
    pub range: usize,
    pub group: usize,
    pub mode: CostMode,
    pub report: Option<UsageReport>,
    pub help: bool,
    pub message: Option<String>,
    pub editing_idr: Option<String>,
    pub hits: Vec<(Rect, Hit)>,
    pub color: bool,
    pub mouse: Option<(u16, u16)>,
    pub tooltips: Vec<(Rect, String)>,
    quit: bool,
}

impl App {
    fn new(core: Arc<Core>) -> Self {
        let state = core.state();
        let mode = core.settings().cost_mode;
        App {
            core,
            state,
            tab: Tab::Limits,
            selected: 0,
            scroll: 0,
            range: 1,
            group: 1,
            mode,
            report: None,
            help: false,
            message: None,
            editing_idr: None,
            hits: Vec::new(),
            color: std::env::var_os("NO_COLOR").is_none_or(|v| v.is_empty()),
            mouse: None,
            tooltips: Vec::new(),
            quit: false,
        }
    }

    pub fn report(&mut self) -> &UsageReport {
        if self.report.is_none() {
            self.report = Some(self.core.usage_report(
                RANGES[self.range],
                GROUPS[self.group],
                self.mode,
            ));
        }
        self.report.as_ref().expect("set above")
    }

    fn start_selected(&mut self) {
        let Some(acc) = self.state.accounts.get(self.selected) else {
            return;
        };
        let Some(chip) = acc.instances.iter().find(|c| c.can_start) else {
            self.message = Some("Nothing to start for this account".into());
            return;
        };
        self.start(chip.id.clone(), chip.label.clone());
    }

    fn start(&mut self, id: String, label: String) {
        self.message = Some(format!("Starting {label}…"));
        let core = self.core.clone();
        tokio::spawn(async move {
            if let Err(e) = core.start_and_refresh(&id).await {
                core.log(&format!("start {id}: {e}"));
            }
        });
    }

    fn refresh(&mut self) {
        self.message = Some("Refreshing…".into());
        let core = self.core.clone();
        tokio::spawn(async move {
            core.refresh().await;
            core.scan_usage().await;
        });
    }

    fn set_mode(&mut self, mode: CostMode) {
        self.mode = mode;
        self.report = None;
        let mut s = self.core.settings();
        s.cost_mode = mode;
        self.core.set_settings(s);
    }

    fn key(&mut self, code: KeyCode, mods: KeyModifiers) {
        if let Some(buf) = self.editing_idr.as_mut() {
            match code {
                KeyCode::Char(c) if c.is_ascii_digit() || c == '.' => buf.push(c),
                KeyCode::Backspace => {
                    buf.pop();
                }
                KeyCode::Enter => {
                    let v = buf.trim().to_string();
                    let mut s = self.core.settings();
                    s.idr_per_usd = v.parse::<f64>().ok().filter(|x| *x > 0.0);
                    self.core.set_settings(s);
                    self.report = None;
                    self.editing_idr = None;
                    self.message = Some(if v.is_empty() {
                        "Using fetched rate".into()
                    } else {
                        "Rate saved".into()
                    });
                }
                KeyCode::Esc => self.editing_idr = None,
                _ => {}
            }
            return;
        }
        if self.help {
            self.help = false;
            return;
        }
        match code {
            KeyCode::Char('q') | KeyCode::Esc => self.quit = true,
            KeyCode::Char('c') if mods.contains(KeyModifiers::CONTROL) => self.quit = true,
            KeyCode::Tab => {
                self.tab =
                    Tab::ALL[(Tab::ALL.iter().position(|t| *t == self.tab).unwrap_or(0) + 1) % 3]
            }
            KeyCode::BackTab => {
                self.tab =
                    Tab::ALL[(Tab::ALL.iter().position(|t| *t == self.tab).unwrap_or(0) + 2) % 3]
            }
            KeyCode::Char('1') => self.tab = Tab::Limits,
            KeyCode::Char('2') => self.tab = Tab::Usage,
            KeyCode::Char('3') => self.tab = Tab::Settings,
            KeyCode::Char('?') => self.help = true,
            KeyCode::Char('r') => self.refresh(),
            KeyCode::Char('s') => self.start_selected(),
            KeyCode::Char('c') => self.set_mode(self.mode.next()),
            KeyCode::Down | KeyCode::Char('j') => {
                if self.tab == Tab::Limits {
                    self.selected =
                        (self.selected + 1).min(self.state.accounts.len().saturating_sub(1));
                } else {
                    self.scroll = self.scroll.saturating_add(1);
                }
            }
            KeyCode::Up | KeyCode::Char('k') => {
                if self.tab == Tab::Limits {
                    self.selected = self.selected.saturating_sub(1);
                } else {
                    self.scroll = self.scroll.saturating_sub(1);
                }
            }
            KeyCode::Char('t') if self.tab == Tab::Usage => {
                self.range = (self.range + 1) % RANGES.len();
                self.report = None;
            }
            KeyCode::Char('g') if self.tab == Tab::Usage => {
                self.group = (self.group + 1) % GROUPS.len();
                self.report = None;
            }
            KeyCode::Char('a') if self.tab == Tab::Settings => {
                let mut s = self.core.settings();
                s.auto_refresh = !s.auto_refresh;
                self.message = Some(if s.auto_refresh {
                    "Auto-refresh on".into()
                } else {
                    "Auto-refresh off: r refreshes".into()
                });
                self.core.set_settings(s);
            }
            KeyCode::Char('b') if self.tab == Tab::Settings => {
                let mut s = self.core.settings();
                s.refresh_interval_secs = next_choice(&REFRESH_CHOICES, s.refresh_interval_secs);
                self.message = Some(format!(
                    "Auto-refresh every {} since the last refresh",
                    interval_label(s.refresh_interval_secs)
                ));
                self.core.set_settings(s);
            }
            KeyCode::Char('n') if self.tab == Tab::Settings => {
                let mut s = self.core.settings();
                s.notifications = !s.notifications;
                self.message = Some(format!(
                    "Notifications {}",
                    if s.notifications { "on" } else { "off" }
                ));
                self.core.set_settings(s);
            }
            KeyCode::Char('e') if self.tab == Tab::Settings => {
                self.editing_idr = Some(
                    self.core
                        .settings()
                        .idr_per_usd
                        .map(|v| format!("{v:.0}"))
                        .unwrap_or_default(),
                );
            }
            _ => {}
        }
    }

    fn click(&mut self, col: u16, row: u16) {
        let hit = self
            .hits
            .iter()
            .find(|(r, _)| col >= r.x && col < r.x + r.width && row >= r.y && row < r.y + r.height)
            .map(|(_, h)| h.clone());
        match hit {
            Some(Hit::Tab(t)) => {
                self.tab = t;
                self.scroll = 0;
            }
            Some(Hit::Start(id)) => {
                let label = self
                    .state
                    .accounts
                    .iter()
                    .flat_map(|a| &a.instances)
                    .find(|c| c.id == id)
                    .map(|c| c.label.clone())
                    .unwrap_or_default();
                self.start(id, label);
            }
            Some(Hit::Card(i)) => self.selected = i,
            None => {}
        }
    }
}

fn next_choice(choices: &[u64], current: u64) -> u64 {
    let i = choices
        .iter()
        .position(|c| *c == current)
        .map(|i| i + 1)
        .unwrap_or(0);
    choices[i % choices.len()]
}

pub async fn run(core: Arc<Core>) -> anyhow::Result<()> {
    let mut terminal = ratatui::init();
    execute!(stdout(), EnableMouseCapture, EnableFocusChange)?;
    let result = event_loop(&mut terminal, core).await;
    let _ = execute!(
        stdout(),
        DisableMouseCapture,
        DisableFocusChange,
        SetTitle("")
    );
    ratatui::restore();
    result
}

async fn event_loop(
    terminal: &mut ratatui::DefaultTerminal,
    core: Arc<Core>,
) -> anyhow::Result<()> {
    core.spawn_scheduler();
    let mut app = App::new(core.clone());
    let mut states = core.subscribe();
    let (tx, mut rx) = mpsc::channel::<Event>(64);
    std::thread::spawn(move || loop {
        if event::poll(Duration::from_millis(500)).unwrap_or(false) {
            match event::read() {
                Ok(ev) => {
                    if tx.blocking_send(ev).is_err() {
                        return;
                    }
                }
                Err(_) => return,
            }
        } else if tx.is_closed() {
            return;
        }
    });
    let mut last_title = String::new();
    loop {
        let title = app.state.title();
        if title != last_title {
            let _ = execute!(stdout(), SetTitle(&title));
            last_title = title;
        }
        terminal.draw(|f| ui::draw(f, &mut app))?;
        tokio::select! {
            ev = rx.recv() => {
                let Some(ev) = ev else { break };
                match ev {
                    Event::Key(k) if k.kind != KeyEventKind::Release => app.key(k.code, k.modifiers),
                    Event::Mouse(m) => match m.kind {
                        MouseEventKind::Moved => app.mouse = Some((m.column, m.row)),
                        MouseEventKind::Down(MouseButton::Left) => app.click(m.column, m.row),
                        MouseEventKind::ScrollDown => app.key(KeyCode::Down, KeyModifiers::NONE),
                        MouseEventKind::ScrollUp => app.key(KeyCode::Up, KeyModifiers::NONE),
                        _ => continue,
                    },
                    Event::FocusLost => app.mouse = None,
                    Event::FocusGained => continue,
                    Event::Resize(..) => {}
                    _ => continue,
                }
            }
            changed = states.changed() => {
                if changed.is_err() { break; }
                let s = states.borrow_and_update().clone();
                if s.last_scan != app.state.last_scan || s.settings != app.state.settings {
                    app.report = None;
                }
                if !s.refreshing && app.message.as_deref() == Some("Refreshing…") {
                    app.message = None;
                }
                app.state = s;
                app.selected = app.selected.min(app.state.accounts.len().saturating_sub(1));
            }
        }
        if app.quit {
            break;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use ratatui::{backend::TestBackend, Terminal};
    use usagetray_core::CoreOptions;

    #[test]
    fn reset_badges_render_and_hover_at_terminal_sizes() {
        let core = Core::new(CoreOptions { demo: true, ..Default::default() }).unwrap();
        let mut app = App::new(core);
        for width in [48, 80, 160] {
            let mut terminal = Terminal::new(TestBackend::new(width, 45)).unwrap();
            app.mouse = None;
            terminal.draw(|f| ui::draw(f, &mut app)).unwrap();
            let tips = app.tooltips.clone();
            assert!(!tips.is_empty());
            for (r, text) in tips {
                if !text.contains("expires") { continue; }
                app.mouse = Some((r.x, r.y));
                terminal.draw(|f| ui::draw(f, &mut app)).unwrap();
                let buffer = terminal.backend().buffer();
                let rendered = buffer.content.iter().map(|c| c.symbol()).collect::<String>();
                assert!(rendered.contains("Reset status"));
                assert!(rendered.contains("expires"));
            }
        }
    }
}
