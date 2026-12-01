use std::collections::{HashMap, VecDeque};

use serde_json::Value;

use crate::{
    framing::ChunkAssembler,
    message::{ack, decode, sender_info, Message},
};

pub trait InputSink {
    /// Called only with a validated ordinary message. Return a legacy wire error code.
    fn execute(&mut self, message: &Message) -> Result<(), &'static str>;
    fn disconnect(&mut self) {}
}

struct Completed {
    fingerprint: Value,
    result: Value,
    at_ms: u64,
}

/// A single owner must call `receive` serially. The completed cache survives
/// `disconnect`; its lifetime is the receiver process, not persistent storage.
pub struct Processor<I: InputSink> {
    assembler: ChunkAssembler,
    sink: I,
    completed: HashMap<String, Completed>,
    order: VecDeque<String>,
    trackpad_enabled: bool,
    trackpad_unacked: bool,
}

impl<I: InputSink> Processor<I> {
    pub fn new(sink: I) -> Self {
        Self {
            assembler: ChunkAssembler::new(),
            sink,
            completed: HashMap::new(),
            order: VecDeque::new(),
            trackpad_enabled: false,
            trackpad_unacked: false,
        }
    }
    pub fn set_trackpad_enabled(&mut self, enabled: bool) {
        self.trackpad_enabled = enabled;
    }
    pub fn disconnect(&mut self) {
        self.sink.disconnect();
        self.assembler.clear();
        self.trackpad_enabled = false;
        self.trackpad_unacked = false;
    }
    pub fn input(&self) -> &I {
        &self.sink
    }
    pub fn take_last_frame_assembly_ms(&mut self) -> Option<u64> {
        self.assembler.take_last_completed_ms()
    }

    pub fn receive(&mut self, frame: &[u8], now_ms: u64) -> Option<Value> {
        let (token, bytes) = match self.assembler.add(frame, now_ms) {
            Ok(Some(v)) => v,
            _ => return None,
        };
        if let Some(control) = sender_info(&bytes, token) {
            if let Ok(capabilities) = control {
                self.trackpad_enabled = capabilities.iter().any(|c| c == "trackpad");
                self.trackpad_unacked = capabilities.iter().any(|c| c == "trackpad_unacked_v1");
            }
            return None;
        }
        let message = match decode(&bytes, token) {
            Ok(m) => m,
            Err(e) => return e.id.as_deref().map(|id| ack(id, Some(e.code))),
        };
        self.process(message, now_ms)
    }

    fn process(&mut self, message: Message, now_ms: u64) -> Option<Value> {
        if self.trackpad_enabled && self.trackpad_unacked && message.kind == "pointer"
            && matches!(message.payload["action"].as_str(), Some("move" | "scroll"))
        {
            let _ = self.sink.execute(&message);
            return None;
        }
        self.prune(now_ms);
        let fingerprint = serde_json::json!([message.kind, message.payload]);
        if let Some(old) = self.completed.get(&message.id) {
            return Some(if old.fingerprint == fingerprint {
                old.result.clone()
            } else {
                ack(&message.id, Some("ID_CONFLICT"))
            });
        }
        let code = if message.kind == "clipboardRequest"
            || matches!(message.kind.as_str(), "studySync" | "studyInput")
        {
            Some("CAPABILITY_UNSUPPORTED")
        } else if message.kind == "pointer" && !self.trackpad_enabled {
            Some("CAPABILITY_UNSUPPORTED")
        } else {
            self.sink.execute(&message).err()
        };
        let result = ack(&message.id, code);
        // The existing receiver does not cache clipboard requests.
        if message.kind != "clipboardRequest" {
            self.completed.insert(
                message.id.clone(),
                Completed {
                    fingerprint,
                    result: result.clone(),
                    at_ms: now_ms,
                },
            );
            self.order.push_back(message.id);
            while self.order.len() > 10_000 {
                if let Some(id) = self.order.pop_front() {
                    self.completed.remove(&id);
                }
            }
        }
        Some(result)
    }

    fn prune(&mut self, now_ms: u64) {
        while let Some(id) = self.order.front() {
            if self
                .completed
                .get(id)
                .is_some_and(|c| now_ms.saturating_sub(c.at_ms) < 600_000)
            {
                break;
            }
            if let Some(id) = self.order.pop_front() {
                self.completed.remove(&id);
            }
        }
    }
}
