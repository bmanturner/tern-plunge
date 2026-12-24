//! The real-time mixer: sound-effect voices, one music track (with crossfade), bus volumes and the
//! final soft-clipped gain cap. It never touches a device; `audio` feeds it from the output callback
//! and `--render` calls it directly.

use std::f32::consts::FRAC_PI_2;
use std::sync::Arc;

use crate::protocol::Bus;
use crate::sound::Sound;

/// Most simultaneous effect voices; starting one more replaces the oldest.
pub const MAX_VOICES: usize = 128;
/// Most music tracks alive at once (current plus ones still fading out).
const MAX_TRACKS: usize = 8;
/// Length of the fade applied when a voice is stopped, in seconds (avoids clicks).
pub const STOP_FADE_SEC: f32 = 0.005;
/// Time for a bus volume to travel the full 0..1 range, in seconds (avoids zipper noise).
pub const VOLUME_RAMP_SEC: f32 = 0.01;
/// The soft clip is linear below this level and bends smoothly to 1 above it.
const KNEE: f32 = 0.8;

/// A command for the mixer, with sounds already resolved.
#[derive(Debug, Clone)]
pub enum MixCmd {
    Play { sound: Arc<Sound>, vol: f32, pan: f32, pitch: f32, voice: Option<String> },
    Stop(String),
    Music { id: String, sound: Arc<Sound>, vol: f32, looping: bool, fade: f32 },
    MusicStop { fade: f32 },
    Volume(Bus, f32),
}

#[derive(Debug, Clone)]
struct Voice {
    sound: Arc<Sound>,
    pos: f64,
    pitch: f64,
    gain_l: f32,
    gain_r: f32,
    name: Option<String>,
    /// Remaining gain of the stop fade; `None` while playing normally.
    release: Option<f32>,
}

#[derive(Debug, Clone)]
struct Track {
    id: String,
    sound: Arc<Sound>,
    pos: f64,
    vol: f32,
    looping: bool,
    /// Fade level 0..1; the gain is `sin(level * pi/2)` (equal-power crossfade).
    level: f32,
    /// Level change per second (positive: fading in, negative: fading out).
    fade_rate: f32,
    dying: bool,
}

#[derive(Debug, Clone, Copy)]
struct Ramp {
    cur: f32,
    target: f32,
}

impl Ramp {
    fn new(v: f32) -> Ramp {
        Ramp { cur: v, target: v }
    }

    #[inline]
    fn next(&mut self, step: f32) -> f32 {
        let d = self.target - self.cur;
        if d.abs() <= step {
            self.cur = self.target;
        } else {
            self.cur += step.copysign(d);
        }
        self.cur
    }
}

/// The mixer state. Output is interleaved stereo `f32` at `rate`.
#[derive(Debug, Clone)]
pub struct Mixer {
    rate: u32,
    max_gain: f32,
    voices: Vec<Voice>,
    tracks: Vec<Track>,
    master: Ramp,
    sfx: Ramp,
    music: Ramp,
    sfx_buf: Vec<f32>,
    music_buf: Vec<f32>,
}

impl Mixer {
    /// `max_gain` (0..1) caps the master gain; the output never exceeds it.
    pub fn new(rate: u32, max_gain: f32) -> Mixer {
        Mixer {
            rate: rate.max(1),
            max_gain: max_gain.clamp(0.0, 1.0),
            voices: Vec::with_capacity(MAX_VOICES),
            tracks: Vec::with_capacity(MAX_TRACKS),
            master: Ramp::new(1.0),
            sfx: Ramp::new(1.0),
            music: Ramp::new(1.0),
            sfx_buf: Vec::new(),
            music_buf: Vec::new(),
        }
    }

    pub fn rate(&self) -> u32 {
        self.rate
    }

    /// Changes the output rate (the device's); playback positions are kept.
    pub fn set_rate(&mut self, rate: u32) {
        self.rate = rate.max(1);
    }

    /// No voice and no music track is playing.
    pub fn is_idle(&self) -> bool {
        self.voices.is_empty() && self.tracks.is_empty()
    }

    /// Nothing will ever end by itself: no effect voices, and only looping music that is not fading out.
    pub fn only_looping_music(&self) -> bool {
        self.voices.is_empty() && self.tracks.iter().all(|t| t.looping && !t.dying)
    }

