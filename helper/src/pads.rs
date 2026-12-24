//! Game-controller input: real hardware through `gilrs` (game controllers only), or a scripted
//! replay (`--fake-pads`). Nothing starts until the host sends `pads on`.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError, Sender};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use crate::{emit, error};

/// Stick and trigger values closer to 0 than this are reported as 0.
pub const DEADZONE: f32 = 0.05;
/// How often the hardware reader checks for shutdown while no events arrive.
const POLL: Duration = Duration::from_millis(50);

/// Where pad events come from.
#[derive(Debug, Clone)]
pub enum Source {
    /// Real controllers via gilrs.
    Hardware,
    /// Replay of a `@<ms> pad …` script, started fresh on each `pads on`.
    Fake(PathBuf),
    /// No pads (offline render).
    Unavailable,
}

pub struct Pads {
    source: Source,
    fake: Option<FakeRun>,
    hw: Option<HwRun>,
}

struct FakeRun {
    cancel: Sender<()>,
    thread: JoinHandle<()>,
}

struct HwRun {
    enabled: Arc<AtomicBool>,
    quit: Arc<AtomicBool>,
    thread: JoinHandle<()>,
}

impl Pads {
    pub fn new(source: Source) -> Pads {
        Pads { source, fake: None, hw: None }
    }

    /// Handles `pads on` / `pads off`.
    pub fn set(&mut self, on: bool) {
        match &self.source {
            Source::Unavailable => {
                if on {
                    error("pads: not available in render mode");
                }
            }
            Source::Fake(path) => {
                let path = path.clone();
                self.stop_fake();
                if on {
                    self.fake = start_fake(&path);
                }
            }
            Source::Hardware => {
                if !on {
                    if let Some(hw) = &self.hw {
                        hw.enabled.store(false, Ordering::SeqCst);
                    }
                    return;
                }
                if let Some(hw) = &self.hw {
                    if !hw.thread.is_finished() {
                        hw.enabled.store(true, Ordering::SeqCst);
                        return;
                    }
                }
                // First start, or the previous reader failed to start: (re)try.
                self.stop_hw();
                self.hw = start_hw();
            }
        }
    }

    /// Stops every reader thread and waits for them.
    pub fn shutdown(&mut self) {
        self.stop_fake();
        self.stop_hw();
    }

    fn stop_fake(&mut self) {
        if let Some(run) = self.fake.take() {
            drop(run.cancel);
            let _ = run.thread.join();
        }
    }

    fn stop_hw(&mut self) {
        if let Some(run) = self.hw.take() {
            run.quit.store(true, Ordering::SeqCst);
            let _ = run.thread.join();
        }
    }
}

