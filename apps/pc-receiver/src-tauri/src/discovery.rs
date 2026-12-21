#[cfg(target_os = "macos")]
use crate::state::record_connection_timing;
use crate::state::{Candidate, Shared};
#[cfg(target_os = "macos")]
use btleplug::api::CentralEvent;
use btleplug::api::{Central, Manager as _, Peripheral as _, ScanFilter};
use btleplug::platform::{Adapter, Manager};
use futures::StreamExt;
use pocket_keys_receiver_core::SERVICE_UUID;
#[cfg(target_os = "macos")]
use std::collections::HashSet;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};
use uuid::Uuid;

/// Most advertising devices tried per connection attempt; each has its own link and KK deadlines.
pub(crate) const MAX_CANDIDATES: usize = 3;

pub(crate) async fn make_adapter() -> Result<Adapter, &'static str> {
    let manager = Manager::new()
        .await
        .map_err(|_| "Bluetoothを利用できません")?;
    manager
        .adapters()
        .await
        .map_err(|_| "Bluetoothを利用できません")?
        .into_iter()
        .next()
        .ok_or("Bluetoothアダプターがありません")
}

/// A device advertising the PocketKeys service; KK decides whether it is the registered iPhone.
pub(crate) struct Advertiser {
    pub(crate) id: String,
    pub(crate) rssi: Option<i16>,
    pub(crate) device: btleplug::platform::Peripheral,
}

/// Order to try advertisers: the device that last authenticated, then the strongest signal.
pub(crate) fn rank_advertisers(advertisers: &mut Vec<Advertiser>, preferred: Option<&str>) {
    advertisers.sort_by_key(|advertiser| {
        (
            Some(advertiser.id.as_str()) != preferred,
            std::cmp::Reverse(advertiser.rssi),
        )
    });
    advertisers.truncate(MAX_CANDIDATES);
}

#[cfg(target_os = "macos")]
pub(crate) async fn scan_candidates(
    app: &tauri::AppHandle,
    shared: &Shared,
    adapter: &Adapter,
    service: Uuid,
    scan_seconds: u64,
    attempt_started: Instant,
) -> Result<Option<Vec<Advertiser>>, &'static str> {
    // Keep CoreBluetooth's peripheral handles across scans. clear_peripherals()
    // cancels their connections asynchronously, so calling it immediately
    // before every scan can race the next connect request. Only events observed
    // by this scan may contribute a candidate below.
    let mut events = adapter.events().await.map_err(|_| "スキャンできません")?;
    let scan_deadline = tokio::time::Instant::now() + Duration::from_secs(scan_seconds);
    let mut first_match_at = None;
    let mut matches = HashSet::new();
    let mut seen_this_scan = HashSet::new();
    let mut fresh_discoveries = HashSet::new();
    record_connection_timing(app, shared, "scan_start", attempt_started.elapsed());
    // Match the Python receiver: scan without an OS service filter, then
    // inspect the advertised service UUID in this process. CoreBluetooth may
    // otherwise omit a peripheral before we can examine its advertisement.
    adapter
        .start_scan(ScanFilter::default())
        .await
        .map_err(|_| "スキャンできません")?;
    let scanned = loop {
        // The native CoreBluetooth probe completed a link after waiting between
        // discovery and connect. Give the advertisement a short settling period
        // even for a pinned peer; keep the original deadline when no match exists.
        let until = first_match_at
            .map(|first: tokio::time::Instant| first + Duration::from_secs(2))
            .unwrap_or(scan_deadline);
        tokio::select! {
            event = tokio::time::timeout_at(until, events.next()) => {
                match event {
                    Ok(Some(CentralEvent::ServicesAdvertisement { id, services })) => {
                        seen_this_scan.insert(id.clone());
                        if !services.contains(&service) {
                            continue;
                        }
                        if matches.insert(id) && matches.len() == 1 {
                            record_connection_timing(
                                app,
                                shared,
                                "advertisement_seen",
                                attempt_started.elapsed(),
                            );
                        }
                        first_match_at.get_or_insert_with(tokio::time::Instant::now);
                    }
                    Ok(Some(CentralEvent::DeviceDiscovered(id))) => {
                        fresh_discoveries.insert(id.clone());
                        seen_this_scan.insert(id);
                    }
                    Ok(Some(CentralEvent::DeviceUpdated(id))) => {
                        seen_this_scan.insert(id);
                    }
                    Ok(Some(_)) => {}
                    Ok(None) => break Err("スキャンできません"),
                    Err(_) => break Ok(()),
                }
            }
            _ = shared.wake.notified() => {
                if shared.quitting.load(Ordering::SeqCst)
                    || shared.suspended.load(Ordering::SeqCst)
                    || !shared.status.lock().expect("status lock").auto_reconnect {
                    break Ok(());
                }
            }
        }
    };
    let _ = adapter.stop_scan().await;
    scanned?;
    if shared.quitting.load(Ordering::SeqCst)
        || shared.suspended.load(Ordering::SeqCst)
        || !shared.status.lock().expect("status lock").auto_reconnect
    {
        record_connection_timing(app, shared, "scan_cancelled", attempt_started.elapsed());
        return Ok(None);
    }
    // The event stream is bounded. A newly discovered handle may have refreshed
    // properties even if its ServicesAdvertisement event was lost. An existing
    // handle can retain an old service UUID, so never use its cached properties
    // as a substitute for a current ServicesAdvertisement event.
    let property_matches = tokio::time::timeout(Duration::from_secs(2), async {
        let mut found = HashSet::new();
        for id in &fresh_discoveries {
            let Ok(device) = adapter.peripheral(id).await else {
                continue;
            };
            if device
                .properties()
                .await
                .ok()
                .flatten()
                .is_some_and(|properties| properties.services.contains(&service))
            {
                found.insert(device.id());
            }
        }
        found
    })
    .await
    .map_err(|_| "スキャンを確認できません")?;
    if matches.is_empty() && !property_matches.is_empty() {
        record_connection_timing(
            app,
            shared,
            "scan_properties_match",
            attempt_started.elapsed(),
        );
    }
    matches.extend(property_matches);
    if matches.is_empty() {
        if !seen_this_scan.is_empty() {
            record_connection_timing(
                app,
                shared,
                "scan_other_devices_seen",
                attempt_started.elapsed(),
            );
        }
        record_connection_timing(app, shared, "scan_no_match", attempt_started.elapsed());
        return Err("iPhoneを検出できません");
    }
    record_connection_timing(
        app,
        shared,
        if matches.len() > 1 {
            "scan_multiple"
        } else {
            "scan_selected"
        },
        attempt_started.elapsed(),
    );
    let mut advertisers = Vec::with_capacity(matches.len());
    for id in matches {
        if let Ok(device) = adapter.peripheral(&id).await {
            let rssi = device
                .properties()
                .await
                .ok()
                .flatten()
                .and_then(|properties| properties.rssi);
            advertisers.push(Advertiser {
                id: id.to_string(),
                rssi,
                device,
            });
        }
    }
    if advertisers.is_empty() {
        return Err("iPhoneを検出できません");
    }
    Ok(Some(advertisers))
}

