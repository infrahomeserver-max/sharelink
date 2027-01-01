//! Wire messages and formats. See `docs/SPEC.md`, section 7.
//!
//! Everything decoded here comes from a peer and is untrusted. Decoding checks
//! only the format. Callers check the meaning.

use prost::Message;

/// Protocol identifier for transfers. Changes only on incompatible changes.
pub const ALPN_TRANSFER: &[u8] = b"sharelink/1";
/// Protocol identifier for pairing.
pub const ALPN_PAIR: &[u8] = b"sharelink-pair/1";

/// Largest control message, in bytes.
pub const MAX_CONTROL_LEN: usize = 1024 * 1024;

#[derive(Clone, PartialEq, Message)]
pub struct Control {
    #[prost(oneof = "Body", tags = "1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13")]
    pub body: Option<Body>,
}

#[derive(Clone, PartialEq, prost::Oneof)]
pub enum Body {
    #[prost(message, tag = "1")]
    Hello(Hello),
    #[prost(message, tag = "2")]
    Offer(Offer),
    #[prost(message, tag = "3")]
    ManifestPart(ManifestPart),
    #[prost(message, tag = "4")]
    Accept(Accept),
    #[prost(message, tag = "5")]
    Reject(Reason),
    #[prost(message, tag = "6")]
    Want(Want),
    #[prost(message, tag = "7")]
    FileEnd(FileEnd),
    #[prost(message, tag = "8")]
    FileDone(FileDone),
    #[prost(message, tag = "9")]
    Cancel(Reason),
    /// In place of `Hello`: the sending device has removed the other one.
    #[prost(message, tag = "10")]
    Removed(Removed),
    /// Only for a device with `FEATURE_KEPT`. Others end the transfer when they
    /// get a message they do not know.
    #[prost(message, tag = "11")]
    Kept(Kept),
    /// In place of `Hello`, and only for a device with `FEATURE_CONTINUE`: the
    /// receiver asks for a transfer that the other device was sending to it.
    #[prost(message, tag = "12")]
    Continue(Continue),
    /// Only for a device with `FEATURE_PAUSED`: the receiver has paused, and
    /// this is its final number. The sender confirms it by closing.
    #[prost(message, tag = "13")]
    Paused(Kept),
}

/// In `Hello::features`: understands `Paused`.
pub const FEATURE_PAUSED: &str = "paused";
/// In `Hello::features`: understands `Kept`.
pub const FEATURE_KEPT: &str = "kept";
/// In `Hello::features`: understands `Continue`.
pub const FEATURE_CONTINUE: &str = "continue";

#[derive(Clone, PartialEq, Message)]
pub struct Hello {
    #[prost(uint32, tag = "1")]
    pub minor: u32,
    #[prost(string, repeated, tag = "2")]
    pub features: Vec<String>,
    #[prost(string, tag = "3")]
    pub app_version: String,
    /// What the user calls the device. Empty in versions before 2026-12-24.
    #[prost(string, tag = "4")]
    pub name: String,
    /// `linux`, `windows`, `macos` or `android`. Empty like the name.
    #[prost(string, tag = "5")]
    pub platform: String,
}

#[derive(Clone, PartialEq, Message)]
pub struct Offer {
    #[prost(bytes = "vec", tag = "1")]
    pub transfer_id: Vec<u8>,
    #[prost(uint64, tag = "2")]
    pub total_size: u64,
    #[prost(uint32, tag = "3")]
    pub file_count: u32,
}

#[derive(Clone, PartialEq, Message)]
pub struct ManifestPart {
    #[prost(message, repeated, tag = "1")]
    pub files: Vec<FileEntry>,
}

