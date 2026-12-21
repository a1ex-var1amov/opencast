//! Stay Awake: what should be held on, decided from `[stay_awake]`, the saved
//! session and facts the platform gathers. Pure apart from the sidecar file, so
//! the rules are tested here and the platform only applies [`Desired`].

use serde::{Deserialize, Serialize};
use std::path::Path;

/// Typed prefix for a custom end (`awake 45m`); OpenCast Keys lists it.
pub const PREFIXES: &[(&str, &str)] = &[("awake", "Stay awake: 45m, until 18:30, while Zoom")];

/// `[stay_awake]`. The switches apply to every session and every trigger.
// ponytail: no per-trigger switches. Add them to `Trigger` if one global set stops being enough.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct StayAwakeConfig {
    /// Hold the display on as well as the system.
    #[serde(default)]
    pub keep_display: bool,
    /// Stay awake with the lid closed (needs the one-time setup).
    #[serde(default)]
    pub lid: bool,
    #[serde(default)]
    pub lid_on_battery: bool,
    /// Nudge the pointer when idle so chat apps do not show "away".
    #[serde(default)]
    pub appear_active: bool,
    /// On battery below this percent every session ends. 0 is off.
    #[serde(default)]
    pub battery_floor: u8,
    #[serde(default)]
    pub triggers: Vec<Trigger>,
}

/// `[[stay_awake.triggers]]`: holds while every condition it names is true.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Trigger {
    pub name: String,
    /// App name or bundle id that must be running.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub power: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub external_display: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wifi: Option<String>,
    /// `mon` … `sun`; empty means every day.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub days: Vec<String>,
    /// `HH:MM`, local. `from` later than `to` wraps past midnight; equal means the whole day.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub battery_above: Option<u8>,
}

/// When a manual session ends.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum End {
    Never,
    /// Unix seconds.
    Until(u64),
    /// While this app (name or bundle id) runs.
    App(String),
}

/// The saved session: `stay-awake.json`.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct State {
    #[serde(default)]
    pub manual: Option<End>,
    /// Triggers the user switched off; released once their conditions go false.
    #[serde(default)]
    pub held: Vec<String>,
}

/// One sudoers line: `user` may run only the two `pmset disablesleep` commands, with no password.
/// `None` when the name could change the file.
pub fn sudoers_rule(user: &str) -> Option<String> {
    let ok = !user.is_empty()
        && user.len() <= 64
        && user
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-' || c == '.');
    if !ok {
        return None;
    }
    Some(format!(
        "{user} ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n"
    ))
}

/// What the platform knows right now.
#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Facts {
    /// Unix seconds.
    pub now: u64,
    /// Minutes since local midnight.
    pub local_minutes: u32,
    /// 0 is Monday.
    pub weekday: u8,
    pub on_power: bool,
    /// Percent; `None` on a Mac without a battery.
    pub battery: Option<u8>,
    pub external_display: bool,
    pub wifi: Option<String>,
    /// Lowercased names and bundle ids of running apps.
    pub apps: Vec<String>,
    /// The lid-closed sudo rule is installed.
    pub lid_setup: bool,
}

/// What should be on.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct Desired {
    pub system: bool,
    pub display: bool,
    pub lid: bool,
    pub nudge: bool,
    /// `Indefinite`, `While Zoom runs`, `Trigger: Docked`; empty for a timed session or off.
    pub reason: String,
    /// End of a timed manual session, unix seconds.
    pub ends_at: Option<u64>,
    /// A trigger is switched off until its conditions reset.
    pub held: bool,
    /// Something the user should be told once (a session that just ended).
    pub note: Option<String>,
}

/// A custom end as typed, before it is pinned to the clock.
#[derive(Debug, Clone, PartialEq)]
pub enum Typed {
    Never,
    Minutes(u32),
    /// Minutes since local midnight.
    At(u32),
    App(String),
}

