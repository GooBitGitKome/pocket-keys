use crate::credentials;
use crate::discovery::{cleanup_link, find_characteristic, get_adapter, scan_all};
use crate::secure_link::{self, Link};
use crate::session::RECOVERING_REGISTRATION;
use crate::state::{
    PairingPhase, Shared, change_registration, discard_provisional, own_keys, publish, update,
};
use btleplug::api::{Central, Peripheral as _};
use btleplug::platform::Adapter;
use pocket_keys_receiver_core::pairing::{Pin, PinRejected, TransactionId};
use pocket_keys_receiver_core::{RX_UUID, TX_UUID};
use serde_json::json;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};
use uuid::Uuid;

pub(crate) const PAIRING_CANCELLED: &str = "登録を取り消しました";

pub(crate) async fn pairing_cancelled(shared: &Shared) {
    loop {
        shared.wake.notified().await;
        if shared.quitting.load(Ordering::SeqCst)
            || shared.pairing.lock().expect("pairing lock").is_none()
        {
            return;
        }
    }
}

pub(crate) fn record_pin_failure(shared: &Shared) {
    if let Some((_, window)) = shared
        .pairing
        .lock()
        .expect("pairing lock")
        .as_mut()
        .and_then(|request| request.pin.as_mut())
    {
        window.record_failure();
    }
}

pub(crate) fn pin_remaining(shared: &Shared) -> Duration {
    shared
        .pairing
        .lock()
        .expect("pairing lock")
        .as_ref()
        .and_then(|request| request.pin.as_ref())
        .map_or(Duration::ZERO, |(_, window)| {
            window.remaining_time(Instant::now())
        })
}

/// `begun` is set to the transaction once its provisional registration was saved.
pub(crate) async fn pair_device(
    app: &tauri::AppHandle,
    shared: &Shared,
    adapter: &Adapter,
    id: &str,
    pin: &Pin,
    deadline: tokio::time::Instant,
    begun: &mut Option<TransactionId>,
) -> Result<(), &'static str> {
    let device = adapter
        .peripherals()
        .await
        .map_err(|_| "スキャンできません")?
        .into_iter()
        .find(|device| device.id().to_string() == id)
        .ok_or("選択したiPhoneが見つかりません。もう一度探してください")?;
    update(
        app,
        shared,
        "reconnecting",
        "選択したiPhoneに接続しています",
    );
    let connect_deadline = tokio::time::Instant::now() + Duration::from_secs(15);
    let linked = async {
        tokio::time::timeout_at(connect_deadline, device.connect())
            .await
            .map_err(|_| "BLE接続がタイムアウトしました")?
            .map_err(|_| "BLE接続に失敗しました")?;
        tokio::time::timeout_at(connect_deadline, device.discover_services())
            .await
            .map_err(|_| "サービス確認がタイムアウトしました")?
            .map_err(|_| "サービスを確認できません")
    }
    .await;
    let result = match linked {
        Ok(()) => tokio::select! {
            result = pair_on_device(app, shared, &device, pin, deadline, begun) => result,
            _ = pairing_cancelled(shared) => Err(PAIRING_CANCELLED),
        },
        Err(reason) => Err(reason),
    };
    cleanup_link(&device).await?;
    result
}

/// CPace + XXpsk0, provisional registration, then the encrypted commit exchange.
pub(crate) async fn pair_on_device(
    app: &tauri::AppHandle,
    shared: &Shared,
    device: &btleplug::platform::Peripheral,
    pin: &Pin,
    deadline: tokio::time::Instant,
    begun: &mut Option<TransactionId>,
) -> Result<(), &'static str> {
    let tx = Uuid::parse_str(TX_UUID).map_err(|_| "設定エラー")?;
    let rx = Uuid::parse_str(RX_UUID).map_err(|_| "設定エラー")?;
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
    let keys = own_keys(shared)?;
    let mut link = Link::new(device, &rx_char, tx, notifications);
    update(app, shared, "reconnecting", "iPhoneにPINを入力してください");
    let run = secure_link::pair(&mut link, pin, &keys, deadline).await;
    drop(keys);
    let answered = run.answered;
    let outcome = async {
        let secure_link::Paired {
            peer,
            transaction,
            proof,
            mut session,
        } = run.result?;
        let remaining = pin_remaining(shared);
        change_registration(shared, |registration| {
            registration
                .begin(peer, transaction, proof, remaining, credentials::now())
                .map_err(|_| "登録済みのiPhoneがあります")
        })?;
        *begun = Some(transaction);
        link.send_sealed(
            &mut session,
            &secure_link::pairing_message(
                "pair_commit",
                json!({"transaction": secure_link::encode_transaction(&transaction)}),
            ),
        )
        .await?;
        let reply = link
            .expect_sealed(
                &mut session,
                "pair_committed",
                tokio::time::Instant::now() + Duration::from_secs(15),
            )
            .await?;
        if !secure_link::transaction_matches(&reply, &transaction) {
            return Err(secure_link::PROTOCOL_ERROR);
        }
        change_registration(shared, |registration| {
            registration
                .commit(&transaction, credentials::now())
                .map_err(|_| "登録を確定できません")
        })
    }
    .await;
    // Once the provisional registration exists the PIN was proven; a later failure is recovered
    // with KK instead of counting against the PIN.
    if outcome.is_err() && answered && begun.is_none() {
        record_pin_failure(shared);
    }
    outcome
}

