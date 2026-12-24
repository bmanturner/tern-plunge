//! Live-mode protocol tests over stdin/stdout. Silent: no test sends a successful `load` (the only
//! command that opens the audio device), and pads come from `--fake-pads`, never hardware.

mod common;

use std::thread::sleep;
use std::time::Duration;

use common::{scratch, Live};

const WAIT: Duration = Duration::from_secs(5);

#[test]
fn ping_pong_then_exit_on_eof() {
    let mut h = Live::start(&[]);
    h.send(b"ping 1\n");
    h.close_stdin();
    let (ok, lines) = h.finish(WAIT);
    assert!(ok, "did not exit cleanly on EOF: {lines:?}");
    assert_eq!(lines, vec![format!("ready {}", env!("CARGO_PKG_VERSION")), "pong 1".to_string()]);
}

#[test]
fn bad_input_reports_errors_and_continues() {
    let mut h = Live::start(&["--max-gain", "0.2"]);
    h.send(b"frobnicate\nplay\n\xff\xfe junk\nload x /nonexistent/plunge/file.ogg\nplay nosuch\n");
    h.send(b"volume master 0.5\nstop a\nmusic-stop fade=1\npads\n\n# comment\nping 2");
    h.close_stdin();
    let (ok, lines) = h.finish(WAIT);
    assert!(ok, "{lines:?}");
    let errors = lines.iter().filter(|l| l.starts_with("error ")).count();
    assert_eq!(errors, 6, "{lines:?}");
    assert!(lines.iter().any(|l| l == "error unknown command frobnicate"));
    assert!(lines.iter().any(|l| l.starts_with("error load x: ")));
    assert!(lines.iter().any(|l| l == "error unknown sound nosuch"));
    assert_eq!(lines.last().map(String::as_str), Some("pong 2"));
}

#[test]
fn quit_exits_with_stdin_open() {
    let mut h = Live::start(&[]);
    h.send(b"quit\n");
    let (ok, lines) = h.finish(WAIT);
    assert!(ok);
    assert_eq!(lines.len(), 1);
}

#[test]
fn rejects_bad_arguments() {
    let out = std::process::Command::new(common::bin()).arg("--loud").output().unwrap();
    assert_eq!(out.status.code(), Some(2));
    assert!(out.stdout.is_empty());
}

fn fake_pads(name: &str, script: &str) -> String {
    let path = scratch(name).join("pads.txt");
    std::fs::write(&path, script).unwrap();
    path.to_string_lossy().into_owned()
}

#[test]
fn fake_pads_replay_after_pads_on() {
    let file = fake_pads(
        "pads_replay",
        "# a fake controller\n@0 pad 0 connected Fake Pad\n@20 pad 0 button a 1\n\
         @40 pad 0 axis lx 0.5\n@60 pad 0 button a 0\n",
    );
    let mut h = Live::start(&["--fake-pads", &file]);
    h.send(b"ping 1\n");
    sleep(Duration::from_millis(200));
    h.send(b"pads on\n");
    sleep(Duration::from_millis(300));
    h.close_stdin();
    let (ok, lines) = h.finish(WAIT);
    assert!(ok, "{lines:?}");
    assert_eq!(
        &lines[1..],
        ["pong 1", "pad 0 connected Fake Pad", "pad 0 button a 1", "pad 0 axis lx 0.5", "pad 0 button a 0"]
    );
}

#[test]
fn pads_never_start_without_pads_on() {
    let file = fake_pads("pads_idle", "@0 pad 0 connected Fake Pad\n@10 pad 0 button a 1\n");
    let mut h = Live::start(&["--fake-pads", &file]);
    h.send(b"ping 1\n");
    sleep(Duration::from_millis(200));
    h.close_stdin();
    let (ok, lines) = h.finish(WAIT);
    assert!(ok);
    assert!(lines.iter().all(|l| !l.starts_with("pad ")), "{lines:?}");
}

#[test]
fn pads_off_stops_replay() {
    let file = fake_pads("pads_off", "@0 pad 0 connected Fake Pad\n@600 pad 0 button a 1\n");
    let mut h = Live::start(&["--fake-pads", &file]);
    h.send(b"pads on\n");
    sleep(Duration::from_millis(150));
    h.send(b"pads off\n");
    sleep(Duration::from_millis(700));
    h.close_stdin();
    let (ok, lines) = h.finish(WAIT);
    assert!(ok);
    assert!(lines.iter().any(|l| l == "pad 0 connected Fake Pad"), "{lines:?}");
    assert!(lines.iter().all(|l| l != "pad 0 button a 1"), "{lines:?}");
}
