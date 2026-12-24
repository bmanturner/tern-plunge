//! Offline render tests: scripted command lists mixed to WAV and checked sample by sample.
//! Silent: `--render` never opens an audio device.

mod common;

use common::{render, scratch, write_tone};

/// RMS of a 0.25-amplitude sine.
const TONE_RMS: f64 = 0.25 / std::f64::consts::SQRT_2;

fn close(actual: f64, expected: f64, tol: f64) -> bool {
    (actual - expected).abs() <= tol
}

#[test]
fn silence_before_play_and_energy_after() {
    let dir = scratch("silence_energy");
    write_tone(&dir.join("tone.wav"), 0.5, 440.0, 0.25, None);
    let r = render(&dir, "@0 load tone tone.wav\n@100 play tone\n", &[]);
    assert!(r.stdout.starts_with("ready "), "{}", r.stdout);
    assert!(r.stdout.contains("loaded tone 24000"), "{}", r.stdout);
    assert_eq!(r.rms_l(0.0, 99.0), 0.0);
    assert_eq!(r.rms_r(0.0, 99.0), 0.0);
    assert!(close(r.rms_l(110.0, 590.0), TONE_RMS, 0.005), "{}", r.rms_l(110.0, 590.0));
    assert!(close(r.rms_r(110.0, 590.0), TONE_RMS, 0.005));
    // Renders until the sound has finished.
    assert!(close(r.last_sound_ms(1e-3), 600.0, 5.0), "{}", r.last_sound_ms(1e-3));
}

#[test]
fn volume_scales_linearly() {
    let dir = scratch("volume");
    write_tone(&dir.join("tone.wav"), 0.5, 440.0, 0.25, None);
    let load = "@0 load tone tone.wav\n";
    let base = render(&dir, &format!("{load}@0 play tone\n"), &[]).rms_l(50.0, 450.0);
    for extra in ["@0 play tone vol=0.5\n", "@0 volume sfx 0.5\n@0 play tone\n", "@0 volume master 0.5\n@0 play tone\n"] {
        let half = render(&dir, &format!("{load}{extra}"), &[]).rms_l(50.0, 450.0);
        assert!(close(half / base, 0.5, 0.01), "{extra}: {half} / {base}");
    }
    // The music bus does not touch effects.
    let other = render(&dir, &format!("{load}@0 volume music 0.1\n@0 play tone\n"), &[]).rms_l(50.0, 450.0);
    assert!(close(other / base, 1.0, 0.001));
    // Two voices add up.
    let double = render(&dir, &format!("{load}@0 play tone\n@0 play tone\n"), &[]).rms_l(50.0, 450.0);
    assert!(close(double / base, 2.0, 0.01), "{double} / {base}");
}

#[test]
fn pan_balances_channels() {
    let dir = scratch("pan");
    write_tone(&dir.join("tone.wav"), 0.5, 440.0, 0.25, None);
    let left = render(&dir, "@0 load t tone.wav\n@0 play t pan=-1\n", &[]);
    assert!(close(left.rms_l(50.0, 450.0), TONE_RMS, 0.005));
    assert_eq!(left.rms_r(0.0, 600.0), 0.0);
    let right = render(&dir, "@0 load t tone.wav\n@0 play t pan=1\n", &[]);
    assert_eq!(right.rms_l(0.0, 600.0), 0.0);
    assert!(close(right.rms_r(50.0, 450.0), TONE_RMS, 0.005));
    let half = render(&dir, "@0 load t tone.wav\n@0 play t pan=0.5\n", &[]);
    let ratio = half.rms_l(50.0, 450.0) / half.rms_r(50.0, 450.0);
    assert!(close(ratio, 0.5, 0.01), "{ratio}");
}

#[test]
fn pitch_changes_duration() {
    let dir = scratch("pitch");
    write_tone(&dir.join("tone.wav"), 0.5, 440.0, 0.25, None);
    for (pitch, expect_ms) in [(1.0, 500.0), (2.0, 250.0), (0.5, 1000.0)] {
        let r = render(&dir, &format!("@0 load t tone.wav\n@0 play t pitch={pitch}\n"), &[]);
        let end = r.last_sound_ms(1e-3);
        assert!(close(end, expect_ms, 5.0), "pitch {pitch}: ends at {end} ms");
    }
}

#[test]
fn music_loops_or_ends() {
    let dir = scratch("music_loop");
    write_tone(&dir.join("tone.wav"), 0.2, 440.0, 0.25, None);
    let looped = render(&dir, "@0 load t tone.wav\n@0 music t\n@1000 end\n", &[]);
    assert!(close(looped.duration_ms(), 1000.0, 0.1));
    assert!(close(looped.rms_l(800.0, 1000.0), TONE_RMS, 0.005), "{}", looped.rms_l(800.0, 1000.0));
    let once = render(&dir, "@0 load t tone.wav\n@0 music t loop=0\n@1000 end\n", &[]);
    assert!(close(once.rms_l(10.0, 190.0), TONE_RMS, 0.005));
    assert_eq!(once.rms_l(210.0, 1000.0), 0.0);
    // Looping music alone ends the render one second after the last line.
    let open = render(&dir, "@0 load t tone.wav\n@0 music t\n@500 ping 1\n", &[]);
    assert!(close(open.duration_ms(), 1500.0, 25.0), "{}", open.duration_ms());
    assert!(open.stdout.contains("pong 1"));
}

