use crate::credentials;
#[cfg(target_os = "macos")]
use crate::discovery::scan_candidates;
use crate::discovery::{Advertiser, cleanup_link, find_characteristic, rank_advertisers};
use crate::input::{self, DesktopInput};
use crate::power::InputActivity;
use crate::secure_link::{self, Link};
#[cfg(target_os = "macos")]
use crate::state::record_connection_timing;
use crate::state::{
    CREDENTIALS_UNAVAILABLE, InputTimingSnapshot, Shared, change_registration, connection_stopped,
    discard_provisional, own_keys, peer_revoked, publish, push_input_timing, update,
    update_if_changed,
};
use btleplug::api::Peripheral as _;
#[cfg(not(target_os = "macos"))]
use btleplug::api::{Central, ScanFilter};
use btleplug::platform::Adapter;
use futures::{FutureExt, StreamExt};
use pocket_keys_receiver_core::pairing::{
    PublicKey, Registration, RegistrationError, TransactionId,
};
use pocket_keys_receiver_core::processor::Processor;
use pocket_keys_receiver_core::secure::Session;
use pocket_keys_receiver_core::{RX_UUID, SERVICE_UUID, TX_UUID};
use serde_json::{Value, json};
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};
use tauri::Manager as TauriManager;
use uuid::Uuid;

/// Shown while no iPhone is registered; connection and input stay disabled.
pub(crate) const REGISTRATION_REQUIRED: &str = "iPhoneを登録すると接続できます";
/// Shown while a registration whose `pair_committed` was lost is confirmed with `pair_recover`.
pub(crate) const RECOVERING_REGISTRATION: &str = "iPhoneとの登録を確定しています";
pub(crate) const RECOVERY_REJECTED: &str =
    "iPhoneで登録を確認できませんでした。もう一度登録してください";

