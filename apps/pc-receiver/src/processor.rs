use std::collections::{HashMap, VecDeque};

use serde_json::Value;

use crate::{
    framing::ChunkAssembler,
    message::{ack, decode, sender_info, uuid_token, Message},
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
    pending_pointer: Option<Message>,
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
            pending_pointer: None,
        }
    }
    pub fn set_trackpad_enabled(&mut self, enabled: bool) {
        self.trackpad_enabled = enabled;
    }
    pub fn disconnect(&mut self) {
        self.pending_pointer = None;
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
        let result = self.receive_queued(frame, now_ms);
        self.flush_pointer();
        result
    }

    /// Like `receive`, but leaves unacknowledged movement pending so that
    /// adjacent frames already waiting in the transport become one OS event.
    /// The owner calls `flush_pointer` once no more frames are waiting.
    pub fn receive_queued(&mut self, frame: &[u8], now_ms: u64) -> Option<Value> {
        let (token, bytes) = match self.assembler.add(frame, now_ms) {
            Ok(Some(v)) => v,
            _ => return None,
        };
        self.handle(token, &bytes, now_ms)
    }

    /// One complete JSON message from the encrypted transport. Leaves movement pending like
    /// `receive_queued`; the token is derived from the message's own UUID.
    pub fn receive_message(&mut self, bytes: &[u8], now_ms: u64) -> Option<Value> {
        let id = serde_json::from_slice::<Value>(bytes)
            .ok()?
            .get("id")?
            .as_str()?
            .to_owned();
        let (token, _) = uuid_token(&id)?;
        self.handle(token, bytes, now_ms)
    }

    fn handle(&mut self, token: [u8; 8], bytes: &[u8], now_ms: u64) -> Option<Value> {
        if let Some(control) = sender_info(bytes, token) {
            if let Ok(capabilities) = control {
                self.trackpad_enabled = capabilities.iter().any(|c| c == "trackpad");
                self.trackpad_unacked = capabilities.iter().any(|c| c == "trackpad_unacked_v1");
            }
            return None;
        }
        let message = match decode(bytes, token) {
            Ok(m) => m,
            Err(e) => return e.id.as_deref().map(|id| ack(id, Some(e.code))),
        };
        self.process(message, now_ms)
    }

    fn process(&mut self, message: Message, now_ms: u64) -> Option<Value> {
        if self.trackpad_enabled
            && self.trackpad_unacked
            && message.kind == "pointer"
            && matches!(message.payload["action"].as_str(), Some("move" | "scroll"))
        {
            self.queue_pointer(message);
            return None;
        }
        // Movement received earlier must reach the OS before this operation.
        self.flush_pointer();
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

    pub fn flush_pointer(&mut self) {
        if let Some(message) = self.pending_pointer.take() {
            let _ = self.sink.execute(&message);
        }
    }

    fn queue_pointer(&mut self, message: Message) {
        if let Some(pending) = self.pending_pointer.as_mut() {
            let sum = |key: &str| {
                let total = pending.payload[key].as_i64()? + message.payload[key].as_i64()?;
                (-2000..=2000).contains(&total).then_some(total)
            };
            if pending.payload["action"] == message.payload["action"] {
                if let (Some(x), Some(y)) = (sum("x"), sum("y")) {
                    pending.payload.insert("x".into(), x.into());
                    pending.payload.insert("y".into(), y.into());
                    return;
                }
            }
            self.flush_pointer();
        }
        self.pending_pointer = Some(message);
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