/// `45m`, `1h30m`, `90`, `until 18:30`, `until 6pm`, `while Zoom`, `indefinite`.
pub fn parse(text: &str) -> Option<Typed> {
    let t = text.trim();
    let lower = t.to_lowercase();
    if lower == "indefinite" || lower == "forever" {
        return Some(Typed::Never);
    }
    if let Some(rest) = lower.strip_prefix("until ") {
        return clock(rest).map(Typed::At);
    }
    if lower.starts_with("while ") {
        let app = t["while ".len()..].trim();
        return (!app.is_empty()).then(|| Typed::App(app.to_string()));
    }
    minutes(&lower).map(Typed::Minutes)
}

/// `1h30m`, `45 min`, `2 hours`, `90` (bare number: minutes).
fn minutes(s: &str) -> Option<u32> {
    let mut total = 0u32;
    let mut rest = s.trim();
    while !rest.is_empty() {
        let digits = rest.len() - rest.trim_start_matches(|c: char| c.is_ascii_digit()).len();
        let n: u32 = rest[..digits].parse().ok()?;
        rest = rest[digits..].trim_start();
        let word = rest.len() - rest.trim_start_matches(|c: char| c.is_ascii_alphabetic()).len();
        let per = match rest[..word].chars().next() {
            Some('h') => 60,
            Some('m') | None => 1,
            Some(_) => return None,
        };
        total = total.checked_add(n.checked_mul(per)?)?;
        rest = rest[word..].trim_start();
    }
    // A week is the ceiling: anything longer is a typo, and Indefinite exists.
    (1..=7 * 24 * 60).contains(&total).then_some(total)
}

/// `18:30`, `6pm`, `6:30 pm`, `9` → minutes since midnight.
fn clock(s: &str) -> Option<u32> {
    let s = s.trim();
    let (body, half) = match (s.strip_suffix("am"), s.strip_suffix("pm")) {
        (Some(b), _) => (b.trim(), Some(0)),
        (_, Some(b)) => (b.trim(), Some(12)),
        _ => (s, None),
    };
    let (h, m) = body.split_once(':').unwrap_or((body, "0"));
    let (mut h, m): (u32, u32) = (h.trim().parse().ok()?, m.trim().parse().ok()?);
    if let Some(add) = half {
        if !(1..=12).contains(&h) {
            return None;
        }
        h = h % 12 + add;
    }
    (h < 24 && m < 60).then_some(h * 60 + m)
}

/// The launcher row for a typed end, or `None` when the text is not one.
pub fn title(text: &str) -> Option<String> {
    Some(match parse(text)? {
        Typed::Never => "Stay awake indefinitely".into(),
        Typed::Minutes(m) if m < 60 => format!("Stay awake for {m} min"),
        Typed::Minutes(m) if m % 60 == 0 => format!("Stay awake for {} h", m / 60),
        Typed::Minutes(m) => format!("Stay awake for {} h {} min", m / 60, m % 60),
        Typed::At(m) => format!("Stay awake until {}:{:02}", m / 60, m % 60),
        Typed::App(app) => format!("Stay awake while {app} is running"),
    })
}

/// `awake 45m` → (`45m`, the row title). The end keeps the case it was typed in (`while Zoom`).
pub fn row(query: &str) -> Option<(&str, String)> {
    let (head, rest) = query.split_at_checked(PREFIXES[0].0.len())?;
    if !head.eq_ignore_ascii_case(PREFIXES[0].0) || !rest.starts_with(' ') {
        return None;
    }
    Some((rest.trim(), title(rest)?))
}

fn running(f: &Facts, app: &str) -> bool {
    let app = app.to_lowercase();
    f.apps.contains(&app)
}

impl Trigger {
    /// Every condition this trigger names is true. One that names none never holds.
    pub fn holds(&self, f: &Facts) -> bool {
        let conds = [
            self.app.as_deref().map(|a| running(f, a)),
            self.power.then_some(f.on_power),
            self.external_display.then_some(f.external_display),
            self.wifi.as_deref().map(|w| f.wifi.as_deref() == Some(w)),
            self.has_schedule().then(|| self.in_schedule(f)),
            self.battery_above.map(|n| f.battery.is_none_or(|b| b > n)),
        ];
        conds.iter().flatten().count() > 0 && conds.iter().flatten().all(|c| *c)
    }