pub(crate) async fn connection(
    app: &tauri::AppHandle,
    shared: &Shared,
    processor: &mut Processor<DesktopInput>,
    adapter: &Adapter,
    scan_seconds: u64,
    connect_seconds: u64,
    process_started: Instant,
) -> Result<bool, &'static str> {
    let service = Uuid::parse_str(SERVICE_UUID).map_err(|_| "設定エラー")?;
    let tx = Uuid::parse_str(TX_UUID).map_err(|_| "設定エラー")?;
    let rx = Uuid::parse_str(RX_UUID).map_err(|_| "設定エラー")?;
    #[cfg(target_os = "macos")]
    let attempt_started = Instant::now();
    update(app, shared, "reconnecting", "iPhoneを探しています");
    #[cfg(target_os = "macos")]
    let mut advertisers = match scan_candidates(
        app,
        shared,
        adapter,
        service,
        scan_seconds,
        attempt_started,
    )
    .await?
    {
        Some(advertisers) => advertisers,
        None => return Ok(false),
    };
    #[cfg(not(target_os = "macos"))]
    let mut advertisers = {
        adapter
            .start_scan(ScanFilter {
                services: vec![service],
            })
            .await
            .map_err(|_| "スキャンできません")?;
        tokio::select! {
            _ = tokio::time::sleep(Duration::from_secs(scan_seconds)) => {},
            _ = shared.wake.notified() => {
                let _ = adapter.stop_scan().await;
                if shared.quitting.load(Ordering::SeqCst) || shared.suspended.load(Ordering::SeqCst) || !shared.status.lock().expect("status lock").auto_reconnect {
                    return Ok(false);
                }
            }
        }
        let devices = adapter
            .peripherals()
            .await
            .map_err(|_| "スキャンできません");
        let _ = adapter.stop_scan().await;
        let devices = devices?;
        let mut advertisers = Vec::new();
        for device in devices {
            if let Some(properties) = device
                .properties()
                .await
                .ok()
                .flatten()
                .filter(|p| p.services.contains(&service))
            {
                advertisers.push(Advertiser {
                    id: device.id().to_string(),
                    rssi: properties.rssi,
                    device,
                });
            }
        }
        if advertisers.is_empty() {
            return Err("iPhoneを検出できません");
        }
        advertisers
    };
    let preferred = shared
        .last_authenticated
        .lock()
        .expect("last authenticated lock")
        .clone();
    rank_advertisers(&mut advertisers, preferred.as_deref());
    // Other devices may advertise the service too. One that fails before KK authenticates it is
    // not the registered iPhone; the attempt fails only when none authenticates.
    let mut first_error = None;
    for Advertiser { id, device, .. } in advertisers {
        if connection_stopped(shared) {
            return Ok(false);
        }
        update(app, shared, "reconnecting", "接続を準備しています");
        #[cfg(target_os = "macos")]
        record_connection_timing(app, shared, "connect_start", attempt_started.elapsed());
        let deadline = tokio::time::Instant::now() + Duration::from_secs(connect_seconds);
        let connect_result = match tokio::time::timeout_at(deadline, device.connect()).await {
            Ok(Ok(())) => Ok(()),
            Ok(Err(_)) => Err("BLE接続に失敗しました"),
            Err(_) => Err("BLE接続がタイムアウトしました"),
        };
        if let Err(reason) = connect_result {
            #[cfg(target_os = "macos")]
            {
                record_connection_timing(
                    app,
                    shared,
                    if reason == "BLE接続がタイムアウトしました" {
                        "connect_timeout"
                    } else {
                        "connect_error"
                    },
                    attempt_started.elapsed(),
                );
                if reason == "BLE接続がタイムアウトしました" {
                    let phase =
                        match tokio::time::timeout(Duration::from_secs(1), device.is_connected())
                            .await
                        {
                            Ok(Ok(true)) => "link_up_after_timeout",
                            Ok(Ok(false)) => "link_down_after_timeout",
                            _ => "link_state_unknown",
                        };
                    record_connection_timing(app, shared, phase, attempt_started.elapsed());
                }
            }
            cleanup_link(&device).await?;
            first_error.get_or_insert(reason);
            continue;
        }
        #[cfg(target_os = "macos")]
        record_connection_timing(app, shared, "connect_ready", attempt_started.elapsed());
        let discovery_result =
            match tokio::time::timeout_at(deadline, device.discover_services()).await {
                Ok(Ok(())) => Ok(()),
                Ok(Err(_)) => Err("サービスを確認できません"),
                Err(_) => Err("サービス確認がタイムアウトしました"),
            };
        if let Err(reason) = discovery_result {
            #[cfg(target_os = "macos")]
            record_connection_timing(
                app,
                shared,
                if reason == "サービス確認がタイムアウトしました" {
                    "services_timeout"
                } else {
                    "services_error"
                },
                attempt_started.elapsed(),
            );
            cleanup_link(&device).await?;
            first_error.get_or_insert(reason);
            continue;
        }
        #[cfg(target_os = "macos")]
        record_connection_timing(app, shared, "services_ready", attempt_started.elapsed());
        if connection_stopped(shared) {
            cleanup_link(&device).await?;
            return Ok(false);
        }
        let end = connected_session(app, shared, processor, &device, tx, rx, process_started).await;
        let cleanup = cleanup_link(&device).await;
        processor.disconnect();
        cleanup?;
        match end {
            SessionEnd::Unauthenticated(reason) => {
                first_error.get_or_insert(reason);
            }
            SessionEnd::Stopped(reason) => return Err(reason),
            SessionEnd::Authenticated(result) => {
                *shared
                    .last_authenticated
                    .lock()
                    .expect("last authenticated lock") = Some(id);
                return result.map(|()| true);
            }
        }
    }
    Err(first_error.unwrap_or("iPhoneを検出できません"))
}

