//! Transfers that have ended, one per line of text. Stays on this device.

use std::path::{Path, PathBuf};

/// Older entries are dropped.
pub(crate) const KEPT: usize = 5000;
/// A peer chooses names, so their length is limited.
const LONGEST_TEXT: usize = 300;
/// A longer path is not remembered, since part of one is of no use.
const LONGEST_PATH: usize = 4096;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct HistoryEntry {
    /// When it ended, in seconds since 1970.
    pub time: u64,
    pub incoming: bool,
    /// Why it stopped, or `None` if everything arrived.
    pub error: Option<String>,
    pub total: u64,
    pub peer: String,
    /// The file name, or the number of files.
    pub label: String,
    /// The other device's ID, since names need not be unique. Only compared
    /// with others. Empty in entries from before 2026-12-24.
    pub peer_id: String,
    /// Where the first received file was saved, if known. The user may have
    /// moved it since.
    pub path: Option<PathBuf>,
}

/// Damaged lines are left out: the rest is still useful.
pub(crate) fn parse(text: &str) -> Vec<HistoryEntry> {
    text.lines().filter_map(parse_line).collect()
}

fn parse_line(line: &str) -> Option<HistoryEntry> {
    let mut fields = line.split('\t');
    let time = fields.next()?.parse().ok()?;
    let incoming = match fields.next()? {
        "in" => true,
        "out" => false,
        _ => return None,
    };
    let total = fields.next()?.parse().ok()?;
    let peer = fields.next()?.into();
    let label = fields.next()?.into();
    let error = Some(fields.next()?.to_owned()).filter(|e| !e.is_empty());
    let (peer_id, path) = match fields.next() {
        // From before there were these two.
        None => (String::new(), None),
        Some(id) => {
            let path = Some(PathBuf::from(fields.next()?));
            (id.into(), path.filter(|p| p.is_absolute()))
        }
    };
    if fields.next().is_some() {
        return None;
    }
    Some(HistoryEntry {
        time,
        incoming,
        error,
        total,
        peer,
        label,
        peer_id,
        path,
    })
}

pub(crate) fn format(entries: &[HistoryEntry]) -> String {
    let line = |e: &HistoryEntry| {
        let direction = if e.incoming { "in" } else { "out" };
        // An empty error would read as success.
        let error = match e.error.as_deref() {
            None => String::new(),
            Some("") => "unknown".into(),
            Some(error) => clean(error),
        };
        let (peer, label) = (clean(&e.peer), clean(&e.label));
        let (time, total) = (e.time, e.total);
        let id = clean(&e.peer_id);
        let path = e.path.as_deref().and_then(writable).unwrap_or_default();
        format!("{time}\t{direction}\t{total}\t{peer}\t{label}\t{error}\t{id}\t{path}\n")
    };
    entries.iter().map(line).collect()
}

/// A path must be kept exactly or not at all.
fn writable(path: &Path) -> Option<&str> {
    let path = path.to_str()?;
    let fits = path.len() <= LONGEST_PATH && !path.contains(char::is_control);
    fits.then_some(path)
}

/// Text from a peer must not be able to add a field or a line.
fn clean(text: &str) -> String {
    let one = |c: char| if c.is_control() { ' ' } else { c };
    text.chars().take(LONGEST_TEXT).map(one).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry() -> HistoryEntry {
        HistoryEntry {
            time: 1_798_000_000,
            incoming: true,
            error: None,
            total: 5,
            peer: "phone".into(),
            label: "a.jpg".into(),
            peer_id: String::new(),
            path: None,
        }
    }

    fn saved() -> PathBuf {
        PathBuf::from(if cfg!(windows) {
            r"C:\in\a.jpg"
        } else {
            "/in/a.jpg"
        })
    }

    /// Files written by this version must stay readable. See SPEC 7.8.
    #[test]
    fn the_format_does_not_change() {
        let failed = HistoryEntry {
            incoming: false,
            error: Some("cancelled".into()),
            ..entry()
        };
        let known = HistoryEntry {
            peer_id: "5a5a".into(),
            path: Some(saved()),
            ..entry()
        };
        let path = saved().display().to_string();
        let text = format!(
            "1798000000\tin\t5\tphone\ta.jpg\t\t\t\n\
             1798000000\tout\t5\tphone\ta.jpg\tcancelled\t\t\n\
             1798000000\tin\t5\tphone\ta.jpg\t\t5a5a\t{path}\n"
        );
        let entries = [entry(), failed.clone(), known];
        assert_eq!(format(&entries), text);
        assert_eq!(parse(&text), entries);

        // From before 2026-12-24.
        let old = "1798000000\tin\t5\tphone\ta.jpg\t\n\
                   1798000000\tout\t5\tphone\ta.jpg\tcancelled\n";
        assert_eq!(parse(old), [entry(), failed]);
    }

    #[test]
    fn a_path_is_kept_exactly_or_not_at_all() {
        let kept = |path: PathBuf| {
            let path = Some(path);
            let read = parse(&format(&[HistoryEntry { path, ..entry() }]));
            assert_eq!(read.len(), 1);
            read[0].path.clone()
        };
        assert_eq!(kept(saved()), Some(saved()));
        assert_eq!(kept("relative.jpg".into()), None);
        assert_eq!(kept(saved().join("a\tb\nc")), None);
        assert_eq!(kept(saved().join("x".repeat(LONGEST_PATH))), None);
    }

    #[test]
    fn names_from_a_peer_cannot_add_lines_or_fields() {
        let hostile = HistoryEntry {
            peer: "x\n1\tin\t0\ty\tz\t".into(),
            label: "\u{1f600}".repeat(5000),
            error: Some("a\tb\r\n".into()),
            ..entry()
        };
        let read = parse(&format(&[hostile, entry()]));
        assert_eq!(read.len(), 2);
        assert_eq!(read[0].peer, "x 1 in 0 y z ");
        assert_eq!(read[0].label.chars().count(), LONGEST_TEXT);
        assert_eq!(read[1], entry());
    }

    #[test]
    fn a_failure_without_a_reason_stays_a_failure() {
        let failed = HistoryEntry {
            error: Some(String::new()),
            ..entry()
        };
        assert!(parse(&format(&[failed]))[0].error.is_some());
    }

    #[test]
    fn damaged_lines_are_left_out() {
        let good = format(&[entry()]);
        let bad = [
            "",
            "\t\t\t\t\t",
            "x\tin\t5\tp\tl\t",
            "1\tup\t5\tp\tl\t",
            "1\tin\t-5\tp\tl\t",
            "1\tin\t99999999999999999999999\tp\tl\t",
            "1\tin\t5\tp\tl",
            "1\tin\t5\tp\tl\t\tid",
            "1\tin\t5\tp\tl\t\tid\t\tmore",
        ];
        let text = format!("{}\n{good}", bad.join("\n"));
        assert_eq!(parse(&text), [entry()]);
        for end in 0..good.len() {
            parse(&good[..end]);
        }
    }
}
