//! Parsing of host → helper command lines.

/// A volume bus.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Bus {
    Master,
    Sfx,
    Music,
}

/// One parsed stdin command.
#[derive(Debug, Clone, PartialEq)]
pub enum Command {
    Load { id: String, path: String },
    Play { id: String, vol: f32, pan: f32, pitch: f32, voice: Option<String> },
    Stop { voice: String },
    Music { id: String, vol: f32, looping: bool, fade: f32 },
    MusicStop { fade: f32 },
    Volume { bus: Bus, value: f32 },
    Pads(bool),
    Ping(String),
    Quit,
}

/// Largest per-sound `vol` accepted by `play` and `music` (values above are clamped).
pub const MAX_VOL: f32 = 4.0;
/// Pitch range accepted by `play` (values outside are clamped).
pub const MIN_PITCH: f32 = 0.05;
pub const MAX_PITCH: f32 = 8.0;
/// Longest fade accepted, in seconds.
pub const MAX_FADE: f32 = 60.0;

/// Splits off the first whitespace-separated word; returns `(word, rest)` with `rest` left-trimmed.
pub fn word(s: &str) -> (&str, &str) {
    let s = s.trim_start();
    match s.find(char::is_whitespace) {
        Some(i) => (&s[..i], s[i..].trim_start()),
        None => (s, ""),
    }
}

/// Parses one line. `Ok(None)` for blank lines and `#` comments.
pub fn parse(line: &str) -> Result<Option<Command>, String> {
    let line = line.trim();
    if line.is_empty() || line.starts_with('#') {
        return Ok(None);
    }
    let (cmd, rest) = word(line);
    let command = match cmd {
        "load" => {
            let (id, path) = word(rest);
            if id.is_empty() || path.is_empty() {
                return Err("usage: load <id> <path>".into());
            }
            Command::Load { id: id.into(), path: path.into() }
        }
        "play" => {
            let (id, rest) = word(rest);
            if id.is_empty() {
                return Err("usage: play <id> [vol=1] [pan=0] [pitch=1] [voice=<name>]".into());
            }
            let (mut vol, mut pan, mut pitch, mut voice) = (1.0, 0.0, 1.0, None);
            for (k, v) in fields(rest)? {
                match k {
                    "vol" => vol = number(k, v, 0.0, MAX_VOL)?,
                    "pan" => pan = number(k, v, -1.0, 1.0)?,
                    "pitch" => pitch = number(k, v, MIN_PITCH, MAX_PITCH)?,
                    "voice" if !v.is_empty() => voice = Some(v.to_string()),
                    _ => return Err(format!("play: bad field {k}={v}")),
                }
            }
            Command::Play { id: id.into(), vol, pan, pitch, voice }
        }
        "stop" => Command::Stop { voice: single(rest, "usage: stop <voice>")?.into() },
        "music" => {
            let (id, rest) = word(rest);
            if id.is_empty() {
                return Err("usage: music <id> [vol=1] [loop=1] [fade=0]".into());
            }
            let (mut vol, mut looping, mut fade) = (1.0, true, 0.0);
            for (k, v) in fields(rest)? {
                match k {
                    "vol" => vol = number(k, v, 0.0, MAX_VOL)?,
                    "loop" => looping = flag(k, v)?,
                    "fade" => fade = number(k, v, 0.0, MAX_FADE)?,
                    _ => return Err(format!("music: bad field {k}={v}")),
                }
            }
            Command::Music { id: id.into(), vol, looping, fade }
        }
        "music-stop" => {
            let mut fade = 0.0;
            for (k, v) in fields(rest)? {
                match k {
                    "fade" => fade = number(k, v, 0.0, MAX_FADE)?,
                    _ => return Err(format!("music-stop: bad field {k}={v}")),
                }
            }
            Command::MusicStop { fade }
        }
        "volume" => {
            let usage = "usage: volume <master|sfx|music> <0..1>";
            let (bus, rest) = word(rest);
            let bus = match bus {
                "master" => Bus::Master,
                "sfx" => Bus::Sfx,
                "music" => Bus::Music,
                _ => return Err(usage.into()),
            };
            let value = number("volume", single(rest, usage)?, 0.0, 1.0)?;
            Command::Volume { bus, value }
        }
        "pads" => match single(rest, "usage: pads on|off")? {
            "on" => Command::Pads(true),
            "off" => Command::Pads(false),
            _ => return Err("usage: pads on|off".into()),
        },
        "ping" => Command::Ping(single(rest, "usage: ping <n>")?.into()),
        "quit" => {
            if !rest.is_empty() {
                return Err("usage: quit".into());
            }
            Command::Quit
        }
        _ => return Err(format!("unknown command {cmd}")),
    };
    Ok(Some(command))
}