    pub fn handle(&mut self, cmd: MixCmd) {
        match cmd {
            MixCmd::Play { sound, vol, pan, pitch, voice } => {
                if self.voices.len() >= MAX_VOICES {
                    self.voices.remove(0);
                }
                self.voices.push(Voice {
                    sound,
                    pos: 0.0,
                    pitch: pitch as f64,
                    gain_l: vol * (1.0 - pan).min(1.0),
                    gain_r: vol * (1.0 + pan).min(1.0),
                    name: voice,
                    release: None,
                });
            }
            MixCmd::Stop(name) => {
                for v in &mut self.voices {
                    if v.release.is_none() && v.name.as_deref() == Some(name.as_str()) {
                        v.release = Some(1.0);
                    }
                }
            }
            MixCmd::Music { id, sound, vol, looping, fade } => {
                if let Some(t) = self.tracks.iter_mut().find(|t| !t.dying && t.id == id) {
                    // Already the current track: keep playing, take the new settings.
                    t.vol = vol;
                    t.looping = looping;
                    return;
                }
                for t in &mut self.tracks {
                    fade_out(t, fade);
                }
                if self.tracks.len() >= MAX_TRACKS {
                    self.tracks.remove(0);
                }
                let (level, fade_rate) = if fade > 0.0 { (0.0, 1.0 / fade) } else { (1.0, 0.0) };
                self.tracks.push(Track { id, sound, pos: 0.0, vol, looping, level, fade_rate, dying: false });
            }
            MixCmd::MusicStop { fade } => {
                for t in &mut self.tracks {
                    fade_out(t, fade);
                }
            }
            MixCmd::Volume(bus, v) => {
                let v = v.clamp(0.0, 1.0);
                match bus {
                    Bus::Master => self.master.target = v,
                    Bus::Sfx => self.sfx.target = v,
                    Bus::Music => self.music.target = v,
                }
            }
        }
    }

    /// Mixes the next `out.len() / 2` frames into `out` (interleaved stereo), overwriting it.
    pub fn render(&mut self, out: &mut [f32]) {
        let n = out.len() & !1;
        let out = &mut out[..n];
        let rate = self.rate as f64;
        let release_step = 1.0 / (STOP_FADE_SEC * self.rate as f32);
        let fade_scale = 1.0 / self.rate as f32;

        self.sfx_buf.clear();
        self.sfx_buf.resize(n, 0.0);
        self.music_buf.clear();
        self.music_buf.resize(n, 0.0);

        let sfx_buf = &mut self.sfx_buf;
        self.voices.retain_mut(|v| render_voice(v, sfx_buf, rate, release_step));
        let music_buf = &mut self.music_buf;
        self.tracks.retain_mut(|t| render_track(t, music_buf, rate, fade_scale));

        let ramp_step = 1.0 / (VOLUME_RAMP_SEC * self.rate as f32);
        let cap = self.max_gain;
        for (i, frame) in out.chunks_exact_mut(2).enumerate() {
            let gm = self.master.next(ramp_step).min(cap);
            let gs = self.sfx.next(ramp_step);
            let gu = self.music.next(ramp_step);
            for c in 0..2 {
                let x = self.sfx_buf[2 * i + c] * gs + self.music_buf[2 * i + c] * gu;
                frame[c] = if cap > 0.0 { cap * soft_clip(x * gm / cap) } else { 0.0 };
            }
        }
    }
}

fn fade_out(t: &mut Track, fade: f32) {
    if t.dying {
        return;
    }
    t.dying = true;
    if fade > 0.0 {
        t.fade_rate = -1.0 / fade;
    } else {
        t.level = 0.0;
        t.fade_rate = 0.0;
    }
}

/// Adds one voice into `buf`; returns false once it has finished.
fn render_voice(v: &mut Voice, buf: &mut [f32], rate: f64, release_step: f32) -> bool {
    let s = &*v.sound;
    let frames = s.frames();
    let step = v.pitch * s.rate as f64 / rate;
    for out in buf.chunks_exact_mut(2) {
        let i = v.pos as usize;
        if i >= frames {
            return false;
        }
        let mut g = 1.0;
        if let Some(r) = v.release.as_mut() {
            *r -= release_step;
            if *r <= 0.0 {
                return false;
            }
            g = *r;
        }
        let frac = (v.pos - i as f64) as f32;
        let (l0, r0) = s.frame(i);
        let (l1, r1) = if i + 1 < frames { s.frame(i + 1) } else { (0.0, 0.0) };
        out[0] += (l0 + (l1 - l0) * frac) * v.gain_l * g;
        out[1] += (r0 + (r1 - r0) * frac) * v.gain_r * g;
        v.pos += step;
    }
    true
}

