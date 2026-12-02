use serde_json::{Map, Value};

use crate::MAX_MESSAGE_BYTES;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Message {
    pub id: String,
    pub kind: String,
    pub payload: Map<String, Value>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodeError {
    pub code: &'static str,
    pub id: Option<String>,
}

fn error(code: &'static str, id: Option<String>) -> DecodeError {
    DecodeError { code, id }
}

/// Match Python's UUID parser, including URN, braces and compact hexadecimal
/// spellings. The wire ACK uses the canonical lowercase spelling.
pub fn uuid_token(id: &str) -> Option<([u8; 8], String)> {
    let raw = id
        .strip_prefix("urn:uuid:")
        .or_else(|| id.strip_prefix("URN:UUID:"))
        .unwrap_or(id);
    let raw = if raw.starts_with('{') && raw.ends_with('}') {
        &raw[1..raw.len() - 1]
    } else if raw.contains('{') || raw.contains('}') {
        return None;
    } else {
        raw
    };
    let mut compact = String::with_capacity(32);
    for &b in raw.as_bytes() {
        if b == b'-' {
            continue;
        }
        if !b.is_ascii_hexdigit() {
            return None;
        }
        compact.push((b as char).to_ascii_lowercase());
    }
    if compact.len() != 32 {
        return None;
    }
    let mut token = [0u8; 8];
    for (i, byte) in token.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&compact[2 * i..2 * i + 2], 16).ok()?;
    }
    let canonical = format!(
        "{}-{}-{}-{}-{}",
        &compact[..8],
        &compact[8..12],
        &compact[12..16],
        &compact[16..20],
        &compact[20..]
    );
    Some((token, canonical))
}

fn exact(p: &Map<String, Value>, keys: &[&str]) -> bool {
    p.len() == keys.len() && keys.iter().all(|k| p.contains_key(*k))
}

const COMMANDS: &[&str] = &[
    "copy",
    "paste",
    "undo",
    "selectAll",
    "cut",
    "redo",
    "save",
    "find",
    "findReplace",
    "bold",
    "italic",
    "underline",
    "link",
    "print",
    "saveAs",
    "cellFormat",
    "tab",
    "delete",
    "backspace",
    "enter",
    "cursorLeft",
    "cursorDown",
    "cursorUp",
    "cursorRight",
    "escape",
    "home",
    "end",
    "pageUp",
    "pageDown",
];
const MODIFIERS: &[&str] = &["command", "ctrl", "option", "alt", "shift", "primary"];
const NAMED_KEYS: &[&str] = &[
    "tab",
    "delete",
    "backspace",
    "enter",
    "space",
    "escape",
    "left",
    "down",
    "up",
    "right",
    "home",
    "end",
    "pageUp",
    "pageDown",
];

fn valid_key(k: &str) -> bool {
    NAMED_KEYS.contains(&k)
        || (k.len() == 1 && (33..=126).contains(&k.as_bytes()[0]))
        || (k.strip_prefix('f').is_some_and(|v| {
            !v.is_empty()
                && v.bytes().all(|b| b.is_ascii_digit())
                && !v.starts_with('0')
                && v.parse::<u8>().is_ok_and(|n| (1..=12).contains(&n))
        }))
}

