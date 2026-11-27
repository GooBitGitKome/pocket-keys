use std::{collections::HashSet, env, time::{Duration, Instant}};

use btleplug::{
    api::{Central, CentralEvent, Manager as _, Peripheral as _, ScanFilter},
    platform::{Adapter, Manager, Peripheral},
};
use futures::StreamExt;
use pocket_keys_receiver_core::{RX_UUID, SERVICE_UUID, STATUS_UUID, TX_UUID};
use uuid::Uuid;

struct Options {
    scan: Duration,
    connect: Duration,
    pause: Duration,
    attempts: usize,
    peer: Option<String>,
}

fn options() -> Result<Options, &'static str> {
    let mut result = Options {
        scan: Duration::from_secs(5),
        connect: Duration::from_secs(15),
        pause: Duration::from_secs(2),
        attempts: 1,
        peer: None,
    };
    let mut args = env::args().skip(1);
    while let Some(flag) = args.next() {
        let value = args.next().ok_or("missing option value")?;
        match flag.as_str() {
            "--scan-seconds" => result.scan = Duration::from_secs_f64(value.parse().map_err(|_| "invalid scan duration")?),
            "--connect-seconds" => result.connect = Duration::from_secs_f64(value.parse().map_err(|_| "invalid connect duration")?),
            "--pause-seconds" => result.pause = Duration::from_secs_f64(value.parse().map_err(|_| "invalid pause duration")?),
            "--attempts" => result.attempts = value.parse().map_err(|_| "invalid attempt count")?,
            "--peer" => result.peer = Some(value),
            _ => return Err("unknown option"),
        }
    }
    if result.scan.is_zero() || result.connect.is_zero() || result.attempts == 0 {
        return Err("scan/connect durations and attempt count must be positive");
    }
    Ok(result)
}

fn phase(name: &str, started: Instant) {
    println!("{name}: {} ms", started.elapsed().as_millis());
}

async fn scan(adapter: &Adapter, options: &Options, started: Instant) -> Result<Peripheral, &'static str> {
    let service = Uuid::parse_str(SERVICE_UUID).map_err(|_| "invalid service UUID")?;
    let mut events = adapter.events().await.map_err(|_| "scan event stream error")?;
    phase("scan_start", started);
    adapter.start_scan(ScanFilter::default()).await.map_err(|_| "scan start error")?;
    let deadline = tokio::time::Instant::now() + options.scan;
    let mut candidates = HashSet::new();
    loop {
        match tokio::time::timeout_at(deadline, events.next()).await {
            Ok(Some(CentralEvent::ServicesAdvertisement { id, services }))
                if services.contains(&service) => { candidates.insert(id); },
            Ok(Some(_)) => {},
            Ok(None) | Err(_) => break,
        }
    }
    let _ = adapter.stop_scan().await;
    let mut candidates: Vec<_> = candidates.into_iter().collect();
    candidates.sort_by_key(|id| id.to_string());
    println!("scan_finished: {} ms candidates={}", started.elapsed().as_millis(), candidates.len());
    for id in &candidates {
        let name = match adapter.peripheral(id).await {
            Ok(device) => device.properties().await.ok().flatten()
                .and_then(|properties| properties.advertisement_name.or(properties.local_name))
                .unwrap_or_else(|| "(no name)".to_string()),
            Err(_) => "(name unavailable)".to_string(),
        };
        println!("candidate: id={} name={:?}", id, name);
    }
    if candidates.is_empty() { return Err("scan_no_match"); }
    if let Some(peer) = &options.peer {
        candidates.retain(|id| id.to_string().eq_ignore_ascii_case(peer));
        if candidates.is_empty() { return Err("peer_not_found"); }
    }
    if candidates.len() != 1 { return Err("scan_ambiguous"); }
    let id = candidates.pop().expect("one candidate");
    phase("scan_selected", started);
    adapter.peripheral(&id).await.map_err(|_| "peripheral lookup error")
}

async fn cleanup(device: &Peripheral, started: Instant) -> bool {
    match tokio::time::timeout(Duration::from_secs(5), device.disconnect()).await {
        Ok(Ok(())) => phase("disconnect_ready", started),
        _ => phase("disconnect_error", started),
    }
    match tokio::time::timeout(Duration::from_secs(2), device.is_connected()).await {
        Ok(Ok(false)) => true,
        Ok(Ok(true)) => { phase("link_up_after_cleanup", started); false },
        _ => { phase("link_state_unknown", started); false },
    }
}

async fn attempt(adapter: &Adapter, options: &Options) -> (bool, bool) {
    let started = Instant::now();
    let device = match scan(adapter, options, started).await {
        Ok(device) => device,
        Err(stage) => { phase(stage, started); return (false, true); }
    };
    phase("connect_start", started);
    let deadline = tokio::time::Instant::now() + options.connect;
    let outcome = tokio::time::timeout_at(deadline, device.connect()).await;
    let mut success = false;
    match outcome {
        Ok(Ok(())) => {
            phase("connect_ready", started);
            match tokio::time::timeout_at(deadline, device.discover_services()).await {
                Ok(Ok(())) => {
                    let expected: HashSet<_> = [TX_UUID, RX_UUID, STATUS_UUID]
                        .into_iter().filter_map(|id| Uuid::parse_str(id).ok()).collect();
                    let service = Uuid::parse_str(SERVICE_UUID).expect("valid service UUID");
                    let found = device.services();
                    let actual: HashSet<_> = device.characteristics().into_iter().map(|c| c.uuid).collect();
                    success = found.iter().any(|item| item.uuid == service) && expected.is_subset(&actual);
                    phase(if success { "services_ready" } else { "required_gatt_missing" }, started);
                }
                Ok(Err(_)) => phase("services_error", started),
                Err(_) => phase("services_timeout", started),
            }
        }
        Ok(Err(_)) => phase("connect_error", started),
        Err(_) => {
            phase("connect_timeout", started);
            match tokio::time::timeout(Duration::from_secs(1), device.is_connected()).await {
                Ok(Ok(true)) => phase("link_up_after_timeout", started),
                Ok(Ok(false)) => phase("link_down_after_timeout", started),
                _ => phase("link_state_unknown", started),
            }
        }
    }
    let clean = cleanup(&device, started).await;
    (success, clean)
}

#[tokio::main]
async fn main() {
    let options = match options() {
        Ok(value) => value,
        Err(error) => { eprintln!("argument_error: {error}"); std::process::exit(2); }
    };
    let manager = match Manager::new().await {
        Ok(value) => value,
        Err(_) => { eprintln!("adapter_error"); std::process::exit(1); }
    };
    let adapter = match manager.adapters().await.ok().and_then(|items| items.into_iter().next()) {
        Some(value) => value,
        None => { eprintln!("adapter_missing"); std::process::exit(1); }
    };
    let mut all_passed = true;
    for index in 0..options.attempts {
        println!("attempt: {}", index + 1);
        let (passed, clean) = attempt(&adapter, &options).await;
        all_passed &= passed;
        if !clean { std::process::exit(1); }
        if index + 1 < options.attempts { tokio::time::sleep(options.pause).await; }
    }
    if !all_passed { std::process::exit(1); }
}
