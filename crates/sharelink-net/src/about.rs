//! What devices tell each other about themselves in `Hello`. It is only for
//! the screen: a device can claim anything here, so nothing may depend on it.

use sharelink_proto::{FEATURE_CONTINUE, FEATURE_KEPT, FEATURE_PAUSED, Hello};

/// Longest name, in characters.
const MAX_NAME: usize = 64;
const MAX_VERSION: usize = 32;

/// The systems Sharelink runs on.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Platform {
    Linux,
    Windows,
    MacOs,
    Android,
}

impl Platform {
    const ALL: [Self; 4] = [Self::Linux, Self::Windows, Self::MacOs, Self::Android];

    pub fn this_device() -> Option<Self> {
        Self::parse(std::env::consts::OS)
    }

    /// Anything but the four exact values is unknown.
    pub fn parse(text: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|p| p.as_str() == text)
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Linux => "linux",
            Self::Windows => "windows",
            Self::MacOs => "macos",
            Self::Android => "android",
        }
    }
}

/// Safe to show and store. Whatever is missing or not allowed is `None`, as
/// from a device with an older version.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct About {
    pub name: Option<String>,
    pub platform: Option<Platform>,
    pub version: Option<String>,
}

impl About {
    pub(crate) fn from_peer(hello: &Hello) -> Self {
        let version = &hello.app_version;
        let allowed = |b: u8| b.is_ascii_alphanumeric() || b".-+".contains(&b);
        let good =
            !version.is_empty() && version.len() <= MAX_VERSION && version.bytes().all(allowed);
        Self {
            name: clean_name(&hello.name),
            platform: Platform::parse(&hello.platform),
            version: good.then(|| version.clone()),
        }
    }
}

/// The newer messages that a device understands. Versions up to 0.1.5 know none
/// of them, and those up to 0.2.0 not `paused`. They end the transfer when they
/// get one that they do not know.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Features {
    pub kept: bool,
    pub can_continue: bool,
    pub paused: bool,
}

impl Features {
    pub(crate) fn from_peer(hello: &Hello) -> Self {
        let has = |feature| hello.features.iter().any(|f| f == feature);
        Self {
            kept: has(FEATURE_KEPT),
            can_continue: has(FEATURE_CONTINUE),
            paused: has(FEATURE_PAUSED),
        }
    }
}

/// What this device says about itself.
pub(crate) fn hello(name: &str) -> Hello {
    Hello {
        minor: 0,
        features: [FEATURE_KEPT, FEATURE_CONTINUE, FEATURE_PAUSED]
            .map(Into::into)
            .to_vec(),
        app_version: crate::VERSION.into(),
        name: clean_name(name).unwrap_or_default(),
        platform: Platform::this_device().map_or("", Platform::as_str).into(),
    }
}

/// A name that is safe to show and store, or `None` if nothing is left of it.
/// Removes control characters, and invisible ones that change the direction of
/// text or make two names look the same.
pub fn clean_name(name: &str) -> Option<String> {
    let hidden = |c: char| {
        matches!(c, '\u{ad}' | '\u{61c}' | '\u{180e}' | '\u{200b}'..='\u{200f}'
            | '\u{2028}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{feff}')
    };
    let name: String = name
        .trim()
        .chars()
        .filter(|c| !c.is_control() && !hidden(*c))
        .take(MAX_NAME)
        .collect();
    let name = name.trim();
    (!name.is_empty()).then(|| name.into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_cleaned() {
        let clean = |name: &str| clean_name(name).unwrap_or_default();
        assert_eq!(clean(" My\x1b[31m phone\n"), "My[31m phone");
        assert_eq!(clean("a\u{202e}b\u{61c}c\u{2028}d\u{2067}e"), "abcde");
        assert_eq!(clean("Büro 📱"), "Büro 📱");
        assert_eq!(clean(&"é".repeat(500)).chars().count(), MAX_NAME);
        for nothing in ["", " \t", "\u{202e}\u{200b}", "\u{202e} \n"] {
            assert_eq!(clean_name(nothing), None, "{nothing:?}");
        }
    }

    #[test]
    fn only_known_platforms_and_plain_versions_are_accepted() {
        let about = |platform: &str, version: &str| {
            About::from_peer(&Hello {
                platform: platform.into(),
                app_version: version.into(),
                ..Hello::default()
            })
        };
        for platform in Platform::ALL {
            let got = about(platform.as_str(), "0.1.0-rc.1");
            assert_eq!(got.platform, Some(platform));
            assert_eq!(got.version.as_deref(), Some("0.1.0-rc.1"));
            assert_eq!(got.name, None);
        }
        let long = "1".repeat(MAX_VERSION + 1);
        for (platform, version) in [
            ("", ""),
            ("Linux", "1 2"),
            ("linux ", "1\n"),
            ("ios", &long),
            ("android\0", "\u{202e}1"),
        ] {
            assert_eq!(about(platform, version), About::default(), "{platform:?}");
        }
    }

    #[test]
    fn this_device_says_what_others_accept() {
        let about = About::from_peer(&hello(" Desk\u{202e} "));
        assert_eq!(about.name.as_deref(), Some("Desk"));
        assert_eq!(about.platform, Platform::this_device());
        assert!(about.platform.is_some());
        assert_eq!(about.version.as_deref(), Some(crate::VERSION));
    }
}