/// Returns `None` for ordinary messages and for malformed non-control JSON.
/// A malformed senderInfo is explicitly rejected without an ACK, matching Python.
pub fn sender_info(data: &[u8], token: [u8; 8]) -> Option<Result<Vec<String>, DecodeError>> {
    let obj: Value = serde_json::from_slice(data).ok()?;
    let o = obj.as_object()?;
    if o.get("type").and_then(Value::as_str) != Some("senderInfo") {
        return None;
    }
    let original_id = o.get("id").and_then(Value::as_str);
    let id = original_id.and_then(uuid_token).map(|(_, s)| s);
    let invalid = || {
        Err(error(
            "VERSION_INFO_INVALID",
            original_id.map(str::to_owned),
        ))
    };
    if !exact(o, &["id", "type", "payload"]) {
        return Some(invalid());
    }
    let Some((actual, _)) = original_id.and_then(uuid_token) else {
        return Some(invalid());
    };
    if actual != token {
        return Some(invalid());
    }
    let Some(p) = o["payload"].as_object() else {
        return Some(invalid());
    };
    let Some(version) = p.get("protocol_version").and_then(Value::as_i64) else {
        return Some(invalid());
    };
    if !p.keys().all(|k| {
        [
            "protocol_version",
            "specification_version",
            "application_version",
            "build_number",
            "platform",
            "capabilities",
        ]
        .contains(&k.as_str())
    }) {
        return Some(invalid());
    }
    if [
        "specification_version",
        "application_version",
        "build_number",
        "platform",
    ]
    .iter()
    .any(|k| {
        p.get(*k).is_some_and(|v| {
            !v.is_null() && !v.as_str().is_some_and(|s| !s.is_empty() && s.len() <= 64)
        })
    }) {
        return Some(invalid());
    }
    let capabilities = match p.get("capabilities") {
        None => Vec::new(),
        Some(Value::Array(a))
            if a.len() <= 16 && a.iter().all(|v| v.as_str().is_some_and(|s| s.len() <= 64)) =>
        {
            a.iter().map(|v| v.as_str().unwrap().to_owned()).collect()
        }
        _ => return Some(invalid()),
    };
    if version != 2 {
        return Some(Err(error("PROTOCOL_VERSION_UNSUPPORTED", id)));
    }
    Some(Ok(capabilities))
}

pub fn decode(data: &[u8], token: [u8; 8]) -> Result<Message, DecodeError> {
    if data.len() > MAX_MESSAGE_BYTES {
        return Err(error("MESSAGE_TOO_LARGE", None));
    }
    let obj: Value = serde_json::from_slice(data).map_err(|_| error("INVALID_MESSAGE", None))?;
    let o = obj
        .as_object()
        .ok_or_else(|| error("INVALID_MESSAGE", None))?;
    let original_id = o
        .get("id")
        .and_then(Value::as_str)
        .ok_or_else(|| error("INVALID_MESSAGE", None))?;
    let (got, id) = uuid_token(original_id).ok_or_else(|| error("INVALID_MESSAGE", None))?;
    if got != token {
        return Err(error("INVALID_MESSAGE", None));
    }
    let kind = o.get("type").and_then(Value::as_str).unwrap_or("");
    let p = o
        .get("payload")
        .and_then(Value::as_object)
        .ok_or_else(|| error("INVALID_PAYLOAD", Some(id.clone())))?;
    let valid = match kind {
        "text" => {
            exact(p, &["text"])
                && p["text"]
                    .as_str()
                    .is_some_and(|s| !s.is_empty() && !s.contains('\0'))
        }
        "command" => {
            exact(p, &["command"]) && p["command"].as_str().is_some_and(|s| COMMANDS.contains(&s))
        }
        "keyCombination" => {
            if !exact(p, &["modifiers", "key"]) {
                false
            } else {
                let mods = p["modifiers"].as_array();
                let key = p["key"].as_str();
                mods.is_some_and(|m| {
                    m.len() <= 5
                        && m.iter()
                            .all(|x| x.as_str().is_some_and(|s| MODIFIERS.contains(&s)))
                        && m.iter().enumerate().all(|(i, x)| !m[..i].contains(x))
                }) && key.is_some_and(valid_key)
            }
        }
        "clipboardRequest" => p.is_empty(),
        "studySync" | "studyInput" => true,
        "pointer" => match p.get("action").and_then(Value::as_str) {
            Some("move" | "scroll") => {
                exact(p, &["action", "x", "y"])
                    && ["x", "y"]
                        .iter()
                        .all(|k| p[*k].as_i64().is_some_and(|n| (-2000..=2000).contains(&n)))
            }
            Some("dragStart" | "dragEnd") => exact(p, &["action"]),
            Some("click") => {
                exact(p, &["action", "button"])
                    && p["button"]
                        .as_str()
                        .is_some_and(|s| ["left", "right", "middle", "doubleLeft"].contains(&s))
            }
            _ => false,
        },
        _ => false,
    };
    if !valid {
        return Err(error("INVALID_PAYLOAD", Some(id)));
    }
    Ok(Message {
        id,
        kind: kind.to_owned(),
        payload: p.clone(),
    })
}

pub fn ack(id: &str, code: Option<&str>) -> Value {
    match code {
        Some(code) => serde_json::json!({"id":id,"type":"ack","status":"error","error":code}),
        None => serde_json::json!({"id":id,"type":"ack","status":"success"}),
    }
}
