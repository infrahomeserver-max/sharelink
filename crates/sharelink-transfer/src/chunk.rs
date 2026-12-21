//! Splits files into chunks, and combines chunk hashes into the file hash.

use crate::{Error, Result};
use blake3::Hasher;
use blake3::hazmat::{
    HasherExt, Mode, left_subtree_len, merge_subtrees_non_root, merge_subtrees_root,
};

pub type Hash = [u8; 32];

pub const MIN_CHUNK: u32 = 1 << 20;
pub const MAX_CHUNK: u32 = 4 << 20;
/// Limits the memory a peer can make us reserve for hashes. At the largest
/// chunk size this allows 16 TiB.
const MAX_CHUNKS: u64 = 1 << 22;

const GIB: u64 = 1 << 30;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Layout {
    size: u64,
    chunk_size: u32,
}

impl Layout {
    /// Picks the chunk size for a file we are sending.
    pub fn for_size(size: u64) -> Self {
        let chunk_size = match size {
            s if s <= 64 * GIB => MIN_CHUNK,
            s if s <= 128 * GIB => 2 * MIN_CHUNK,
            _ => MAX_CHUNK,
        };
        Self { size, chunk_size }
    }

    /// Checks the sizes a peer sent.
    pub fn from_peer(size: u64, chunk_size: u32) -> Result<Self> {
        if !chunk_size.is_power_of_two() || !(MIN_CHUNK..=MAX_CHUNK).contains(&chunk_size) {
            return Err(Error::Invalid("chunk size"));
        }
        let layout = Self { size, chunk_size };
        if layout.chunk_count() > MAX_CHUNKS {
            return Err(Error::Invalid("file size"));
        }
        Ok(layout)
    }

    pub fn size(&self) -> u64 {
        self.size
    }

    pub fn chunk_size(&self) -> u32 {
        self.chunk_size
    }

    /// An empty file has no chunks.
    pub fn chunk_count(&self) -> u64 {
        self.size.div_ceil(self.chunk_size.into())
    }

    pub fn offset(&self, index: u64) -> u64 {
        index * u64::from(self.chunk_size)
    }

    /// Length of a chunk, or `None` if the index is past the end.
    pub fn chunk_len(&self, index: u64) -> Option<u32> {
        if index >= self.chunk_count() {
            return None;
        }
        let left = self.size - self.offset(index);
        Some(left.min(self.chunk_size.into()) as u32)
    }

    /// Hashes a chunk for its position in the file.
    pub fn hash_chunk(&self, index: u64, data: &[u8]) -> Hash {
        if self.chunk_count() <= 1 {
            // The only chunk is the root of the tree, so this is the file hash.
            return *blake3::hash(data).as_bytes();
        }
        let mut hasher = Hasher::new();
        hasher.set_input_offset(self.offset(index));
        hasher.update(data);
        hasher.finalize_non_root()
    }

    /// Combines all chunk hashes into the standard BLAKE3 hash of the file.
    pub fn file_hash(&self, chunks: &[Hash]) -> Result<Hash> {
        if chunks.len() as u64 != self.chunk_count() {
            return Err(Error::Invalid("number of chunk hashes"));
        }
        match chunks {
            [] => Ok(*blake3::hash(&[]).as_bytes()),
            [only] => Ok(*only),
            _ => {
                let (left, right) = self.children(chunks, self.size);
                Ok(*merge_subtrees_root(&left, &right, Mode::Hash).as_bytes())
            }
        }
    }

    fn children(&self, chunks: &[Hash], len: u64) -> (Hash, Hash) {
        let left_len = left_subtree_len(len);
        let (left, right) = chunks.split_at((left_len / u64::from(self.chunk_size)) as usize);
        (
            self.subtree(left, left_len),
            self.subtree(right, len - left_len),
        )
    }

    fn subtree(&self, chunks: &[Hash], len: u64) -> Hash {
        if let [only] = chunks {
            return *only;
        }
        let (left, right) = self.children(chunks, len);
        merge_subtrees_non_root(&left, &right, Mode::Hash)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn combined_hash_equals_plain_blake3() {
        let mib = MIN_CHUNK as usize;
        let sizes = [
            0,
            1,
            1024,
            mib - 1,
            mib,
            mib + 1,
            2 * mib,
            3 * mib,
            5 * mib + 7,
            8 * mib,
        ];
        for size in sizes {
            let data: Vec<u8> = (0..size).map(|i| (i * 31 % 251) as u8).collect();
            for chunk_size in [MIN_CHUNK, 2 * MIN_CHUNK, MAX_CHUNK] {
                let layout = Layout::from_peer(size as u64, chunk_size).unwrap();
                let hashes: Vec<Hash> = data
                    .chunks(chunk_size as usize)
                    .enumerate()
                    .map(|(i, c)| layout.hash_chunk(i as u64, c))
                    .collect();
                assert_eq!(
                    layout.file_hash(&hashes).unwrap(),
                    *blake3::hash(&data).as_bytes(),
                    "size {size}, chunk size {chunk_size}"
                );
            }
        }
    }

    #[test]
    fn chunk_lengths_add_up() {
        let l = Layout::from_peer(u64::from(MIN_CHUNK) * 2 + 5, MIN_CHUNK).unwrap();
        assert_eq!(l.chunk_count(), 3);
        assert_eq!(l.chunk_len(1), Some(MIN_CHUNK));
        assert_eq!(l.chunk_len(2), Some(5));
        assert_eq!(l.chunk_len(3), None);
        assert_eq!(l.chunk_len(u64::MAX), None);
    }

    #[test]
    fn bad_sizes_from_peer_are_refused() {
        for chunk_size in [0, 1, MIN_CHUNK - 1, MIN_CHUNK + 1, 2 * MAX_CHUNK, u32::MAX] {
            assert!(Layout::from_peer(10, chunk_size).is_err());
        }
        assert!(Layout::from_peer(u64::MAX, MIN_CHUNK).is_err());
        assert!(Layout::from_peer(i64::MAX as u64, MAX_CHUNK).is_err());
        let largest = MAX_CHUNKS * u64::from(MAX_CHUNK);
        assert!(Layout::from_peer(largest, MAX_CHUNK).is_ok());
        assert!(Layout::from_peer(largest + 1, MAX_CHUNK).is_err());
    }
}