/// Exactly one word.
fn single<'a>(rest: &'a str, usage: &str) -> Result<&'a str, String> {
    let (w, more) = word(rest);
    if w.is_empty() || !more.is_empty() {
        return Err(usage.into());
    }
    Ok(w)
}

fn fields(rest: &str) -> Result<Vec<(&str, &str)>, String> {
    rest.split_whitespace()
        .map(|tok| tok.split_once('=').ok_or_else(|| format!("expected key=value, got {tok}")))
        .collect()
}

/// A finite number clamped to `[min, max]`.
fn number(key: &str, v: &str, min: f32, max: f32) -> Result<f32, String> {
    match v.parse::<f32>() {
        Ok(x) if x.is_finite() => Ok(x.clamp(min, max)),
        _ => Err(format!("{key}: not a number: {v}")),
    }
}

fn flag(key: &str, v: &str) -> Result<bool, String> {
    match v {
        "1" | "true" | "on" => Ok(true),
        "0" | "false" | "off" => Ok(false),
        _ => Err(format!("{key}: expected 0 or 1, got {v}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_play_with_fields() {
        let c = parse("play hit vol=0.5 pan=-2 pitch=1.5 voice=v1").unwrap().unwrap();
        assert_eq!(
            c,
            Command::Play { id: "hit".into(), vol: 0.5, pan: -1.0, pitch: 1.5, voice: Some("v1".into()) }
        );
        let c = parse("play hit").unwrap().unwrap();
        assert_eq!(c, Command::Play { id: "hit".into(), vol: 1.0, pan: 0.0, pitch: 1.0, voice: None });
    }

    #[test]
    fn load_keeps_spaces_in_path() {
        let c = parse("load a  sounds/my file.ogg ").unwrap().unwrap();
        assert_eq!(c, Command::Load { id: "a".into(), path: "sounds/my file.ogg".into() });
    }

    #[test]
    fn music_defaults_and_flags() {
        let c = parse("music theme fade=2 loop=0").unwrap().unwrap();
        assert_eq!(c, Command::Music { id: "theme".into(), vol: 1.0, looping: false, fade: 2.0 });
        assert_eq!(parse("music-stop").unwrap().unwrap(), Command::MusicStop { fade: 0.0 });
    }

    #[test]
    fn rejects_bad_input() {
        for bad in [
            "frobnicate",
            "play",
            "play x vol=abc",
            "play x vol=NaN",
            "play x loud",
            "play x speed=2",
            "stop",
            "stop a b",
            "volume",
            "volume bass 1",
            "volume sfx",
            "pads maybe",
            "ping",
            "music x loop=2",
            "load x",
        ] {
            assert!(parse(bad).is_err(), "{bad} should fail");
        }
    }

    #[test]
    fn ignores_blank_and_comment() {
        assert_eq!(parse("   ").unwrap(), None);
        assert_eq!(parse("# note").unwrap(), None);
    }

    #[test]
    fn volume_and_pads() {
        assert_eq!(
            parse("volume music 0.25").unwrap().unwrap(),
            Command::Volume { bus: Bus::Music, value: 0.25 }
        );
        assert_eq!(parse("pads on").unwrap().unwrap(), Command::Pads(true));
        assert_eq!(parse("ping 7").unwrap().unwrap(), Command::Ping("7".into()));
    }
}
