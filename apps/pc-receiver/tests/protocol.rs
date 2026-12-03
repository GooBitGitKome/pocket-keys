use base64::{engine::general_purpose::STANDARD, Engine};
use pocket_keys_receiver_core::{
    framing::ChunkAssembler,
    message::{decode, Message},
    processor::{InputSink, Processor},
};
use serde_json::Value;

#[derive(Default)]
struct Recorder(Vec<String>);
impl InputSink for Recorder {
    fn execute(&mut self, message: &Message) -> Result<(), &'static str> {
        self.0.push(message.kind.clone());
        Ok(())
    }
}

fn frame_for(message: &Value) -> Vec<u8> {
    let id = message["id"].as_str().unwrap();
    let token = pocket_keys_receiver_core::message::uuid_token(id)
        .unwrap()
        .0;
    let mut frame = Vec::from(&b"V2"[..]);
    frame.extend_from_slice(&token);
    frame.extend_from_slice(&0u16.to_be_bytes());
    frame.extend_from_slice(&1u16.to_be_bytes());
    frame.extend_from_slice(&serde_json::to_vec(message).unwrap());
    frame
}

#[test]
fn frame_assembly_timing_starts_at_first_chunk_and_clears_after_read() {
    let message = serde_json::json!({"id":"550e8400-e29b-41d4-a716-446655440000",
        "type":"command","payload":{"command":"backspace"}});
    let full = frame_for(&message);
    let payload = &full[14..];
    let midpoint = payload.len() / 2;
    let mut first = full[..10].to_vec();
    first.extend_from_slice(&0u16.to_be_bytes());
    first.extend_from_slice(&2u16.to_be_bytes());
    first.extend_from_slice(&payload[..midpoint]);
    let mut second = full[..10].to_vec();
    second.extend_from_slice(&1u16.to_be_bytes());
    second.extend_from_slice(&2u16.to_be_bytes());
    second.extend_from_slice(&payload[midpoint..]);
    let mut processor = Processor::new(Recorder::default());
    assert!(processor.receive(&first, 100).is_none());
    assert_eq!(processor.take_last_frame_assembly_ms(), None);
    assert_eq!(
        processor.receive(&second, 135).unwrap()["status"],
        "success"
    );
    assert_eq!(processor.take_last_frame_assembly_ms(), Some(35));
    assert_eq!(processor.take_last_frame_assembly_ms(), None);
}

#[test]
fn existing_shared_fixtures_reassemble_and_decode() {
    let fixtures: Value =
        serde_json::from_str(include_str!("../../../tests/fixtures/protocol.json")).unwrap();
    for fixture in fixtures.as_array().unwrap() {
        for frames in fixture["frames"].as_object().unwrap().values() {
            let mut assembler = ChunkAssembler::new();
            let mut completed = None;
            for encoded in frames.as_array().unwrap() {
                completed = assembler
                    .add(&STANDARD.decode(encoded.as_str().unwrap()).unwrap(), 0)
                    .unwrap()
                    .or(completed);
            }
            let (token, bytes) = completed.unwrap();
            assert_eq!(
                bytes,
                STANDARD
                    .decode(fixture["json_base64"].as_str().unwrap())
                    .unwrap()
            );
            // Study messages are framed but intentionally outside the ordinary input decoder.
            if !fixture["message"]["type"]
                .as_str()
                .unwrap()
                .starts_with("study")
            {
                let decoded = decode(&bytes, token).unwrap();
                assert_eq!(
                    decoded.payload,
                    fixture["message"]["payload"].as_object().unwrap().clone()
                );
            }
        }
    }
}

#[test]
fn ack_loss_and_disconnect_do_not_repeat_input() {
    let id = "550e8400-e29b-41d4-a716-446655440000";
    let message = serde_json::json!({"id":id,"type":"text","payload":{"text":"こんにちは"}});
    let mut p = Processor::new(Recorder::default());
    let first = p.receive(&frame_for(&message), 0).unwrap();
    p.disconnect();
    assert_eq!(p.receive(&frame_for(&message), 1).unwrap(), first);
    assert_eq!(p.input().0.len(), 1);
    let mut changed = message;
    changed["payload"]["text"] = Value::String("変更".into());
    assert_eq!(
        p.receive(&frame_for(&changed), 2).unwrap()["error"],
        "ID_CONFLICT"
    );
    assert_eq!(p.input().0.len(), 1);
}