#[test]
fn music_crossfades_and_stops() {
    let dir = scratch("music_crossfade");
    write_tone(&dir.join("a.wav"), 0.5, 440.0, 0.25, Some((true, false)));
    write_tone(&dir.join("b.wav"), 0.5, 440.0, 0.25, Some((false, true)));
    let script = "@0 load a a.wav\n@0 load b b.wav\n@0 music a\n@500 music b fade=1\n\
                  @2000 music-stop fade=0.5\n@3000 end\n";
    let r = render(&dir, script, &[]);
    // Only a before the crossfade.
    assert!(close(r.rms_l(300.0, 500.0), TONE_RMS, 0.005));
    assert_eq!(r.rms_r(300.0, 500.0), 0.0);
    // Halfway through: both at equal power (sin(pi/4) of full level).
    let mid = TONE_RMS * std::f64::consts::FRAC_1_SQRT_2;
    assert!(close(r.rms_l(980.0, 1020.0), mid, 0.01), "{}", r.rms_l(980.0, 1020.0));
    assert!(close(r.rms_r(980.0, 1020.0), mid, 0.01), "{}", r.rms_r(980.0, 1020.0));
    // a fades out while b fades in.
    assert!(r.rms_l(600.0, 700.0) > r.rms_l(1300.0, 1400.0));
    assert!(r.rms_r(600.0, 700.0) < r.rms_r(1300.0, 1400.0));
    // After the fade: only b.
    assert_eq!(r.rms_l(1510.0, 2000.0), 0.0);
    assert!(close(r.rms_r(1600.0, 2000.0), TONE_RMS, 0.005));
    // music-stop fades b out over 0.5 s.
    assert!(r.rms_r(2100.0, 2200.0) > 0.05);
    assert_eq!(r.rms_r(2510.0, 3000.0), 0.0);
}

#[test]
fn music_same_track_keeps_playing() {
    let dir = scratch("music_same");
    write_tone(&dir.join("tone.wav"), 0.5, 440.0, 0.25, None);
    let r = render(&dir, "@0 load t tone.wav\n@0 music t\n@200 music t vol=0.5 fade=1\n@600 end\n", &[]);
    // No fade restart: the level changes straight to the new volume.
    assert!(close(r.rms_l(250.0, 600.0), TONE_RMS * 0.5, 0.005), "{}", r.rms_l(250.0, 600.0));
}

#[test]
fn max_gain_caps_output() {
    let dir = scratch("max_gain");
    write_tone(&dir.join("loud.wav"), 0.3, 440.0, 0.9, None);
    write_tone(&dir.join("quiet.wav"), 0.3, 440.0, 0.1, None);
    let loud = "@0 load l loud.wav\n@0 play l\n@0 play l\n@0 play l\n@0 play l\n";
    let uncapped = render(&dir, loud, &[]);
    assert!(uncapped.peak() <= 1.0 && uncapped.peak() > 0.95, "{}", uncapped.peak());
    let capped = render(&dir, loud, &["--max-gain", "0.2"]);
    assert!(capped.peak() <= 0.2 + 1e-6 && capped.peak() > 0.19, "{}", capped.peak());
    // Below the knee the cap is a plain gain: master is limited to 0.2.
    let quiet = render(&dir, "@0 load q quiet.wav\n@0 play q\n", &["--max-gain", "0.2"]);
    assert!(close(quiet.peak() as f64, 0.02, 0.001), "{}", quiet.peak());
    // Raising master cannot pass the cap.
    let raised = render(&dir, "@0 load q quiet.wav\n@0 volume master 1\n@0 play q\n", &["--max-gain", "0.2"]);
    assert!(close(raised.peak() as f64, 0.02, 0.001));
}

#[test]
fn stop_by_voice_name() {
    let dir = scratch("stop_voice");
    write_tone(&dir.join("tone.wav"), 1.0, 440.0, 0.25, None);
    let script = "@0 load t tone.wav\n@0 play t pan=-1 voice=a\n@0 play t pan=1 voice=b\n\
                  @300 stop a\n@300 stop nobody\n@800 end\n";
    let r = render(&dir, script, &[]);
    assert!(close(r.rms_l(100.0, 290.0), TONE_RMS, 0.005));
    assert_eq!(r.rms_l(310.0, 800.0), 0.0);
    assert!(close(r.rms_r(310.0, 800.0), TONE_RMS, 0.005));
}

#[test]
fn decodes_ogg_vorbis() {
    let dir = scratch("ogg");
    let fixture = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/click.ogg");
    let r = render(&dir, &format!("@0 load click {fixture}\n@10 play click\n"), &[]);
    let frames: usize = r
        .stdout
        .lines()
        .find_map(|l| l.strip_prefix("loaded click "))
        .unwrap_or_else(|| panic!("no loaded line: {}", r.stdout))
        .parse()
        .unwrap();
    assert!(frames > 100, "{frames}");
    assert_eq!(r.rms_l(0.0, 9.0), 0.0);
    assert!(r.rms_l(10.0, r.duration_ms()) > 1e-4);
}

#[test]
fn bad_lines_report_errors_and_continue() {
    let dir = scratch("errors");
    write_tone(&dir.join("tone.wav"), 0.1, 440.0, 0.25, None);
    let script = "@0 bogus\n@0 play nosuch\n@0 load t tone.wav\n@0 play t vol=abc\n@0 pads on\n\
                  garbage line\n@0 load u missing.ogg\n@0 load v script.txt\n@10 ping 5\n@20 play t\n";
    let r = render(&dir, script, &[]);
    let errors: Vec<&str> = r.stdout.lines().filter(|l| l.starts_with("error ")).collect();
    assert_eq!(errors.len(), 7, "{}", r.stdout);
    for want in ["unknown command bogus", "unknown sound nosuch", "abc", "pads", "script line 6", "load u", "load v"] {
        assert!(errors.iter().any(|e| e.contains(want)), "missing {want}: {}", r.stdout);
    }
    assert!(r.stdout.contains("loaded t 4800"));
    assert!(r.stdout.contains("pong 5"));
    assert!(r.rms_l(25.0, 100.0) > 0.1);
}
