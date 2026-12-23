//! What this device is still sending, so that it can continue after the app was
//! closed. One transfer per line of text. Stays on this device.

use sharelink_net::EndpointId;
use std::path::PathBuf;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unsent {
    pub to: EndpointId,
    /// The files and folders the user chose.
    pub paths: Vec<PathBuf>,
}

/// Damaged lines are left out: the user can choose those files again.
pub(crate) fn parse(text: &str) -> Vec<Unsent> {
    let line = |line: &str| {
        let mut fields = line.split('\t');
        let to = fields.next()?.parse().ok()?;
        let paths: Vec<PathBuf> = fields.map(PathBuf::from).collect();
        let usable = !paths.is_empty() && paths.iter().all(|p| p.is_absolute());
        usable.then_some(Unsent { to, paths })
    };
    text.lines().filter_map(line).collect()
}

/// Leaves out transfers with a path that does not fit on a line, which are
/// then not continued.
pub(crate) fn format<'a>(all: impl IntoIterator<Item = &'a Unsent>) -> String {
    let line = |unsent: &Unsent| {
        let mut line = unsent.to.to_string();
        for path in &unsent.paths {
            let path = path.to_str()?;
            if path.contains(|c: char| c.is_control()) {
                return None;
            }
            line.push('\t');
            line.push_str(path);
        }
        line.push('\n');
        Some(line)
    };
    all.into_iter().filter_map(line).collect()
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use sharelink_net::SecretKey;

    /// Files written by this version must stay readable. See SPEC 7.9.
    #[test]
    fn the_format_does_not_change() {
        let to = SecretKey::from_bytes(&[7; 32]).public();
        let unsent = Unsent {
            to,
            paths: vec!["/home/me/a b.jpg".into(), "/home/me/Fotos é".into()],
        };
        let text = format!("{to}\t/home/me/a b.jpg\t/home/me/Fotos é\n");
        assert_eq!(super::format([&unsent]), text);
        assert_eq!(parse(&text), [unsent]);
    }

    #[test]
    fn unusable_entries_are_left_out() {
        let to = SecretKey::from_bytes(&[7; 32]).public();
        let good = Unsent {
            to,
            paths: vec!["/a".into()],
        };
        let bad = Unsent {
            to,
            paths: vec!["/a".into(), "/b\nc".into()],
        };
        let text = super::format([&bad, &good]);
        assert_eq!(parse(&text), std::slice::from_ref(&good));
        let damaged = format!("\n\t\nx\t/a\n{to}\n{to}\t\n{to}\trelative\n{text}");
        assert_eq!(parse(&damaged), [good]);
    }
}