#[test]
fn sender_info_is_control_only_and_enables_pointer() {
    let id = "550e8400-e29b-41d4-a716-446655440000";
    let control = serde_json::json!({"id":id,"type":"senderInfo","payload":{
        "protocol_version":2,"capabilities":["trackpad"]}});
    let mut p = Processor::new(Recorder::default());
    assert!(p.receive(&frame_for(&control), 0).is_none());
    assert!(p.input().0.is_empty());
    let pointer = serde_json::json!({"id":"550e8400-e29b-41d4-a716-446655440001",
        "type":"pointer","payload":{"action":"click","button":"left"}});
    assert_eq!(
        p.receive(&frame_for(&pointer), 1).unwrap()["status"],
        "success"
    );
    assert_eq!(p.input().0, ["pointer"]);
}

#[test]
fn python_uuid_spellings_use_the_same_id_and_token() {
    use pocket_keys_receiver_core::message::uuid_token;
    let canonical = "550e8400-e29b-41d4-a716-446655440000";
    for spelling in [
        "550E8400E29B41D4A716446655440000",
        "{550e8400-e29b-41d4-a716-446655440000}",
        "urn:uuid:550e8400-e29b-41d4-a716-446655440000",
    ] {
        assert_eq!(uuid_token(spelling), uuid_token(canonical));
    }
    assert!(uuid_token("{550e8400-e29b-41d4-a716-446655440000").is_none());
}

#[test]
fn completed_result_expires_after_ten_minutes() {
    let message = serde_json::json!({"id":"550e8400-e29b-41d4-a716-446655440000",
        "type":"text","payload":{"text":"a"}});
    let mut p = Processor::new(Recorder::default());
    p.receive(&frame_for(&message), 0);
    p.receive(&frame_for(&message), 599_999);
    assert_eq!(p.input().0.len(), 1);
    p.receive(&frame_for(&message), 600_000);
    assert_eq!(p.input().0.len(), 2);
}

#[test]
fn failed_input_result_is_reused_after_ack_loss() {
    #[derive(Default)]
    struct Failing(usize);
    impl InputSink for Failing {
        fn execute(&mut self, _: &Message) -> Result<(), &'static str> {
            self.0 += 1;
            Err("PASTE_FAILED")
        }
    }
    let message = serde_json::json!({"id":"550e8400-e29b-41d4-a716-446655440000",
        "type":"text","payload":{"text":"a"}});
    let mut p = Processor::new(Failing::default());
    let first = p.receive(&frame_for(&message), 1).unwrap();
    assert_eq!(first["error"], "PASTE_FAILED");
    p.disconnect();
    assert_eq!(p.receive(&frame_for(&message), 2000), Some(first));
    assert_eq!(p.input().0, 1);
}

#[test]
fn ordinary_inputs_ack_only_after_sink_success() {
    let mut p = Processor::new(Recorder::default());
    for (i, (kind, payload)) in [
        ("text", serde_json::json!({"text":"hello"})),
        ("command", serde_json::json!({"command":"paste"})),
        (
            "keyCombination",
            serde_json::json!({"modifiers":["shift"],"key":"tab"}),
        ),
    ]
    .into_iter()
    .enumerate()
    {
        let message = serde_json::json!({
            "id":format!("550e8400-e29b-41d4-a716-44665544000{i}"),
            "type":kind,"payload":payload
        });
        assert_eq!(
            p.receive(&frame_for(&message), i as u64).unwrap()["status"],
            "success"
        );
    }
    assert_eq!(p.input().0, ["text", "command", "keyCombination"]);
}

#[test]
fn pointer_requires_negotiated_capability() {
    let pointer = serde_json::json!({
        "id":"550e8400-e29b-41d4-a716-446655440010",
        "type":"pointer","payload":{"action":"click","button":"left"}
    });
    let mut p = Processor::new(Recorder::default());
    let result = p.receive(&frame_for(&pointer), 0).unwrap();
    assert_eq!(result["error"], "CAPABILITY_UNSUPPORTED");
    assert!(p.input().0.is_empty());
}

#[test]
fn study_operations_are_rejected_without_input() {
    let mut p = Processor::new(Recorder::default());
    for (i, kind) in ["studySync", "studyInput"].into_iter().enumerate() {
        let message = serde_json::json!({
            "id":format!("550e8400-e29b-41d4-a716-44665544002{i}"),
            "type":kind,"payload":{"action":"start"}
        });
        let result = p.receive(&frame_for(&message), i as u64).unwrap();
        assert_eq!(result["error"], "CAPABILITY_UNSUPPORTED");
    }
    assert!(p.input().0.is_empty());
}