impl Drop for Pads {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn start_fake(path: &Path) -> Option<FakeRun> {
    let text = match std::fs::read(path) {
        Ok(b) => String::from_utf8_lossy(&b).into_owned(),
        Err(e) => {
            error(&format!("pads: {}: {e}", path.display()));
            return None;
        }
    };
    let (events, errors) = crate::script::parse(&text);
    for e in errors {
        error(&format!("pads: {e}"));
    }
    let mut lines = Vec::with_capacity(events.len());
    for ev in events {
        if ev.text.starts_with("pad ") {
            lines.push((Duration::from_secs_f64(ev.ms / 1000.0), ev.text));
        } else {
            error(&format!("pads: not a pad line: {}", ev.text));
        }
    }
    let (cancel, cancelled) = mpsc::channel::<()>();
    let spawned = thread::Builder::new().name("plunge-fake-pads".into()).spawn(move || {
        let start = Instant::now();
        for (at, line) in lines {
            let due = start + at;
            loop {
                let now = Instant::now();
                if now >= due {
                    break;
                }
                match cancelled.recv_timeout(due - now) {
                    Err(RecvTimeoutError::Timeout) => {}
                    _ => return,
                }
            }
            emit(&line);
        }
    });
    match spawned {
        Ok(thread) => Some(FakeRun { cancel, thread }),
        Err(e) => {
            error(&format!("pads: {e}"));
            None
        }
    }
}

fn start_hw() -> Option<HwRun> {
    let enabled = Arc::new(AtomicBool::new(true));
    let quit = Arc::new(AtomicBool::new(false));
    let (e, q) = (enabled.clone(), quit.clone());
    match thread::Builder::new().name("plunge-pads".into()).spawn(move || hw_loop(&e, &q)) {
        Ok(thread) => Some(HwRun { enabled, quit, thread }),
        Err(e) => {
            error(&format!("pads: {e}"));
            None
        }
    }
}

fn hw_loop(enabled: &AtomicBool, quit: &AtomicBool) {
    use gilrs::{EventType, GilrsBuilder};
    // Force feedback off: the helper never sends rumble effects.
    let mut gilrs = match GilrsBuilder::new().with_force_feedback(false).build() {
        Ok(g) => g,
        Err(gilrs::Error::NotImplemented(_)) => {
            error("pads: game controllers are not supported on this platform");
            return;
        }
        Err(e) => {
            error(&format!("pads: {e}"));
            return;
        }
    };
    let mut state = PadState::default();
    let mut was_on = false;
    while !quit.load(Ordering::SeqCst) {
        let event = gilrs.next_event_blocking(Some(POLL));
        let on = enabled.load(Ordering::SeqCst);
        if on && !was_on {
            // (Re)enabled: forget what was sent and announce the controllers present now.
            state = PadState::default();
            let present: Vec<(usize, String)> =
                gilrs.gamepads().map(|(id, gp)| (usize::from(id), gp.name().to_string())).collect();
            for (n, name) in present {
                send(state.connect(n, &name));
            }
        }
        was_on = on;
        let Some(ev) = event else { continue };
        if !on {
            continue;
        }
        let n = usize::from(ev.id);
        let line = match ev.event {
            EventType::Connected => {
                let name = gilrs.gamepad(ev.id).name().to_string();
                state.connect(n, &name)
            }
            EventType::Disconnected => state.disconnect(n),
            EventType::ButtonPressed(b, _) => button_name(b).and_then(|name| state.button(n, name, true)),
            EventType::ButtonReleased(b, _) => button_name(b).and_then(|name| state.button(n, name, false)),
            EventType::ButtonChanged(gilrs::Button::LeftTrigger2, v, _) => state.axis(n, "lt", v),
            EventType::ButtonChanged(gilrs::Button::RightTrigger2, v, _) => state.axis(n, "rt", v),
            EventType::AxisChanged(a, v, _) => axis_name(a).and_then(|(name, sign)| state.axis(n, name, v * sign)),
            _ => None,
        };
        send(line);
    }
}

fn send(line: Option<String>) {
    if let Some(l) = line {
        emit(&l);
    }
}

/// Protocol name of a gilrs button (standard layout; `a` is the bottom face button).
pub fn button_name(b: gilrs::Button) -> Option<&'static str> {
    use gilrs::Button::*;
    Some(match b {
        South => "a",
        East => "b",
        West => "x",
        North => "y",
        LeftTrigger => "lb",
        RightTrigger => "rb",
        LeftTrigger2 => "lt",
        RightTrigger2 => "rt",
        Select => "back",
        Start => "start",
        LeftThumb => "ls",
        RightThumb => "rs",
        DPadUp => "up",
        DPadDown => "down",
        DPadLeft => "left",
        DPadRight => "right",
        _ => return None,
    })
}

/// Protocol name of a gilrs axis and the sign that makes Y point down (screen convention;
/// gilrs reports up as positive).
pub fn axis_name(a: gilrs::Axis) -> Option<(&'static str, f32)> {
    use gilrs::Axis::*;
    Some(match a {
        LeftStickX => ("lx", 1.0),
        LeftStickY => ("ly", -1.0),
        RightStickX => ("rx", 1.0),
        RightStickY => ("ry", -1.0),
        LeftZ => ("lt", 1.0),
        RightZ => ("rt", 1.0),
        _ => return None,
    })
}

