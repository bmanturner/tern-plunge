//! Timed scripts (`@<ms> <line>`), used by `--render --script` and `--fake-pads`.

/// One timed line.
#[derive(Debug, Clone, PartialEq)]
pub struct Timed {
    pub ms: f64,
    pub text: String,
}

/// Parses a script. Blank lines and `#` comments are skipped. Returns the events sorted by time
/// (stable, so lines with equal times keep their order) and one message per malformed line.
pub fn parse(text: &str) -> (Vec<Timed>, Vec<String>) {
    let mut events = Vec::new();
    let mut errors = Vec::new();
    for (i, raw) in text.lines().enumerate() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        match parse_line(line) {
            Some(ev) => events.push(ev),
            None => errors.push(format!("script line {}: expected @<ms> <line>, got {line}", i + 1)),
        }
    }
    events.sort_by(|a, b| a.ms.total_cmp(&b.ms));
    (events, errors)
}

fn parse_line(line: &str) -> Option<Timed> {
    let rest = line.strip_prefix('@')?;
    let (time, text) = crate::protocol::word(rest);
    let ms = time.parse::<f64>().ok().filter(|t| t.is_finite() && *t >= 0.0)?;
    if text.is_empty() {
        return None;
    }
    Some(Timed { ms, text: text.to_string() })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sorts_and_reports() {
        let (ev, err) = parse("# c\n@20 b\n\n@0 a x\n@20 c\nnope\n@-1 neg\n@5\n");
        assert_eq!(
            ev,
            vec![
                Timed { ms: 0.0, text: "a x".into() },
                Timed { ms: 20.0, text: "b".into() },
                Timed { ms: 20.0, text: "c".into() },
            ]
        );
        assert_eq!(err.len(), 3);
    }
}
