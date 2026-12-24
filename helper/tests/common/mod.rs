//! Shared helpers for the integration tests. Nothing here opens an audio device: renders use
//! `--render`, and live-mode tests never send `load`.
#![allow(dead_code)]

use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

pub const RATE: f64 = 48_000.0;

pub fn bin() -> &'static str {
    env!("CARGO_BIN_EXE_plunge-helper")
}

/// A fresh scratch directory for one test.
pub fn scratch(name: &str) -> PathBuf {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("plunge-helper-tests").join(name);
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

/// Writes a 48 kHz float WAV. `left`/`right` select which channels carry the sine (a mono file when
/// `stereo` is false).
pub fn write_tone(path: &Path, secs: f64, freq: f64, amp: f32, stereo: Option<(bool, bool)>) {
    let channels = if stereo.is_some() { 2 } else { 1 };
    let spec = hound::WavSpec {
        channels,
        sample_rate: 48_000,
        bits_per_sample: 32,
        sample_format: hound::SampleFormat::Float,
    };
    let mut w = hound::WavWriter::create(path, spec).unwrap();
    let n = (secs * RATE) as usize;
    for i in 0..n {
        let s = amp * (2.0 * std::f64::consts::PI * freq * i as f64 / RATE).sin() as f32;
        match stereo {
            None => w.write_sample(s).unwrap(),
            Some((l, r)) => {
                w.write_sample(if l { s } else { 0.0 }).unwrap();
                w.write_sample(if r { s } else { 0.0 }).unwrap();
            }
        }
    }
    w.finalize().unwrap();
}

/// A rendered stereo buffer.
pub struct Render {
    pub left: Vec<f32>,
    pub right: Vec<f32>,
    pub stdout: String,
}

impl Render {
    fn frame_range(&self, from_ms: f64, to_ms: f64) -> std::ops::Range<usize> {
        let a = ((from_ms * RATE / 1000.0) as usize).min(self.left.len());
        let b = ((to_ms * RATE / 1000.0) as usize).min(self.left.len());
        a..b.max(a)
    }

    /// RMS of the left channel between two times.
    pub fn rms_l(&self, from_ms: f64, to_ms: f64) -> f64 {
        rms(&self.left[self.frame_range(from_ms, to_ms)])
    }

    pub fn rms_r(&self, from_ms: f64, to_ms: f64) -> f64 {
        rms(&self.right[self.frame_range(from_ms, to_ms)])
    }

    pub fn peak(&self) -> f32 {
        self.left.iter().chain(&self.right).fold(0.0f32, |m, s| m.max(s.abs()))
    }

    /// Time of the last sample louder than `eps`, in ms.
    pub fn last_sound_ms(&self, eps: f32) -> f64 {
        let last = (0..self.left.len()).rev().find(|&i| self.left[i].abs() > eps || self.right[i].abs() > eps);
        last.map_or(0.0, |i| i as f64 * 1000.0 / RATE)
    }

    pub fn duration_ms(&self) -> f64 {
        self.left.len() as f64 * 1000.0 / RATE
    }
}

pub fn rms(s: &[f32]) -> f64 {
    if s.is_empty() {
        return 0.0;
    }
    (s.iter().map(|&x| (x as f64) * (x as f64)).sum::<f64>() / s.len() as f64).sqrt()
}

/// Runs `--render out.wav --script script.txt` in `dir` (relative `load` paths resolve there).
pub fn render(dir: &Path, script: &str, extra: &[&str]) -> Render {
    std::fs::write(dir.join("script.txt"), script).unwrap();
    let out = Command::new(bin())
        .current_dir(dir)
        .args(["--render", "out.wav", "--script", "script.txt"])
        .args(extra)
        .stdin(Stdio::null())
        .output()
        .unwrap();
    let stdout = String::from_utf8_lossy(&out.stdout).into_owned();
    assert!(out.status.success(), "render failed: {:?}\n{stdout}", out.status);
    let mut reader = hound::WavReader::open(dir.join("out.wav")).unwrap();
    let spec = reader.spec();
    assert_eq!((spec.channels, spec.sample_rate), (2, 48_000));
    let samples: Vec<f32> = reader.samples::<f32>().map(Result::unwrap).collect();
    let left = samples.iter().step_by(2).copied().collect();
    let right = samples.iter().skip(1).step_by(2).copied().collect();
    Render { left, right, stdout }
}

/// A live-mode helper process (stdin/stdout piped).
pub struct Live {
    pub child: Child,
}

impl Live {
    pub fn start(args: &[&str]) -> Live {
        let child = Command::new(bin())
            .args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        Live { child }
    }

    pub fn send(&mut self, bytes: &[u8]) {
        let stdin = self.child.stdin.as_mut().unwrap();
        stdin.write_all(bytes).unwrap();
        stdin.flush().unwrap();
    }

    pub fn close_stdin(&mut self) {
        drop(self.child.stdin.take());
    }

    /// Waits up to `timeout` for exit; returns (exited cleanly in time, stdout lines).
    pub fn finish(mut self, timeout: Duration) -> (bool, Vec<String>) {
        let start = Instant::now();
        let ok = loop {
            match self.child.try_wait().unwrap() {
                Some(status) => break status.success(),
                None if start.elapsed() > timeout => {
                    let _ = self.child.kill();
                    let _ = self.child.wait();
                    break false;
                }
                None => std::thread::sleep(Duration::from_millis(10)),
            }
        };
        let mut out = String::new();
        self.child.stdout.take().unwrap().read_to_string(&mut out).unwrap();
        (ok, out.lines().map(String::from).collect())
    }
}