/// How a session with one advertising device ended.
pub(crate) enum SessionEnd {
    /// The device was not authenticated as the registered iPhone (GATT setup or KK failed).
    Unauthenticated(&'static str),
    /// Stopped before KK for a reason unrelated to the device.
    Stopped(&'static str),
    /// KK authenticated the registered iPhone; the session ran and ended with this result.
    Authenticated(Result<(), &'static str>),
}

pub(crate) async fn connected_session(
    app: &tauri::AppHandle,
    shared: &Shared,
    processor: &mut Processor<DesktopInput>,
    device: &btleplug::platform::Peripheral,
    tx: Uuid,
    rx: Uuid,
    process_started: Instant,
) -> SessionEnd {
    let setup = async {
        let tx_char = find_characteristic(device, tx, "TXがありません")?;
        let rx_char = find_characteristic(device, rx, "RXがありません")?;
        let notifications = device
            .notifications()
            .await
            .map_err(|_| "通知を受信できません")?;
        device
            .subscribe(&tx_char)
            .await
            .map_err(|_| "通知を購読できません")?;
        Ok::<_, &'static str>((tx_char, rx_char, notifications))
    }
    .await;
    let (tx_char, rx_char, notifications) = match setup {
        Ok(setup) => setup,
        Err(reason) => return SessionEnd::Unauthenticated(reason),
    };
    let notifications = secure_link::BufferedNotifications::new(notifications);
    let link = Link::new(device, &rx_char, tx, notifications);
    let end = active_session(app, shared, processor, link, process_started).await;
    let _ = tokio::time::timeout(Duration::from_secs(5), device.unsubscribe(&tx_char)).await;
    end
}

pub(crate) fn message_type(bytes: &[u8]) -> Option<String> {
    serde_json::from_slice::<Value>(bytes)
        .ok()?
        .get("type")?
        .as_str()
        .map(str::to_owned)
}

/// Authenticates the registered (or provisional) iPhone with Noise KK, completes a provisional
/// registration with `pair_recover`, then handles encrypted traffic only.
pub(crate) async fn active_session<
    S: futures::Stream<Item = btleplug::api::ValueNotification> + Unpin,
>(
    app: &tauri::AppHandle,
    shared: &Shared,
    processor: &mut Processor<DesktopInput>,
    mut link: Link<'_, S>,
    process_started: Instant,
) -> SessionEnd {
    // Cleared before the registration is read: a later removal is seen by `peer_revoked`, with the
    // request set.
    shared.unpair_requested.store(false, Ordering::SeqCst);
    let (peer, recover) = {
        let guard = shared.credentials.lock().expect("credentials lock");
        let Some(credentials) = guard.as_ref() else {
            return SessionEnd::Stopped(CREDENTIALS_UNAVAILABLE);
        };
        let registration = &credentials.registration;
        let Some(peer) = registration.connectable_peer(credentials::now()) else {
            return SessionEnd::Stopped(REGISTRATION_REQUIRED);
        };
        let recover = match registration {
            Registration::Provisional { transaction, .. } => Some(*transaction),
            _ => None,
        };
        (*peer, recover)
    };
    let keys = match own_keys(shared) {
        Ok(keys) => keys,
        Err(reason) => return SessionEnd::Stopped(reason),
    };
    update(
        app,
        shared,
        "reconnecting",
        if recover.is_some() {
            RECOVERING_REGISTRATION
        } else {
            "iPhoneを認証しています"
        },
    );
    let connected = secure_link::connect(&mut link, &keys, &peer).await;
    drop(keys);
    let mut session = match connected {
        Ok(session) => session,
        Err(reason) => return SessionEnd::Unauthenticated(reason),
    };
    if peer_revoked(shared, &peer) {
        return SessionEnd::Authenticated(
            if send_unpair_if_requested(shared, &mut link, &mut session).await {
                Ok(())
            } else {
                Err(REGISTRATION_REQUIRED)
            },
        );
    }
    if let Some(transaction) = recover {
        if let Err(reason) =
            recover_registration(shared, &mut link, &mut session, &transaction).await
        {
            return SessionEnd::Authenticated(Err(reason));
        }
    }
    SessionEnd::Authenticated(
        serve_session(
            app,
            shared,
            processor,
            link,
            session,
            &peer,
            process_started,
        )
        .await,
    )
}

/// Tells the iPhone that its registration was removed on this PC, when that ended the session.
pub(crate) async fn send_unpair_if_requested<
    S: futures::Stream<Item = btleplug::api::ValueNotification> + Unpin,
>(
    shared: &Shared,
    link: &mut Link<'_, S>,
    session: &mut Session,
) -> bool {
    if !shared.unpair_requested.swap(false, Ordering::SeqCst) {
        return false;
    }
    let _ = link
        .send_sealed(session, &secure_link::pairing_message("unpair", json!({})))
        .await;
    true
}

/// Completes a provisional registration whose `pair_committed` was lost. The iPhone answers
/// `pair_recover` with the proof only the two parties of that XXpsk0 handshake can compute.
pub(crate) async fn recover_registration<
    S: futures::Stream<Item = btleplug::api::ValueNotification> + Unpin,
>(
    shared: &Shared,
    link: &mut Link<'_, S>,
    session: &mut Session,
    transaction: &TransactionId,
) -> Result<(), &'static str> {
    let request = secure_link::pairing_message(
        "pair_recover",
        json!({"transaction": secure_link::encode_transaction(transaction)}),
    );
    link.send_sealed(session, &request).await?;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    let reply = match link
        .expect_sealed(session, "pair_recovered", deadline)
        .await
    {
        Ok(reply) => reply,
        Err(secure_link::PEER_ABORTED) => {
            discard_provisional(shared, transaction);
            return Err(RECOVERY_REJECTED);
        }
        // The link failed: the provisional registration stays for another attempt until it expires.
        Err(reason) => return Err(reason),
    };
    let proof = secure_link::decode_proof(&reply)
        .ok()
        .filter(|_| secure_link::transaction_matches(&reply, transaction));
    let recovered = match proof {
        Some(proof) => change_registration(shared, |registration| {
            registration
                .recover(transaction, &proof, credentials::now())
                .map_err(|error| match error {
                    RegistrationError::ProofMismatch => RECOVERY_REJECTED,
                    _ => "登録を確定できません",
                })
        }),
        None => Err(RECOVERY_REJECTED),
    };
    if recovered == Err(RECOVERY_REJECTED) {
        link.abort_sealed(session, "failed").await;
        discard_provisional(shared, transaction);
    }
    recovered
}

/// Handles encrypted traffic with the authenticated, registered iPhone `peer`.
pub(crate) async fn serve_session<
    S: futures::Stream<Item = btleplug::api::ValueNotification> + Unpin,
>(
    app: &tauri::AppHandle,
    shared: &Shared,
    processor: &mut Processor<DesktopInput>,
    mut link: Link<'_, S>,
    mut session: Session,
    peer: &PublicKey,
    process_started: Instant,
) -> Result<(), &'static str> {
    let _activity = InputActivity::begin();
    let hello = json!({"type":"hello","version":2,"protocol_version":2,
        "specification_version":"2.7","application_version":env!("CARGO_PKG_VERSION"),"platform":if cfg!(target_os="macos") {"macOS"} else {"Windows"},
        "capabilities":["sender_info","office_shortcuts","trackpad","trackpad_unacked_v1","trackpad_drag_v1","trackpad_double_click_v1"]});
    link.send_sealed(&mut session, &hello).await?;
    if shared.quitting.load(Ordering::SeqCst)
        || shared.suspended.load(Ordering::SeqCst)
        || !shared.status.lock().expect("status lock").auto_reconnect
    {
        return Ok(());
    }
    update(app, shared, "connected", "iPhoneからの通信を待っています");
    let mut hide_at = (shared.hide_after_connect.load(Ordering::SeqCst) && input::input_ready())
        .then(|| tokio::time::Instant::now() + Duration::from_secs(2));
    let mut timings_published = Instant::now();
    let mut heartbeat = tokio::time::interval(Duration::from_secs(30));
    heartbeat.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    'session: loop {
        if shared.suspended.load(Ordering::SeqCst) {
            break;
        }
        tokio::select! {
            // A removal or stop request wins over frames that are already waiting.
            biased;
            _ = shared.wake.notified() => {
                if peer_revoked(shared, peer) {
                    send_unpair_if_requested(shared, &mut link, &mut session).await;
                    break;
                }
                if connection_stopped(shared) { break; }
            }
            _ = heartbeat.tick() => {},
            _ = async {
                if let Some(at) = hide_at { tokio::time::sleep_until(at).await; }
                else { std::future::pending::<()>().await; }
            } => {
                hide_at = None;
                if shared.hide_after_connect.swap(false, Ordering::SeqCst) {
                    if let Some(window) = app.get_webview_window("main") { let _ = window.hide(); }
                }
            }
            item = link.notifications.next() => {
                let Some(first) = item else { break; };
                // Drain frames that are already waiting, merging movement, before
                // executing it. btleplug silently drops the oldest of 16 otherwise.
                let mut next = Some(first);
                let mut drained = 0;
                while let Some(item) = next.take() {
                    drained += 1;
                    if link.is_tx(&item) {
                        let processing_started = Instant::now();
                        if let Some(bytes) = link.open_frame(&mut session, &item.value)? {
                            if message_type(&bytes).as_deref() == Some("unpair") {
                                change_registration(shared, |registration| {
                                    registration.remove();
                                    Ok(())
                                })?;
                                update(app, shared, "disconnected", "iPhoneで登録が解除されました");
                                return Ok(());
                            }
                            if peer_revoked(shared, peer) {
                                send_unpair_if_requested(shared, &mut link, &mut session).await;
                                break 'session;
                            }
                            if let Some(ack) = processor.receive_message(&bytes, process_started.elapsed().as_millis() as u64) {
                                let processing_ms = processing_started.elapsed().as_millis() as u64;
                                let input_timing = processor.input().take_last_timing();
                                let detail = match ack.get("error").and_then(|value| value.as_str()) {
                                    Some("CLIPBOARD_READ_FAILED") => input::clipboard_read_failure_detail(),
                                    Some("CLIPBOARD_WRITE_FAILED") => "クリップボードへ本文を書き込めません",
                                    Some("PASTE_FAILED") => "貼り付け操作を送れません",
                                    Some("INPUT_FAILED") => "入力先と権限を確認してください",
                                    Some(_) => "受信データを処理できません",
                                    None => "iPhoneからの通信を待っています",
                                };
                                let status_started = Instant::now();
                                update_if_changed(app, shared, "connected", detail);
                                let status_ms = status_started.elapsed().as_millis() as u64;
                                let ack_started = Instant::now();
                                link.send_sealed(&mut session, &ack).await?;
                                let timing = InputTimingSnapshot {
                                    message_id: ack.get("id").and_then(|value| value.as_str()).map(str::to_owned),
                                    frame_assembly_ms: None,
                                    processing_ms,
                                    dispatch_ms: input_timing.map(|value| value.dispatch_ms),
                                    input_ms: input_timing.map(|value| value.input_ms),
                                    status_ms,
                                    ack_write_ms: ack_started.elapsed().as_millis() as u64,
                                };
                                push_input_timing(&mut shared.status.lock().expect("status lock").input_timings, timing);
                                // The diagnostic timings refresh at most once a second rather than
                                // re-rendering the window for every input.
                                if timings_published.elapsed() >= Duration::from_secs(1) {
                                    publish(app, shared);
                                    timings_published = Instant::now();
                                }
                            }
                        }
                    }
                    if drained < 64 {
                        next = link.notifications.next().now_or_never().flatten();
                    }
                }
                processor.flush_pointer();
            }
        }
        if !link.is_connected().await {
            break;
        }
    }
    shared.hide_after_connect.store(false, Ordering::SeqCst);
    Ok(())
}
