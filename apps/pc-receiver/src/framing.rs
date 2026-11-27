use std::collections::HashMap;

use crate::MAX_MESSAGE_BYTES;

const HEADER: usize = 14;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FrameError {
    InvalidFrame,
    AssemblyLimit,
    ChunkConflict,
    MessageTooLarge,
}

struct Assembly {
    total: u16,
    first_seen_ms: u64,
    touched: u64,
    size: usize,
    chunks: HashMap<u16, Vec<u8>>,
}

/// `now_ms` is a monotonic clock reading, supplied by the owner for deterministic tests.
pub struct ChunkAssembler {
    pending: HashMap<[u8; 8], Assembly>,
    last_completed_ms: Option<u64>,
}

impl Default for ChunkAssembler {
    fn default() -> Self {
        Self::new()
    }
}

impl ChunkAssembler {
    pub fn new() -> Self {
        Self {
            pending: HashMap::new(),
            last_completed_ms: None,
        }
    }
    pub fn clear(&mut self) {
        self.pending.clear();
        self.last_completed_ms = None;
    }
    pub fn take_last_completed_ms(&mut self) -> Option<u64> {
        self.last_completed_ms.take()
    }

    pub fn add(
        &mut self,
        frame: &[u8],
        now_ms: u64,
    ) -> Result<Option<([u8; 8], Vec<u8>)>, FrameError> {
        self.pending
            .retain(|_, a| now_ms.saturating_sub(a.touched) < 60_000);
        if frame.len() <= HEADER {
            return Err(FrameError::InvalidFrame);
        }
        let mut token = [0; 8];
        token.copy_from_slice(&frame[2..10]);
        let index = u16::from_be_bytes([frame[10], frame[11]]);
        let total = u16::from_be_bytes([frame[12], frame[13]]);
        if &frame[..2] != b"V2" || total == 0 || index >= total {
            return Err(FrameError::InvalidFrame);
        }
        if !self.pending.contains_key(&token) {
            if self.pending.len() >= 4 {
                return Err(FrameError::AssemblyLimit);
            }
            self.pending.insert(
                token,
                Assembly {
                    total,
                    first_seen_ms: now_ms,
                    touched: now_ms,
                    size: 0,
                    chunks: HashMap::new(),
                },
            );
        }
        let a = self.pending.get_mut(&token).expect("inserted above");
        let body = &frame[HEADER..];
        if a.total != total || a.chunks.get(&index).is_some_and(|old| old != body) {
            self.pending.remove(&token);
            return Err(FrameError::ChunkConflict);
        }
        if !a.chunks.contains_key(&index) {
            a.size += body.len();
            if a.size > MAX_MESSAGE_BYTES {
                self.pending.remove(&token);
                return Err(FrameError::MessageTooLarge);
            }
            a.chunks.insert(index, body.to_vec());
        }
        a.touched = now_ms;
        if a.chunks.len() != total as usize {
            return Ok(None);
        }
        let a = self.pending.remove(&token).expect("complete assembly");
        self.last_completed_ms = Some(now_ms.saturating_sub(a.first_seen_ms));
        let mut data = Vec::with_capacity(a.size);
        for i in 0..total {
            data.extend_from_slice(&a.chunks[&i]);
        }
        Ok(Some((token, data)))
    }
}