#[test]
fn negotiated_movement_skips_ack_but_click_keeps_it() {
    let mut p = Processor::new(Recorder::default());
    let hello = serde_json::json!({"id":"550e8400-e29b-41d4-a716-446655440010",
        "type":"senderInfo","payload":{"protocol_version":2,"capabilities":["trackpad","trackpad_unacked_v1"]}});
    let movement = serde_json::json!({"id":"550e8400-e29b-41d4-a716-446655440011",
        "type":"pointer","payload":{"action":"move","x":1,"y":0}});
    let click = serde_json::json!({"id":"550e8400-e29b-41d4-a716-446655440012",
        "type":"pointer","payload":{"action":"click","button":"left"}});
    assert!(p.receive(&frame_for(&hello), 0).is_none());
    assert!(p.receive(&frame_for(&movement), 1).is_none());
    assert_eq!(p.input().0.len(), 1);
    assert_eq!(p.receive(&frame_for(&click), 2).unwrap()["status"], "success");
    assert_eq!(p.input().0.len(), 2);
    p.disconnect();
    assert_eq!(p.receive(&frame_for(&movement), 3).unwrap()["error"], "CAPABILITY_UNSUPPORTED");
}

#[test]
fn drag_transitions_are_acknowledged_and_disconnect_releases_input() {
    #[derive(Default)]
    struct DragRecorder(Vec<String>);
    impl InputSink for DragRecorder {
        fn execute(&mut self, message: &Message) -> Result<(), &'static str> {
            self.0.push(message.payload["action"].as_str().unwrap().into());
            Ok(())
        }
        fn disconnect(&mut self) {
            self.0.push("disconnect".into());
        }
    }
    let mut processor = Processor::new(DragRecorder::default());
    let hello = serde_json::json!({"id":"550e8400-e29b-41d4-a716-446655440020",
        "type":"senderInfo","payload":{"protocol_version":2,"capabilities":["trackpad","trackpad_unacked_v1"]}});
    assert!(processor.receive(&frame_for(&hello), 0).is_none());
    for (index, payload) in [
        serde_json::json!({"action":"dragStart"}),
        serde_json::json!({"action":"move","x":1,"y":2}),
        serde_json::json!({"action":"dragEnd"}),
    ].into_iter().enumerate() {
        let message = serde_json::json!({"id":format!("550e8400-e29b-41d4-a716-44665544003{index}"),
            "type":"pointer","payload":payload});
        let result = processor.receive(&frame_for(&message), index as u64 + 1);
        assert_eq!(result.is_some(), index != 1);
        if let Some(ack) = result { assert_eq!(ack["status"], "success"); }
    }
    processor.disconnect();
    assert_eq!(processor.input().0, ["dragStart", "move", "dragEnd", "disconnect"]);
}

#[derive(Default)]
struct Payloads(Vec<Value>);
impl InputSink for Payloads {
    fn execute(&mut self, message: &Message) -> Result<(), &'static str> {
        self.0.push(Value::Object(message.payload.clone()));
        Ok(())
    }
}

#[test]
fn queued_movement_merges_without_losing_distance_or_order() {
    let mut p = Processor::new(Payloads::default());
    let mut n = 0;
    let mut message = |kind: &str, payload: Value| {
        n += 1;
        frame_for(&serde_json::json!({
            "id":format!("550e8400-e29b-41d4-a716-4466554401{n:02}"),"type":kind,"payload":payload}))
    };
    let hello = frame_for(&serde_json::json!({"id":"550e8400-e29b-41d4-a716-446655440010",
        "type":"senderInfo","payload":{"protocol_version":2,"capabilities":["trackpad","trackpad_unacked_v1"]}}));
    assert!(p.receive(&hello, 0).is_none());
    // frame tokens use the first 8 UUID bytes, so each frame completes before the next.
    for (x, y) in [(5, -2), (7, 1)] {
        let f = message("pointer", serde_json::json!({"action":"move","x":x,"y":y}));
        assert!(p.receive_queued(&f, 1).is_none());
    }
    assert!(p.input().0.is_empty());
    let f = message("pointer", serde_json::json!({"action":"click","button":"left"}));
    assert_eq!(p.receive_queued(&f, 2).unwrap()["status"], "success");
    for y in [1500, 1500] {
        let f = message("pointer", serde_json::json!({"action":"scroll","x":0,"y":y}));
        assert!(p.receive_queued(&f, 3).is_none());
    }
    p.flush_pointer();
    assert_eq!(p.input().0, vec![
        serde_json::json!({"action":"move","x":12,"y":-1}),
        serde_json::json!({"action":"click","button":"left"}),
        serde_json::json!({"action":"scroll","x":0,"y":1500}),
        serde_json::json!({"action":"scroll","x":0,"y":1500}),
    ]);
    let f = message("pointer", serde_json::json!({"action":"move","x":1,"y":1}));
    p.receive_queued(&f, 4);
    p.disconnect();
    p.flush_pointer();
    assert_eq!(p.input().0.len(), 4);
}