    fn has_schedule(&self) -> bool {
        !self.days.is_empty() || self.from.is_some() || self.to.is_some()
    }

    fn in_schedule(&self, f: &Facts) -> bool {
        // An unreadable time never matches; `problems` reports it.
        let (Some(from), Some(to)) = (
            self.from.as_deref().map_or(Some(0), clock),
            self.to.as_deref().map_or(Some(24 * 60), clock),
        ) else {
            return false;
        };
        let on = |day: u8| self.days.is_empty() || self.days.iter().any(|d| weekday(d) == Some(day));
        let m = f.local_minutes;
        if from == to {
            return on(f.weekday); // the whole day
        }
        if from <= to {
            return on(f.weekday) && (from..to).contains(&m);
        }
        // Wraps midnight: the evening belongs to today, the small hours to yesterday's run.
        (m >= from && on(f.weekday)) || (m < to && on((f.weekday + 6) % 7))
    }
}

fn weekday(name: &str) -> Option<u8> {
    let name = name.trim().to_lowercase();
    ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        .iter()
        .position(|d| name.starts_with(d))
        .map(|i| i as u8)
}

impl StayAwakeConfig {
    /// Triggers that can never work as written, for the warnings list.
    pub fn problems(&self) -> Vec<String> {
        let mut out = Vec::new();
        for (i, t) in self.triggers.iter().enumerate() {
            let name = if t.name.is_empty() { "(unnamed)" } else { &t.name };
            if t.name.is_empty() || self.triggers[..i].iter().any(|o| o.name == t.name) {
                out.push(format!("stay_awake trigger `{name}` needs a name of its own"));
            }
            if !t.has_schedule()
                && t.app.is_none()
                && !t.power
                && !t.external_display
                && t.wifi.is_none()
                && t.battery_above.is_none()
            {
                out.push(format!(
                    "stay_awake trigger `{name}` has no condition, so it never starts"
                ));
            }
            for time in [&t.from, &t.to].into_iter().flatten() {
                if clock(time).is_none() {
                    out.push(format!(
                        "stay_awake trigger `{name}`: `{time}` is not a time like 09:00"
                    ));
                }
            }
            for day in t.days.iter().filter(|d| weekday(d).is_none()) {
                out.push(format!("stay_awake trigger `{name}`: `{day}` is not a day like mon"));
            }
        }
        out
    }
}

/// A session command: `off`, `resume`, or an end as typed. `Err` is shown to the user.
pub fn set(cfg: &StayAwakeConfig, state: &mut State, f: &Facts, what: &str) -> Result<(), String> {
    match what.trim() {
        "off" => {
            state.manual = None;
            // Off must mean off: a trigger that is true now stays quiet until it resets.
            state.held = cfg
                .triggers
                .iter()
                .filter(|t| t.holds(f))
                .map(|t| t.name.clone())
                .collect();
        }
        "resume" => state.held.clear(),
        text => {
            state.manual = Some(
                match parse(text).ok_or_else(|| format!("`{text}` is not a time or an app"))? {
                    Typed::Never => End::Never,
                    Typed::Minutes(m) => End::Until(f.now + u64::from(m) * 60),
                    Typed::At(at) => {
                        // A time already past today means tomorrow.
                        let ahead = (at + 24 * 60 - f.local_minutes % (24 * 60) - 1) % (24 * 60) + 1;
                        End::Until(f.now - f.now % 60 + u64::from(ahead) * 60)
                    }
                    Typed::App(app) if running(f, &app) => End::App(app),
                    Typed::App(app) => return Err(format!("{app} is not running")),
                },
            );
        }
    }
    Ok(())
}