/// What has been reported to the host; turns raw events into protocol lines, emitting on change only.
#[derive(Debug, Default)]
pub struct PadState {
    connected: HashSet<usize>,
    /// Last reported value per (pad, name, is_axis), in thousandths.
    last: HashMap<(usize, &'static str, bool), i32>,
}

impl PadState {
    pub fn connect(&mut self, n: usize, name: &str) -> Option<String> {
        if !self.connected.insert(n) {
            return None;
        }
        let clean: String = name.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
        let clean = clean.trim();
        Some(format!("pad {n} connected {}", if clean.is_empty() { "gamepad" } else { clean }))
    }

    pub fn disconnect(&mut self, n: usize) -> Option<String> {
        if !self.connected.remove(&n) {
            return None;
        }
        self.last.retain(|k, _| k.0 != n);
        Some(format!("pad {n} disconnected"))
    }

    pub fn button(&mut self, n: usize, name: &'static str, down: bool) -> Option<String> {
        let v = i32::from(down);
        if self.changed((n, name, false), v) {
            Some(format!("pad {n} button {name} {v}"))
        } else {
            None
        }
    }

    pub fn axis(&mut self, n: usize, name: &'static str, value: f32) -> Option<String> {
        let q = quantize(value);
        if self.changed((n, name, true), q) {
            Some(format!("pad {n} axis {name} {}", format_milli(q)))
        } else {
            None
        }
    }

    /// Records `v`; true if it differs from the last report (initially everything is 0).
    fn changed(&mut self, key: (usize, &'static str, bool), v: i32) -> bool {
        let old = self.last.insert(key, v).unwrap_or(0);
        old != v
    }
}

/// Clamps to -1..1, applies the deadzone and rounds to thousandths.
pub fn quantize(v: f32) -> i32 {
    if !v.is_finite() || v.abs() < DEADZONE {
        return 0;
    }
    (v.clamp(-1.0, 1.0) * 1000.0).round() as i32
}

/// `500` → `0.5`, `-1000` → `-1`, `0` → `0`.
pub fn format_milli(q: i32) -> String {
    let s = format!("{:.3}", q as f64 / 1000.0);
    let s = s.trim_end_matches('0').trim_end_matches('.');
    if s == "-0" { "0".to_string() } else { s.to_string() }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_values() {
        assert_eq!(format_milli(500), "0.5");
        assert_eq!(format_milli(-1000), "-1");
        assert_eq!(format_milli(0), "0");
        assert_eq!(format_milli(123), "0.123");
        assert_eq!(format_milli(-50), "-0.05");
    }

    #[test]
    fn quantize_rounds_and_deadzones() {
        assert_eq!(quantize(0.04), 0);
        assert_eq!(quantize(-0.049), 0);
        assert_eq!(quantize(0.12345), 123);
        assert_eq!(quantize(1.7), 1000);
        assert_eq!(quantize(f32::NAN), 0);
    }

    #[test]
    fn emits_on_change_only() {
        let mut s = PadState::default();
        assert_eq!(s.connect(0, "Pad\nOne"), Some("pad 0 connected Pad One".into()));
        assert_eq!(s.connect(0, "Pad"), None);
        assert_eq!(s.axis(0, "lx", 0.01), None);
        assert_eq!(s.axis(0, "lx", 0.5001), Some("pad 0 axis lx 0.5".into()));
        assert_eq!(s.axis(0, "lx", 0.4999), None);
        assert_eq!(s.axis(0, "lx", 0.02), Some("pad 0 axis lx 0".into()));
        assert_eq!(s.button(0, "a", false), None);
        assert_eq!(s.button(0, "a", true), Some("pad 0 button a 1".into()));
        assert_eq!(s.button(0, "a", true), None);
        assert_eq!(s.disconnect(0), Some("pad 0 disconnected".into()));
        assert_eq!(s.disconnect(0), None);
        // State is forgotten on disconnect.
        assert_eq!(s.connect(0, ""), Some("pad 0 connected gamepad".into()));
        assert_eq!(s.button(0, "a", true), Some("pad 0 button a 1".into()));
    }

    #[test]
    fn y_axes_point_down() {
        assert_eq!(axis_name(gilrs::Axis::LeftStickY), Some(("ly", -1.0)));
        assert_eq!(button_name(gilrs::Button::South), Some("a"));
        assert_eq!(button_name(gilrs::Button::Mode), None);
    }
}
