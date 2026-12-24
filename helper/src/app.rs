//! Command dispatch, the stdin loop (live mode) and the offline renderer (`--render`).

use std::collections::HashMap;
use std::io::BufRead;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use crate::audio::Live;
use crate::mixer::{MixCmd, Mixer};
use crate::pads::{self, Pads};
use crate::protocol::{self, Command};
use crate::sound::{self, Sound};
use crate::{emit, error, RENDER_RATE, VERSION};

/// Whether to keep reading commands.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Flow {
    Continue,
    Quit,
}

enum Sink {
    /// Mixing in-process: offline render, or live mode before (or without) an output device.
    Local(Mixer),
    Live(Live),
}

/// The helper's state: loaded sounds, the mixer (local or on the audio thread) and the pad reader.
pub struct App {
    sounds: HashMap<String, Arc<Sound>>,
    sink: Sink,
    /// Live mode: open the output device on the first successful `load`.
    open_device: bool,
    pads: Pads,
}

impl App {
    /// `live`: may open the audio output device. `max_gain` caps the master gain (0..1).
    pub fn new(live: bool, rate: u32, max_gain: f32, pads: pads::Source) -> App {
        App {
            sounds: HashMap::new(),
            sink: Sink::Local(Mixer::new(rate, max_gain)),
            open_device: live,
            pads: Pads::new(pads),
        }
    }

    /// Handles one input line. Never panics: bad input and internal failures print `error …`.
    pub fn line(&mut self, line: &str) -> Flow {
        match catch_unwind(AssertUnwindSafe(|| self.dispatch(line))) {
            Ok(flow) => flow,
            Err(_) => {
                error("internal failure while handling a command");
                Flow::Continue
            }
        }
    }

    /// The in-process mixer (offline render); `None` once mixing runs on the audio device.
    pub fn local_mixer(&mut self) -> Option<&mut Mixer> {
        match &mut self.sink {
            Sink::Local(m) => Some(m),
            Sink::Live(_) => None,
        }
    }

    /// Stops pad readers and audio, joining their threads.
    pub fn shutdown(&mut self) {
        self.pads.shutdown();
        if let Sink::Live(live) = std::mem::replace(&mut self.sink, Sink::Local(Mixer::new(RENDER_RATE, 0.0))) {
            drop(live);
        }
    }

    fn dispatch(&mut self, line: &str) -> Flow {
        match protocol::parse(line) {
            Err(e) => error(&e),
            Ok(None) => {}
            Ok(Some(cmd)) => return self.run(cmd),
        }
        Flow::Continue
    }

    fn run(&mut self, cmd: Command) -> Flow {
        match cmd {
            Command::Load { id, path } => match sound::load(Path::new(&path)) {
                Ok(s) => {
                    emit(&format!("loaded {id} {}", s.frames()));
                    self.sounds.insert(id, Arc::new(s));
                    self.ensure_device();
                }
                Err(e) => error(&format!("load {id}: {e}")),
            },
            Command::Play { id, vol, pan, pitch, voice } => {
                if let Some(sound) = self.sound(&id) {
                    self.send(MixCmd::Play { sound, vol, pan, pitch, voice });
                }
            }
            Command::Stop { voice } => self.send(MixCmd::Stop(voice)),
            Command::Music { id, vol, looping, fade } => {
                if let Some(sound) = self.sound(&id) {
                    self.send(MixCmd::Music { id, sound, vol, looping, fade });
                }
            }
            Command::MusicStop { fade } => self.send(MixCmd::MusicStop { fade }),
            Command::Volume { bus, value } => self.send(MixCmd::Volume(bus, value)),
            Command::Pads(on) => self.pads.set(on),
            Command::Ping(n) => emit(&format!("pong {n}")),
            Command::Quit => return Flow::Quit,
        }
        Flow::Continue
    }

    fn sound(&self, id: &str) -> Option<Arc<Sound>> {
        let s = self.sounds.get(id).cloned();
        if s.is_none() {
            error(&format!("unknown sound {id}"));
        }
        s
    }

    fn send(&mut self, cmd: MixCmd) {
        match &mut self.sink {
            Sink::Local(m) => m.handle(cmd),
            Sink::Live(l) => l.send(cmd),
        }
    }

    /// Opens the output device once (live mode only). On failure, reports it and keeps mixing locally
    /// (silently); later sounds still load.
    fn ensure_device(&mut self) {
        if !self.open_device {
            return;
        }
        self.open_device = false;
        let Sink::Local(mixer) = std::mem::replace(&mut self.sink, Sink::Local(Mixer::new(RENDER_RATE, 0.0)))
        else {
            return;
        };
        self.sink = match Live::start(mixer) {
            Ok(live) => Sink::Live(live),
            Err((e, mixer)) => {
                error(&e);
                Sink::Local(mixer)
            }
        };
    }
}

/// Parsed command-line options.
#[derive(Debug, Clone, PartialEq)]
pub struct Options {
    pub render: Option<PathBuf>,
    pub script: Option<PathBuf>,
    pub fake_pads: Option<PathBuf>,
    pub max_gain: f32,
}

pub const USAGE: &str = "usage: plunge-helper [--max-gain <0..1>] [--fake-pads <file>] \
[--render <out.wav> --script <file>]";