/// Expire what has ended, then answer what should be on.
pub fn decide(cfg: &StayAwakeConfig, state: &mut State, f: &Facts) -> Desired {
    let mut note = None;
    match &state.manual {
        Some(End::Until(t)) if *t <= f.now => state.manual = None,
        Some(End::App(app)) if !running(f, app) => {
            note = Some(format!("Stay Awake ended: {app} quit"));
            state.manual = None;
        }
        _ => {}
    }
    state
        .held
        .retain(|name| cfg.triggers.iter().any(|t| &t.name == name && t.holds(f)));
    // Below the floor nothing runs. A manual session ends for good (and says so once);
    // triggers come back by themselves when the Mac is on power again.
    if cfg.battery_floor > 0 && !f.on_power && f.battery.is_some_and(|b| b < cfg.battery_floor) {
        if state.manual.take().is_some() {
            note = Some(format!("Stay Awake is off: battery below {}%", cfg.battery_floor));
        }
        return Desired {
            held: !state.held.is_empty(),
            note,
            ..Desired::default()
        };
    }
    let trigger = cfg
        .triggers
        .iter()
        .find(|t| t.holds(f) && !state.held.contains(&t.name));
    let (reason, ends_at) = match (&state.manual, trigger) {
        (Some(End::Never), _) => ("Indefinite".into(), None),
        (Some(End::Until(t)), _) => (String::new(), Some(*t)),
        (Some(End::App(app)), _) => (format!("While {app} runs"), None),
        (None, Some(t)) => (format!("Trigger: {}", t.name), None),
        (None, None) => {
            return Desired {
                held: !state.held.is_empty(),
                note,
                ..Desired::default()
            }
        }
    };
    Desired {
        system: true,
        display: cfg.keep_display,
        lid: cfg.lid && f.lid_setup && (f.on_power || cfg.lid_on_battery),
        nudge: cfg.appear_active,
        reason,
        ends_at,
        held: !state.held.is_empty(),
        note,
    }
}

fn path(dir: &Path) -> std::path::PathBuf {
    dir.join("stay-awake.json")
}

pub fn load(dir: &Path) -> State {
    std::fs::read_to_string(path(dir))
        .ok()
        .and_then(|raw| serde_json::from_str(&raw).ok())
        .unwrap_or_default()
}