pub(crate) const CLEANUP_INCOMPLETE: &str =
    "接続の終了を確認できません。アプリを再起動してください";

pub(crate) async fn cleanup_link(
    device: &btleplug::platform::Peripheral,
) -> Result<(), &'static str> {
    let _ = tokio::time::timeout(Duration::from_secs(5), device.disconnect()).await;
    if tokio::time::timeout(Duration::from_secs(2), device.is_connected())
        .await
        .unwrap_or(Ok(true))
        .unwrap_or(true)
    {
        return Err(CLEANUP_INCOMPLETE);
    }
    Ok(())
}

pub(crate) fn find_characteristic(
    device: &btleplug::platform::Peripheral,
    id: Uuid,
    missing: &'static str,
) -> Result<btleplug::api::Characteristic, &'static str> {
    device
        .characteristics()
        .into_iter()
        .find(|c| c.uuid == id)
        .ok_or(missing)
}

/// Lists advertising PocketKeys iPhones for explicit selection.
pub(crate) async fn scan_all(
    shared: &Shared,
    adapter: &Adapter,
) -> Result<Vec<Candidate>, &'static str> {
    let service = Uuid::parse_str(SERVICE_UUID).map_err(|_| "設定エラー")?;
    adapter
        .start_scan(ScanFilter::default())
        .await
        .map_err(|_| "スキャンできません")?;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(6);
    loop {
        tokio::select! {
            _ = tokio::time::sleep_until(deadline) => break,
            _ = shared.wake.notified() => {
                if shared.quitting.load(Ordering::SeqCst) || shared.pairing.lock().expect("pairing lock").is_none() {
                    break;
                }
            }
        }
    }
    let devices = adapter.peripherals().await;
    let _ = adapter.stop_scan().await;
    let mut found = Vec::new();
    for device in devices.map_err(|_| "スキャンできません")? {
        if let Ok(Some(properties)) = device.properties().await {
            if properties.services.contains(&service) {
                found.push(Candidate {
                    id: device.id().to_string(),
                    name: properties.local_name.unwrap_or_else(|| "名前なし".into()),
                    rssi: properties.rssi,
                });
            }
        }
    }
    found.sort_by_key(|c| std::cmp::Reverse(c.rssi));
    Ok(found)
}

pub(crate) async fn get_adapter(cache: &mut Option<Adapter>) -> Result<Adapter, &'static str> {
    // CoreBluetooth peripheral handles belong to one adapter; reuse it on macOS.
    if cfg!(target_os = "macos") {
        if let Some(adapter) = cache.as_ref() {
            return Ok(adapter.clone());
        }
    }
    let adapter = make_adapter().await?;
    if cfg!(target_os = "macos") {
        *cache = Some(adapter.clone());
    }
    Ok(adapter)
}