pub fn parse_args(args: &[String]) -> Result<Options, String> {
    let mut o = Options { render: None, script: None, fake_pads: None, max_gain: 1.0 };
    let mut it = args.iter();
    while let Some(a) = it.next() {
        let mut value = || it.next().cloned().ok_or_else(|| format!("{a} needs a value"));
        match a.as_str() {
            "--render" => o.render = Some(PathBuf::from(value()?)),
            "--script" => o.script = Some(PathBuf::from(value()?)),
            "--fake-pads" => o.fake_pads = Some(PathBuf::from(value()?)),
            "--max-gain" => {
                let v = value()?;
                o.max_gain = match v.parse::<f32>() {
                    Ok(x) if (0.0..=1.0).contains(&x) => x,
                    _ => return Err(format!("--max-gain must be within 0..1, got {v}")),
                };
            }
            _ => return Err(format!("unknown argument {a}")),
        }
    }
    if o.render.is_some() != o.script.is_some() {
        return Err("--render and --script go together".into());
    }
    Ok(o)
}

/// Entry point; returns the process exit code.
pub fn main_with_args(args: &[String]) -> i32 {
    if args.iter().any(|a| a == "--help" || a == "-h") {
        println!("{USAGE}");
        return 0;
    }
    if args.iter().any(|a| a == "--version") {
        println!("plunge-helper {VERSION}");
        return 0;
    }
    let opts = match parse_args(args) {
        Ok(o) => o,
        Err(e) => {
            eprintln!("plunge-helper: {e}\n{USAGE}");
            return 2;
        }
    };
    emit(&format!("ready {VERSION}"));
    match (&opts.render, &opts.script) {
        (Some(out), Some(script)) => render(out, script, opts.max_gain),
        _ => {
            let source = match &opts.fake_pads {
                Some(p) => pads::Source::Fake(p.clone()),
                None => pads::Source::Hardware,
            };
            live(App::new(true, RENDER_RATE, opts.max_gain, source));
            0
        }
    }
}

/// Reads stdin until EOF or `quit`, then shuts everything down.
fn live(mut app: App) {
    let stdin = std::io::stdin();
    let mut input = stdin.lock();
    let mut buf = Vec::with_capacity(256);
    loop {
        buf.clear();
        match input.read_until(b'\n', &mut buf) {
            Ok(0) => break,
            Ok(_) => {
                if app.line(&String::from_utf8_lossy(&buf)) == Flow::Quit {
                    break;
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(_) => break,
        }
    }
    app.shutdown();
}

/// Longest tail rendered after the last script line while sounds are still playing, in seconds.
const MAX_TAIL_SEC: u64 = 60;
/// Tail rendered when only looping music is left (it would never end), in seconds.
const LOOP_TAIL_SEC: u64 = 1;
const CHUNK: u64 = 1024;

/// Offline render: runs the timed script against a local mixer at 48 kHz and writes a stereo 32-bit
/// float WAV. Never opens an audio device.
fn render(out: &Path, script: &Path, max_gain: f32) -> i32 {
    let text = match std::fs::read(script) {
        Ok(b) => String::from_utf8_lossy(&b).into_owned(),
        Err(e) => {
            error(&format!("script {}: {e}", script.display()));
            return 1;
        }
    };
    let (events, errors) = crate::script::parse(&text);
    for e in errors {
        error(&e);
    }
    let rate = RENDER_RATE as u64;
    let mut app = App::new(false, RENDER_RATE, max_gain, pads::Source::Unavailable);
    let mut samples: Vec<f32> = Vec::new();
    let mut ended = false;
    for ev in &events {
        let target = (ev.ms * rate as f64 / 1000.0).round() as u64;
        render_until(&mut app, &mut samples, target);
        if ev.text.trim() == "end" || app.line(&ev.text) == Flow::Quit {
            ended = true;
            break;
        }
    }
    if !ended {
        let start = frames(&samples);
        loop {
            let Some(m) = app.local_mixer() else { break };
            if m.is_idle() {
                break;
            }
            let now = frames(&samples);
            if m.only_looping_music() {
                render_until(&mut app, &mut samples, now + LOOP_TAIL_SEC * rate);
                break;
            }
            if now >= start + MAX_TAIL_SEC * rate {
                break;
            }
            render_until(&mut app, &mut samples, now + CHUNK);
        }
    }
    app.shutdown();
    match write_wav(out, &samples) {
        Ok(()) => 0,
        Err(e) => {
            error(&format!("render {}: {e}", out.display()));
            1
        }
    }
}

fn frames(samples: &[f32]) -> u64 {
    (samples.len() / 2) as u64
}

fn render_until(app: &mut App, samples: &mut Vec<f32>, target: u64) {
    let Some(m) = app.local_mixer() else { return };
    while frames(samples) < target {
        let n = (target - frames(samples)).min(CHUNK) as usize;
        let start = samples.len();
        samples.resize(start + n * 2, 0.0);
        m.render(&mut samples[start..]);
    }
}

fn write_wav(path: &Path, samples: &[f32]) -> Result<(), hound::Error> {
    let spec = hound::WavSpec {
        channels: 2,
        sample_rate: RENDER_RATE,
        bits_per_sample: 32,
        sample_format: hound::SampleFormat::Float,
    };
    let mut w = hound::WavWriter::create(path, spec)?;
    for &s in samples {
        w.write_sample(s)?;
    }
    w.finalize()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(s: &str) -> Vec<String> {
        s.split_whitespace().map(String::from).collect()
    }

    #[test]
    fn parses_options() {
        let o = parse_args(&args("--render o.wav --script s.txt --max-gain 0.2")).unwrap();
        assert_eq!(o.render, Some(PathBuf::from("o.wav")));
        assert_eq!(o.script, Some(PathBuf::from("s.txt")));
        assert_eq!(o.max_gain, 0.2);
        assert!(parse_args(&args("--render o.wav")).is_err());
        assert!(parse_args(&args("--max-gain 2")).is_err());
        assert!(parse_args(&args("--max-gain")).is_err());
        assert!(parse_args(&args("--loud")).is_err());
    }
}