pub fn save(dir: &Path, state: &State) {
    if let Ok(raw) = serde_json::to_string_pretty(state) {
        let _ = std::fs::write(path(dir), raw);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn facts() -> Facts {
        // A Wednesday, 10:00 local, on power.
        Facts {
            now: 1_000_000,
            local_minutes: 600,
            weekday: 2,
            on_power: true,
            battery: Some(80),
            ..Facts::default()
        }
    }

    fn trigger(name: &str) -> Trigger {
        Trigger {
            name: name.into(),
            ..Trigger::default()
        }
    }

    #[test]
    fn typed_ends() {
        assert_eq!(parse("45m"), Some(Typed::Minutes(45)));
        assert_eq!(parse("1h30m"), Some(Typed::Minutes(90)));
        assert_eq!(parse("2 hours"), Some(Typed::Minutes(120)));
        assert_eq!(parse("90"), Some(Typed::Minutes(90)));
        assert_eq!(parse("until 18:30"), Some(Typed::At(18 * 60 + 30)));
        assert_eq!(parse("until 6pm"), Some(Typed::At(18 * 60)));
        assert_eq!(parse("until 12:15 am"), Some(Typed::At(15)));
        assert_eq!(parse("While Zoom"), Some(Typed::App("Zoom".into())));
        assert_eq!(parse("indefinite"), Some(Typed::Never));
        for bad in ["", "0", "5s", "until 25:00", "until 13pm", "while ", "soon", "99999h"] {
            assert_eq!(parse(bad), None, "{bad}");
        }
        assert_eq!(title("90").as_deref(), Some("Stay awake for 1 h 30 min"));
        assert_eq!(title("until 6:05pm").as_deref(), Some("Stay awake until 18:05"));
        assert_eq!(
            row("Awake  while Zoom"),
            Some(("while Zoom", "Stay awake while Zoom is running".into()))
        );
        assert_eq!(row("awaken 45m"), None);
        assert_eq!(
            row("awa\u{212a}e 45m"),
            None,
            "a multi-byte look-alike must not split a char"
        );
    }

    #[test]
    fn manual_sessions_start_and_expire() {
        let cfg = StayAwakeConfig {
            keep_display: true,
            ..Default::default()
        };
        let (mut s, mut f) = (State::default(), facts());
        assert_eq!(decide(&cfg, &mut s, &f), Desired::default());

        set(&cfg, &mut s, &f, "45m").unwrap();
        let d = decide(&cfg, &mut s, &f);
        assert!(d.system && d.display && !d.lid && !d.nudge);
        assert_eq!(d.ends_at, Some(f.now + 45 * 60));
        f.now += 45 * 60;
        assert!(!decide(&cfg, &mut s, &f).system);
        assert_eq!(s.manual, None);

        // 10:00 now: 18:30 is 8.5 h ahead, 09:00 is tomorrow, and 10:00 is a full day.
        let f = facts();
        let base = f.now - f.now % 60;
        for (text, minutes) in [("until 18:30", 510), ("until 9", 23 * 60), ("until 10:00", 24 * 60)] {
            set(&cfg, &mut s, &f, text).unwrap();
            assert_eq!(s.manual, Some(End::Until(base + minutes * 60)), "{text}");
        }

        assert_eq!(set(&cfg, &mut s, &f, "while Zoom"), Err("Zoom is not running".into()));
        let mut f = Facts {
            apps: vec!["zoom".into(), "us.zoom.xos".into()],
            ..facts()
        };
        set(&cfg, &mut s, &f, "while Zoom").unwrap();
        assert_eq!(decide(&cfg, &mut s, &f).reason, "While Zoom runs");
        f.apps.clear();
        let d = decide(&cfg, &mut s, &f);
        assert!(!d.system && d.note.is_some());
        assert!(set(&cfg, &mut s, &f, "soon").is_err());
    }

    #[test]
    fn triggers_hold_and_resume() {
        let docked = Trigger {
            power: true,
            external_display: true,
            ..trigger("Docked")
        };
        let cfg = StayAwakeConfig {
            triggers: vec![docked, trigger("Empty")],
            ..Default::default()
        };
        let (mut s, mut f) = (State::default(), facts());
        assert!(!decide(&cfg, &mut s, &f).system, "one of two conditions is not enough");
        f.external_display = true;
        assert_eq!(decide(&cfg, &mut s, &f).reason, "Trigger: Docked");

        set(&cfg, &mut s, &f, "off").unwrap();
        let d = decide(&cfg, &mut s, &f);
        assert!(!d.system && d.held, "Off holds a trigger that is still true");
        set(&cfg, &mut s, &f, "resume").unwrap();
        assert!(decide(&cfg, &mut s, &f).system);

        set(&cfg, &mut s, &f, "off").unwrap();
        f.external_display = false;
        assert!(!decide(&cfg, &mut s, &f).held, "a false trigger is released");
        f.external_display = true;
        assert!(decide(&cfg, &mut s, &f).system, "and fires again next time");
        assert_eq!(cfg.problems().len(), 1, "{:?}", cfg.problems());
    }

    #[test]
    fn schedule_wifi_app_and_battery_conditions() {
        let f = facts(); // Wednesday 10:00
        let sched = |days: &[&str], from: &str, to: &str| Trigger {
            days: days.iter().map(|d| d.to_string()).collect(),
            from: Some(from.into()),
            to: Some(to.into()),
            ..trigger("s")
        };
        assert!(sched(&["mon", "Wednesday"], "09:00", "18:00").holds(&f));
        assert!(!sched(&["thu"], "09:00", "18:00").holds(&f));
        assert!(!sched(&[], "10:01", "18:00").holds(&f));
        assert!(!sched(&[], "09:00", "10:00").holds(&f), "the end is exclusive");
        // 22:00–11:00 started Tuesday evening and is still running Wednesday morning.
        assert!(sched(&["tue"], "22:00", "11:00").holds(&f));
        assert!(!sched(&["wed"], "22:00", "11:00").holds(&f));
        assert!(!sched(&[], "9 o'clock", "18:00").holds(&f));
        assert!(
            sched(&["wed"], "00:00", "00:00").holds(&f),
            "the same start and end is the whole day"
        );
        assert!(!sched(&["thu"], "00:00", "00:00").holds(&f));
        assert!(Trigger {
            days: vec!["wed".into()],
            ..trigger("d")
        }
        .holds(&f));

        let wifi = Trigger {
            wifi: Some("Office".into()),
            ..trigger("w")
        };
        assert!(!wifi.holds(&f));
        assert!(wifi.holds(&Facts {
            wifi: Some("Office".into()),
            ..facts()
        }));
        let app = Trigger {
            app: Some("us.zoom.xos".into()),
            ..trigger("a")
        };
        assert!(app.holds(&Facts {
            apps: vec!["us.zoom.xos".into()],
            ..facts()
        }));
        let above = Trigger {
            power: true,
            battery_above: Some(80),
            ..trigger("b")
        };
        assert!(!above.holds(&f), "80 is not above 80");
        assert!(
            above.holds(&Facts {
                battery: None,
                ..facts()
            }),
            "a desktop Mac has no battery to run down"
        );
    }

    #[test]
    fn battery_floor_and_lid_gating() {
        let cfg = StayAwakeConfig {
            lid: true,
            battery_floor: 20,
            triggers: vec![Trigger {
                days: vec!["wed".into()],
                ..trigger("Day")
            }],
            ..Default::default()
        };
        let (mut s, mut f) = (State::default(), facts());
        set(&cfg, &mut s, &f, "indefinite").unwrap();
        assert!(!decide(&cfg, &mut s, &f).lid, "no lid mode without the setup");
        f.lid_setup = true;
        assert!(decide(&cfg, &mut s, &f).lid);
        f.on_power = false;
        assert!(!decide(&cfg, &mut s, &f).lid, "not on battery unless allowed");
        let allowed = StayAwakeConfig {
            lid_on_battery: true,
            ..cfg.clone()
        };
        assert!(decide(&allowed, &mut s, &f).lid);

        f.battery = Some(19);
        let d = decide(&cfg, &mut s, &f);
        assert!(!d.system && d.note.is_some());
        assert_eq!(s.manual, None, "the manual session is gone for good");
        assert_eq!(decide(&cfg, &mut s, &f).note, None, "told once, not every tick");
        f.on_power = true;
        assert_eq!(
            decide(&cfg, &mut s, &f).reason,
            "Trigger: Day",
            "the trigger returns on power"
        );
    }

    #[test]
    fn the_settings_pane_json_reads_as_triggers() {
        // The shape `AwakeTrigger.json` sends: only the keys a trigger sets.
        let rows = serde_json::json!([
            { "name": "Docked", "power": true, "external_display": true },
            { "name": "Work", "app": "Zoom", "wifi": "Office", "days": ["mon", "fri"],
              "from": "09:00", "to": "18:00", "battery_above": 30 },
        ]);
        let triggers: Vec<Trigger> = serde_json::from_value(rows.clone()).unwrap();
        assert!(triggers[0].power && triggers[0].external_display && triggers[0].app.is_none());
        assert_eq!(triggers[1].battery_above, Some(30));
        assert_eq!(
            serde_json::to_value(&triggers).unwrap(),
            rows,
            "and goes back to the pane unchanged"
        );
        assert!(StayAwakeConfig {
            triggers,
            ..Default::default()
        }
        .problems()
        .is_empty());
    }

    #[test]
    fn sudoers_rule_is_only_the_two_pmset_commands() {
        let rule = sudoers_rule("a13x22").unwrap();
        assert_eq!(
            rule,
            "a13x22 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n"
        );
        assert!(sudoers_rule("").is_none());
        assert!(sudoers_rule("a b").is_none());
        assert!(sudoers_rule("root\nALL").is_none());
        assert!(sudoers_rule("a;rm").is_none());
    }

    #[test]
    fn state_round_trips_through_the_sidecar() {
        let dir = std::env::temp_dir().join(format!("opencast-awake-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(load(&dir), State::default());
        let s = State {
            manual: Some(End::App("Zoom".into())),
            held: vec!["Docked".into()],
        };
        save(&dir, &s);
        assert_eq!(load(&dir), s);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