/// One step of the explicit pairing flow: scan, wait for a choice, or run the PIN exchange.
pub(crate) async fn pairing_step(
    app: &tauri::AppHandle,
    shared: &Shared,
    phase: PairingPhase,
    cache: &mut Option<Adapter>,
) {
    match phase {
        PairingPhase::Choosing => {
            update(
                app,
                shared,
                "disconnected",
                "登録するiPhoneを選んでください",
            );
            shared.wake.notified().await;
        }
        PairingPhase::Scanning => {
            update(
                app,
                shared,
                "reconnecting",
                "登録できるiPhoneを探しています",
            );
            let found = match get_adapter(cache).await {
                Ok(adapter) => scan_all(shared, &adapter).await,
                Err(reason) => Err(reason),
            };
            if let Some(request) = shared
                .pairing
                .lock()
                .expect("pairing lock")
                .as_mut()
                .filter(|request| request.phase == PairingPhase::Scanning)
            {
                request.phase = PairingPhase::Choosing;
                request.candidates = found.as_ref().map_or_else(|_| Vec::new(), Clone::clone);
            }
            shared
                .status
                .lock()
                .expect("status lock")
                .last_connection_error = found.err();
            publish(app, shared);
        }
        PairingPhase::Pairing => {
            let prepared = {
                let mut pairing = shared.pairing.lock().expect("pairing lock");
                let now = Instant::now();
                let checked = pairing.as_ref().and_then(|request| {
                    let (pin, window) = request.pin.as_ref()?;
                    Some(window.check(now).map(|()| {
                        (
                            Pin::parse(pin.as_str()).expect("stored PIN is valid"),
                            tokio::time::Instant::now() + window.remaining_time(now),
                            request.chosen.clone().unwrap_or_default(),
                        )
                    }))
                });
                if matches!(checked, Some(Err(_)) | None) {
                    pairing.take();
                }
                checked
            };
            let (pin, deadline, id) = match prepared {
                Some(Ok(values)) => values,
                Some(Err(PinRejected::TooManyAttempts)) => {
                    update(
                        app,
                        shared,
                        "disconnected",
                        "PINの試行回数が上限に達しました。もう一度登録を始めてください",
                    );
                    return;
                }
                Some(Err(PinRejected::Expired)) => {
                    update(
                        app,
                        shared,
                        "disconnected",
                        "PINの有効期限が切れました。もう一度登録を始めてください",
                    );
                    return;
                }
                None => return,
            };
            let mut begun = None;
            let result = match get_adapter(cache).await {
                Ok(adapter) => {
                    pair_device(app, shared, &adapter, &id, &pin, deadline, &mut begun).await
                }
                Err(reason) => Err(reason),
            };
            match result {
                Ok(()) => {
                    shared.pairing.lock().expect("pairing lock").take();
                    shared
                        .status
                        .lock()
                        .expect("status lock")
                        .last_connection_error = None;
                    shared.urgent_attempt.store(true, Ordering::SeqCst);
                    update(
                        app,
                        shared,
                        "reconnecting",
                        "iPhoneを登録しました。接続しています",
                    );
                }
                Err(reason) => {
                    shared
                        .status
                        .lock()
                        .expect("status lock")
                        .last_connection_error = Some(reason);
                    if let Some(transaction) = begun {
                        let cancelled = shared
                            .pairing
                            .lock()
                            .expect("pairing lock")
                            .take()
                            .is_none();
                        if cancelled {
                            // Cancelled after the PIN was proven: the registration must not complete later.
                            discard_provisional(shared, &transaction);
                            update(app, shared, "disconnected", reason);
                        } else {
                            // `pair_committed` was lost. End the request (a new PIN exchange would only
                            // get `busy`) and confirm the registration over KK with `pair_recover`.
                            shared.urgent_attempt.store(true, Ordering::SeqCst);
                            update(app, shared, "reconnecting", RECOVERING_REGISTRATION);
                        }
                        return;
                    }
                    if shared.pairing.lock().expect("pairing lock").is_none() {
                        update(app, shared, "disconnected", reason);
                        return;
                    }
                    update(app, shared, "reconnecting", reason);
                    tokio::select! {
                        _ = tokio::time::sleep(Duration::from_secs(2)) => {},
                        _ = pairing_cancelled(shared) => {},
                    }
                }
            }
        }
    }
}