/// Adds one music track into `buf`; returns false once it has ended or faded out.
fn render_track(t: &mut Track, buf: &mut [f32], rate: f64, fade_scale: f32) -> bool {
    let s = &*t.sound;
    let frames = s.frames();
    if frames == 0 || (t.dying && t.level <= 0.0) {
        return false;
    }
    let step = s.rate as f64 / rate;
    let len = frames as f64;
    for out in buf.chunks_exact_mut(2) {
        if t.pos >= len {
            if !t.looping {
                return false;
            }
            t.pos %= len;
        }
        if t.fade_rate != 0.0 {
            t.level += t.fade_rate * fade_scale;
            if t.level >= 1.0 {
                t.level = 1.0;
                t.fade_rate = 0.0;
            } else if t.level <= 0.0 {
                t.level = 0.0;
                return false;
            }
        }
        let i = (t.pos as usize).min(frames - 1);
        let frac = (t.pos - i as f64) as f32;
        let next = if i + 1 < frames {
            s.frame(i + 1)
        } else if t.looping {
            s.frame(0)
        } else {
            (0.0, 0.0)
        };
        let (l0, r0) = s.frame(i);
        let g = t.vol * (t.level * FRAC_PI_2).sin();
        out[0] += (l0 + (next.0 - l0) * frac) * g;
        out[1] += (r0 + (next.1 - r0) * frac) * g;
        t.pos += step;
    }
    true
}

/// Identity below `KNEE`, then bends smoothly towards (never past) 1.
#[inline]
pub fn soft_clip(x: f32) -> f32 {
    let a = x.abs();
    if a <= KNEE {
        x
    } else {
        (KNEE + (1.0 - KNEE) * ((a - KNEE) / (1.0 - KNEE)).tanh()).copysign(x)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dc(frames: usize, value: f32) -> Arc<Sound> {
        Arc::new(Sound { rate: 1000, channels: 1, data: vec![value; frames] })
    }

    fn play(m: &mut Mixer, s: &Arc<Sound>, vol: f32, pan: f32, voice: Option<&str>) {
        m.handle(MixCmd::Play { sound: s.clone(), vol, pan, pitch: 1.0, voice: voice.map(String::from) });
    }

    #[test]
    fn soft_clip_is_bounded_and_linear_below_knee() {
        assert_eq!(soft_clip(0.5), 0.5);
        assert_eq!(soft_clip(-0.8), -0.8);
        for x in [0.81f32, 1.0, 2.0, 50.0, 1e9] {
            let y = soft_clip(x);
            assert!(y > KNEE && y <= 1.0, "{x} -> {y}");
            assert_eq!(soft_clip(-x), -y);
        }
    }

    #[test]
    fn voice_plays_and_ends() {
        let mut m = Mixer::new(1000, 1.0);
        let s = dc(10, 0.5);
        play(&mut m, &s, 1.0, 0.0, None);
        let mut out = vec![0.0; 40];
        m.render(&mut out);
        assert_eq!(out[0], 0.5);
        assert_eq!(out[1], 0.5);
        assert_eq!(out[30], 0.0);
        assert!(m.is_idle());
    }

    #[test]
    fn pan_hard_left_silences_right() {
        let mut m = Mixer::new(1000, 1.0);
        let s = dc(10, 0.5);
        play(&mut m, &s, 1.0, -1.0, None);
        let mut out = vec![0.0; 8];
        m.render(&mut out);
        assert_eq!((out[0], out[1]), (0.5, 0.0));
    }

    #[test]
    fn voice_cap_replaces_oldest() {
        let mut m = Mixer::new(1000, 1.0);
        let s = dc(100, 0.001);
        for _ in 0..MAX_VOICES + 10 {
            play(&mut m, &s, 1.0, 0.0, None);
        }
        assert_eq!(m.voices.len(), MAX_VOICES);
    }

    #[test]
    fn stop_fades_named_voice_only() {
        let mut m = Mixer::new(1000, 1.0);
        let s = dc(1000, 0.25);
        play(&mut m, &s, 1.0, -1.0, Some("a"));
        play(&mut m, &s, 1.0, 1.0, Some("b"));
        m.handle(MixCmd::Stop("a".into()));
        let mut out = vec![0.0; 40];
        m.render(&mut out);
        assert_eq!(out[38], 0.0);
        assert_eq!(out[39], 0.25);
        assert_eq!(m.voices.len(), 1);
    }

    #[test]
    fn zero_max_gain_is_silent() {
        let mut m = Mixer::new(1000, 0.0);
        let s = dc(10, 0.5);
        play(&mut m, &s, 1.0, 0.0, None);
        let mut out = vec![1.0; 8];
        m.render(&mut out);
        assert!(out.iter().all(|&x| x == 0.0));
    }
}
