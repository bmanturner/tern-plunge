//! Plunge helper: a sound mixer and game-controller reader driven by a line protocol on stdin/stdout.
//! The protocol is fixed in `docs/design/architecture.md` ("Helper protocol") and documented in
//! `docs/engine/helper.md`.

pub mod app;
pub mod audio;
pub mod mixer;
pub mod pads;
pub mod protocol;
pub mod script;
pub mod sound;

use std::io::Write;

/// Version printed in the `ready <version>` line.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// Sample rate of offline renders (`--render`).
pub const RENDER_RATE: u32 = 48_000;

/// Writes one protocol line to stdout and flushes it. Line breaks inside `line` become spaces so a
/// message can never split into two. Write errors (host gone) are ignored; stdin EOF ends the process.
pub fn emit(line: &str) {
    let mut text = String::with_capacity(line.len() + 1);
    for c in line.chars() {
        text.push(if c == '\n' || c == '\r' { ' ' } else { c });
    }
    text.push('\n');
    let stdout = std::io::stdout();
    let mut lock = stdout.lock();
    let _ = lock.write_all(text.as_bytes());
    let _ = lock.flush();
}

/// Emits `error <msg>`.
pub fn error(msg: &str) {
    emit(&format!("error {msg}"));
}
