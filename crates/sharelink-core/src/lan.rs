//! Connecting to a paired device by its address, for networks where devices do
//! not find each other. See `docs/SPEC.md`, section 6.1.

use sharelink_net::{EndpointId, LAN_PORT};
use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};

/// How this device can be reached by address.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Lan {
    /// It uses the fixed port. Changing the setting takes effect at the next
    /// start.
    pub active: bool,
    /// Why it does not use the fixed port, although it should.
    pub problem: Option<String>,
    /// What to type in on the other device. Empty unless active.
    pub addresses: Vec<SocketAddr>,
}

/// Whether an address belongs to a private network, or to this computer. All
/// others are refused, so that a mistake does not contact the internet.
/// Link-local ones are refused too: iroh cannot use those of IPv6.
pub fn is_private(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => ip.is_private() || ip.is_loopback(),
        IpAddr::V6(ip) => ip.is_unique_local() || ip.is_loopback(),
    }
}

/// Reads what the user typed: an IP address, with or without a port. Names are
/// refused, since looking them up would ask a server.
pub fn parse_address(text: &str) -> Result<SocketAddr, &'static str> {
    let text = text.trim();
    let bare = text.strip_prefix('[').and_then(|t| t.strip_suffix(']'));
    let alone = || {
        Some(SocketAddr::new(
            bare.unwrap_or(text).parse().ok()?,
            LAN_PORT,
        ))
    };
    let addr = text.parse().ok().or_else(alone);
    let addr: SocketAddr = addr.ok_or("this is not an address such as 192.168.1.20:29417")?;
    let ip = addr.ip().to_canonical();
    if !is_private(ip) {
        return Err("only addresses in a private network work, such as 192.168.1.20");
    }
    if addr.port() == 0 {
        return Err("0 is not a port");
    }
    Ok(SocketAddr::new(ip, addr.port()))
}

/// One line for each device: ID, tab, address.
pub fn format(all: &HashMap<EndpointId, SocketAddr>) -> String {
    let lines = all.iter().map(|(id, addr)| format!("{id}\t{addr}\n"));
    lines.collect()
}

/// Leaves out damaged lines. The user can type an address again.
pub fn parse(text: &str) -> HashMap<EndpointId, SocketAddr> {
    let entry = |line: &str| {
        let (id, addr) = line.split_once('\t')?;
        Some((id.parse().ok()?, parse_address(addr).ok()?))
    };
    text.lines().filter_map(entry).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use sharelink_net::SecretKey;

    #[test]
    fn private_addresses_are_accepted() {
        for (typed, meant) in [
            ("192.168.1.20", "192.168.1.20:29417"),
            (" 192.168.1.20:5000 \n", "192.168.1.20:5000"),
            ("10.0.0.7", "10.0.0.7:29417"),
            ("172.16.0.1:1", "172.16.0.1:1"),
            ("127.0.0.1", "127.0.0.1:29417"),
            ("fd00::1", "[fd00::1]:29417"),
            ("[fd00::1]", "[fd00::1]:29417"),
            ("[fd00::1]:5000", "[fd00::1]:5000"),
            ("::ffff:192.168.1.20", "192.168.1.20:29417"),
        ] {
            assert_eq!(parse_address(typed), Ok(meant.parse().unwrap()), "{typed}");
        }
    }

    #[test]
    fn everything_else_is_refused() {
        for typed in [
            "",
            "laptop",
            "laptop.local:29417",
            "http://192.168.1.20",
            "192.168.1",
            "192.168.1.256",
            "192.168.1.20:",
            "192.168.1.20:0",
            "192.168.1.20:65536",
            "192.168.1.20 192.168.1.21",
            "192.168.1.20\t",
            // Not private.
            "8.8.8.8",
            "172.32.0.1",
            "100.64.0.1",
            "0.0.0.0",
            "255.255.255.255",
            "224.0.0.251",
            "169.254.1.1",
            "2001:db8::1",
            "::",
            "ff02::fb",
            "fe80::1",
            "::ffff:8.8.8.8",
        ] {
            let read = parse_address(typed);
            // Spaces around it are not a mistake.
            if typed.trim() == "192.168.1.20" {
                assert!(read.is_ok());
            } else {
                assert!(read.is_err(), "{typed} gave {read:?}");
            }
        }
    }

    #[test]
    fn saved_addresses_are_read_and_damaged_ones_left_out() {
        let id = SecretKey::generate().public();
        let other = SecretKey::generate().public();
        let all = HashMap::from([
            (id, "192.168.1.20:29417".parse().unwrap()),
            (other, "[fd00::1]:5000".parse().unwrap()),
        ]);
        assert_eq!(parse(&format(&all)), all);
        let damaged = format!("x\n\n{id}\n{id}\t8.8.8.8:53\nx\t10.0.0.1\n{other}\t10.0.0.1:7\n");
        let rest = HashMap::from([(other, "10.0.0.1:7".parse().unwrap())]);
        assert_eq!(parse(&damaged), rest);
    }
}