#[derive(Clone, PartialEq, Message)]
pub struct FileEntry {
    #[prost(uint32, tag = "1")]
    pub index: u32,
    /// Relative path, with `/` between components on every platform.
    #[prost(string, tag = "2")]
    pub path: String,
    #[prost(uint64, tag = "3")]
    pub size: u64,
    /// Modified time, in milliseconds since the Unix epoch.
    #[prost(int64, tag = "4")]
    pub modified_ms: i64,
    #[prost(bool, tag = "5")]
    pub executable: bool,
    #[prost(uint32, tag = "6")]
    pub chunk_size: u32,
}

#[derive(Clone, PartialEq, Message)]
pub struct Accept {}

#[derive(Clone, PartialEq, Message)]
pub struct Removed {}

/// How much of a file the receiver has stored.
#[derive(Clone, PartialEq, Message)]
pub struct Kept {
    #[prost(uint32, tag = "1")]
    pub file_index: u32,
    #[prost(uint64, tag = "2")]
    pub bytes: u64,
}

#[derive(Clone, PartialEq, Message)]
pub struct Continue {
    #[prost(bytes = "vec", tag = "1")]
    pub transfer_id: Vec<u8>,
}

#[derive(Clone, PartialEq, Message)]
pub struct Reason {
    #[prost(string, tag = "1")]
    pub text: String,
}

/// The chunks the receiver still needs. Starts a file and resumes it.
#[derive(Clone, PartialEq, Message)]
pub struct Want {
    #[prost(uint32, tag = "1")]
    pub file_index: u32,
    #[prost(message, repeated, tag = "2")]
    pub ranges: Vec<ChunkRange>,
}

#[derive(Clone, PartialEq, Message)]
pub struct ChunkRange {
    #[prost(uint64, tag = "1")]
    pub start: u64,
    /// Not included in the range.
    #[prost(uint64, tag = "2")]
    pub end: u64,
}

#[derive(Clone, PartialEq, Message)]
pub struct FileEnd {
    #[prost(uint32, tag = "1")]
    pub file_index: u32,
    #[prost(bytes = "vec", tag = "2")]
    pub hash: Vec<u8>,
}

#[derive(Clone, PartialEq, Message)]
pub struct FileDone {
    #[prost(uint32, tag = "1")]
    pub file_index: u32,
    /// Empty on success.
    #[prost(string, tag = "2")]
    pub error: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FormatError {
    TooLong(usize),
    Malformed(String),
    /// A valid message of a kind this version does not know.
    UnknownMessage,
}

impl std::fmt::Display for FormatError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::TooLong(n) => write!(f, "message of {n} bytes is over the limit"),
            Self::Malformed(e) => write!(f, "malformed message: {e}"),
            Self::UnknownMessage => write!(f, "unknown message type"),
        }
    }
}

impl std::error::Error for FormatError {}

/// Messages of the pairing protocol. See `docs/SPEC.md`, section 5.
#[derive(Clone, PartialEq, Message)]
pub struct Pairing {
    #[prost(oneof = "PairBody", tags = "1, 2, 3, 4, 5, 6")]
    pub body: Option<PairBody>,
}

#[derive(Clone, PartialEq, prost::Oneof)]
pub enum PairBody {
    /// Starts pairing by link. `value` proves knowledge of the link's secret.
    #[prost(message, tag = "1")]
    Link(PairValue),
    /// Starts pairing by code. `value` commits to a nonce revealed later.
    #[prost(message, tag = "2")]
    Commit(PairValue),
    #[prost(message, tag = "3")]
    Nonce(PairValue),
    #[prost(message, tag = "4")]
    Reveal(PairValue),
    /// The user of the sending device agreed. `value` is empty.
    #[prost(message, tag = "5")]
    Confirm(PairValue),
    #[prost(message, tag = "6")]
    Abort(PairValue),
}

#[derive(Clone, PartialEq, Message)]
pub struct PairValue {
    /// Name of the sending device.
    #[prost(string, tag = "1")]
    pub name: String,
    #[prost(bytes = "vec", tag = "2")]
    pub value: Vec<u8>,
}

