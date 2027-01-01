//! Random and damaged input for the parsers. They must return, never panic.
//! The numbers are repeatable, so a failure can be repeated.

use sharelink_proto::*;

/// Xorshift. Good enough for tests, and needs no dependency.
struct Random(u64);

impl Random {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0 >> 8
    }

    fn below(&mut self, limit: usize) -> usize {
        self.next() as usize % limit
    }

    /// Changes, adds, removes or repeats a few bytes.
    fn damage(&mut self, bytes: &mut Vec<u8>) {
        for _ in 0..=self.below(4) {
            let at = self.below(bytes.len() + 1);
            match self.below(5) {
                0 if at < bytes.len() => bytes[at] = self.next() as u8,
                1 if at < bytes.len() => bytes[at] ^= 1 << self.below(8),
                2 => bytes.insert(at, [0, 0x7f, 0x80, 0xff][self.below(4)]),
                3 => bytes.truncate(at),
                _ => bytes.extend_from_within(at..),
            }
        }
    }
}

fn check(bytes: &[u8]) {
    // Whatever was understood must mean the same after another round trip.
    if let Ok(body) = decode_control(bytes) {
        let again = encode_control(body.clone()).unwrap();
        assert_eq!(decode_control(&again[4..]), Ok(body), "{bytes:02x?}");
    }
    if let Ok(body) = decode_pairing(bytes) {
        let again = encode_pairing(body.clone()).unwrap();
        assert_eq!(decode_pairing(&again[4..]), Ok(body), "{bytes:02x?}");
    }
}

fn samples() -> Vec<Vec<u8>> {
    let entry = FileEntry {
        index: 1,
        path: "photos/é.jpg".into(),
        size: 1 << 40,
        modified_ms: -5,
        executable: true,
        chunk_size: 1 << 20,
    };
    let text = || Reason { text: "why".into() };
    let control = [
        Body::Hello(Hello {
            minor: 3,
            features: vec!["a".into(), "b".into()],
            app_version: "1.2".into(),
            name: "Büro".into(),
            platform: "linux".into(),
        }),
        Body::Offer(Offer {
            transfer_id: vec![7; 16],
            total_size: u64::MAX,
            file_count: 2,
        }),
        Body::ManifestPart(ManifestPart {
            files: vec![entry.clone(), entry],
        }),
        Body::Accept(Accept {}),
        Body::Reject(text()),
        Body::Want(Want {
            file_index: 9,
            ranges: vec![ChunkRange { start: 1, end: 300 }; 3],
        }),
        Body::FileEnd(FileEnd {
            file_index: 1,
            hash: vec![8; 32],
        }),
        Body::FileDone(FileDone {
            file_index: 1,
            error: "bad".into(),
        }),
        Body::Cancel(text()),
        Body::Removed(Removed {}),
        Body::Kept(Kept {
            file_index: 3,
            bytes: 1 << 40,
        }),
        Body::Continue(Continue {
            transfer_id: vec![7; 16],
        }),
        Body::Paused(Kept {
            file_index: 3,
            bytes: 1 << 40,
        }),
    ];
    let value = || PairValue {
        name: "phone".into(),
        value: vec![5; 32],
    };
    let pairing = [
        PairBody::Link(value()),
        PairBody::Commit(value()),
        PairBody::Nonce(value()),
        PairBody::Reveal(value()),
        PairBody::Confirm(value()),
        PairBody::Abort(value()),
    ];
    let control = control.into_iter().map(|b| encode_control(b).unwrap());
    let pairing = pairing.into_iter().map(|b| encode_pairing(b).unwrap());
    control.chain(pairing).map(|b| b[4..].to_vec()).collect()
}

#[test]
fn damaged_messages_never_crash() {
    let mut random = Random(0x5eed);
    let samples = samples();
    for _ in 0..500_000 {
        let mut bytes = samples[random.below(samples.len())].clone();
        random.damage(&mut bytes);
        check(&bytes);
    }
}

#[test]
fn random_messages_never_crash() {
    let mut random = Random(0xfeed);
    for _ in 0..500_000 {
        let len = random.below(64);
        let bytes: Vec<u8> = (0..len).map(|_| random.next() as u8).collect();
        check(&bytes);
    }
}

#[test]
fn any_chunk_header_round_trips() {
    let mut random = Random(0xbeef);
    for _ in 0..200_000 {
        let bytes = std::array::from_fn(|_| random.next() as u8);
        assert_eq!(ChunkHeader::decode(&bytes).encode(), bytes);
    }
}