/// Encodes a pairing message with its length in front.
pub fn encode_pairing(body: PairBody) -> Result<Vec<u8>, FormatError> {
    encode(&Pairing { body: Some(body) })
}

/// Decodes a pairing message, without its length prefix.
pub fn decode_pairing(bytes: &[u8]) -> Result<PairBody, FormatError> {
    decode::<Pairing>(bytes)?
        .body
        .ok_or(FormatError::UnknownMessage)
}

/// Encodes a message with its 4-byte little-endian length in front.
pub fn encode_control(body: Body) -> Result<Vec<u8>, FormatError> {
    encode(&Control { body: Some(body) })
}

fn encode(msg: &impl Message) -> Result<Vec<u8>, FormatError> {
    let len = msg.encoded_len();
    if len > MAX_CONTROL_LEN {
        return Err(FormatError::TooLong(len));
    }
    let mut out = Vec::with_capacity(4 + len);
    out.extend_from_slice(&(len as u32).to_le_bytes());
    msg.encode(&mut out)
        .map_err(|e| FormatError::Malformed(e.to_string()))?;
    Ok(out)
}

fn decode<M: Message + Default>(bytes: &[u8]) -> Result<M, FormatError> {
    if bytes.len() > MAX_CONTROL_LEN {
        return Err(FormatError::TooLong(bytes.len()));
    }
    M::decode(bytes).map_err(|e| FormatError::Malformed(e.to_string()))
}

/// The final number of a receiver that pauses. It is the reason it gives when
/// closing the connection, which would overtake a message.
pub fn encode_kept(kept: &Kept) -> Vec<u8> {
    kept.encode_to_vec()
}

/// Versions up to 0.1.5 give a text as the reason, which is not a number.
pub fn decode_kept(reason: &[u8]) -> Option<Kept> {
    decode(reason).ok()
}

/// Checks a length prefix before any memory is reserved for the message.
pub fn control_len(prefix: [u8; 4]) -> Result<usize, FormatError> {
    let len = u32::from_le_bytes(prefix) as usize;
    if len > MAX_CONTROL_LEN {
        return Err(FormatError::TooLong(len));
    }
    Ok(len)
}

/// Decodes a message, without its length prefix.
pub fn decode_control(bytes: &[u8]) -> Result<Body, FormatError> {
    decode::<Control>(bytes)?
        .body
        .ok_or(FormatError::UnknownMessage)
}

/// Fixed header at the start of each chunk stream.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ChunkHeader {
    pub transfer_id: [u8; 16],
    pub file_index: u32,
    pub chunk_index: u64,
    pub len: u32,
    pub hash: [u8; 32],
}

impl ChunkHeader {
    pub const LEN: usize = 64;

    pub fn encode(&self) -> [u8; Self::LEN] {
        let mut out = [0; Self::LEN];
        out[..16].copy_from_slice(&self.transfer_id);
        out[16..20].copy_from_slice(&self.file_index.to_le_bytes());
        out[20..28].copy_from_slice(&self.chunk_index.to_le_bytes());
        out[28..32].copy_from_slice(&self.len.to_le_bytes());
        out[32..].copy_from_slice(&self.hash);
        out
    }

    pub fn decode(b: &[u8; Self::LEN]) -> Self {
        fn part<const N: usize>(b: &[u8], at: usize) -> [u8; N] {
            let mut out = [0; N];
            out.copy_from_slice(&b[at..at + N]);
            out
        }
        Self {
            transfer_id: part(b, 0),
            file_index: u32::from_le_bytes(part(b, 16)),
            chunk_index: u64::from_le_bytes(part(b, 20)),
            len: u32::from_le_bytes(part(b, 28)),
            hash: part(b, 32),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn control_round_trip() {
        let body = Body::Want(Want {
            file_index: 3,
            ranges: vec![ChunkRange { start: 1, end: 9 }],
        });
        let bytes = encode_control(body.clone()).unwrap();
        let len = control_len(bytes[..4].try_into().unwrap()).unwrap();
        assert_eq!(len, bytes.len() - 4);
        assert_eq!(decode_control(&bytes[4..]).unwrap(), body);
    }

    #[test]
    fn oversized_length_is_refused() {
        assert!(control_len(u32::MAX.to_le_bytes()).is_err());
        assert!(control_len((MAX_CONTROL_LEN as u32).to_le_bytes()).is_ok());
    }

    #[test]
    fn newer_message_is_reported_as_unknown() {
        // Field 100, length-delimited, empty.
        assert_eq!(
            decode_control(&[0xa2, 0x06, 0x00]),
            Err(FormatError::UnknownMessage)
        );
    }

    /// `Hello` as it was before it had a name and a platform.
    #[derive(Clone, PartialEq, Message)]
    struct OldHello {
        #[prost(uint32, tag = "1")]
        minor: u32,
        #[prost(string, repeated, tag = "2")]
        features: Vec<String>,
        #[prost(string, tag = "3")]
        app_version: String,
    }

    #[derive(Clone, PartialEq, Message)]
    struct OldControl {
        #[prost(message, optional, tag = "1")]
        hello: Option<OldHello>,
    }

    #[test]
    fn old_and_new_versions_understand_each_others_hello() {
        let old = OldControl {
            hello: Some(OldHello {
                minor: 0,
                features: vec!["x".into()],
                app_version: "0.1.0".into(),
            }),
        };
        let mut new = Hello {
            minor: 0,
            features: vec!["x".into()],
            app_version: "0.1.0".into(),
            name: String::new(),
            platform: String::new(),
        };
        let read = decode_control(&old.encode_to_vec()).unwrap();
        assert_eq!(read, Body::Hello(new.clone()));

        new.name = "Desk".into();
        new.platform = "linux".into();
        let bytes = encode_control(Body::Hello(new)).unwrap();
        assert_eq!(OldControl::decode(&bytes[4..]).unwrap(), old);

        // An older version ends the connection, as for any unknown message.
        let bytes = encode_control(Body::Removed(Removed {})).unwrap();
        assert_eq!(OldControl::decode(&bytes[4..]).unwrap().hello, None);
    }

    /// Why the newer messages need a feature each: an unknown message ends the
    /// transfer.
    #[test]
    fn an_old_version_does_not_know_the_newer_messages() {
        let kept = Kept {
            file_index: 1,
            bytes: 5 << 30,
        };
        let transfer_id = vec![7; 16];
        for body in [
            Body::Kept(kept.clone()),
            Body::Paused(kept),
            Body::Continue(Continue { transfer_id }),
        ] {
            let bytes = encode_control(body.clone()).unwrap();
            assert_eq!(decode_control(&bytes[4..]).unwrap(), body);
            assert_eq!(OldControl::decode(&bytes[4..]).unwrap().hello, None);
        }
    }

    #[test]
    fn only_a_number_is_read_from_the_reason_of_a_pause() {
        let kept = Kept {
            file_index: 1,
            bytes: 5 << 30,
        };
        assert_eq!(decode_kept(&encode_kept(&kept)), Some(kept));
        assert_eq!(decode_kept(b"paused"), None, "from 0.1.5");
    }

    #[test]
    fn truncated_message_is_an_error() {
        let bytes = encode_control(Body::Cancel(Reason {
            text: "stop".into(),
        }))
        .unwrap();
        for end in 5..bytes.len() {
            assert!(decode_control(&bytes[4..end]).is_err());
        }
    }

    #[test]
    fn chunk_header_round_trip() {
        let h = ChunkHeader {
            transfer_id: [7; 16],
            file_index: 0x0102_0304,
            chunk_index: 0x0102_0304_0506_0708,
            len: 99,
            hash: [9; 32],
        };
        let bytes = h.encode();
        assert_eq!(bytes[16], 4, "integers are little-endian");
        assert_eq!(ChunkHeader::decode(&bytes), h);
    }
}
