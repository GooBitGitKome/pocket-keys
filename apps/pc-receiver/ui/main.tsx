import React, { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import "./style.css";

type Connection = "connected" | "reconnecting" | "disconnected";
type ConnectionTiming = { phase: string; elapsedMs: number };
type InputTiming = { messageId: string | null; frameAssemblyMs: number | null; processingMs: number; dispatchMs: number | null; inputMs: number | null; statusMs: number; ackWriteMs: number };
type MacPermissions = { accessibility: boolean; bluetooth: "allowed" | "notDetermined" | "denied" | "restricted" | "unknown" };
type Snapshot = {
  revision: number;
  state: Connection;
  detail: string;
  lastConnectionError: string | null;
  autoReconnect: boolean;
  inputReady: boolean;
  autostart: boolean;
  peerPinned: boolean;
  canPinPeer: boolean;
  connectionTimings: ConnectionTiming[];
  inputTimings: InputTiming[];
};
const initial: Snapshot = { revision: 0, state: "disconnected", detail: "準備中", lastConnectionError: null, autoReconnect: true, inputReady: false, autostart: false, peerPinned: false, canPinPeer: false, connectionTimings: [], inputTimings: [] };

const isMac = navigator.platform.startsWith("Mac");

function App() {
  const [status, setStatus] = useState<Snapshot>(initial);
  const [busy, setBusy] = useState(false);
  const [settings, setSettings] = useState(false);
  const [error, setError] = useState("");
  const [macPermissions, setMacPermissions] = useState<MacPermissions | null>(null);
  const [updateVersion, setUpdateVersion] = useState<string | null>(null);
  const [updateStatus, setUpdateStatus] = useState("");
  const [updateBusy, setUpdateBusy] = useState(false);
  async function checkUpdate(installVersion: string | null = null, silent = false) {
    setUpdateBusy(true);
    setUpdateStatus("");
    try {
      const version = await invoke<string | null>("receiver_update", { installVersion });
      setUpdateVersion(version);
      setUpdateStatus(version ? `バージョン ${version} を利用できます` : silent ? "" : "最新版です");
    } catch (cause) {
      setUpdateVersion(null);
      setUpdateStatus(silent ? "" : String(cause));
    } finally { setUpdateBusy(false); }
  }
  useEffect(() => {
    if (isMac) void checkUpdate(null, true);
  }, []);
  const update = (next: Snapshot) => setStatus(previous => next.revision >= previous.revision ? next : previous);
  async function refreshPermissions() {
    try { setMacPermissions(await invoke<MacPermissions | null>("get_mac_permissions")); }
    catch (cause) { setError(String(cause)); }
  }
  useEffect(() => {
    let disposed = false;
    let unlisten: (() => void) | undefined;
    listen<Snapshot>("receiver-status", event => { if (!disposed) update(event.payload); }).then(stop => { if (disposed) stop(); else unlisten = stop; });
    invoke<Snapshot>("get_status").then(next => { if (!disposed) update(next); });
    void refreshPermissions();
    window.addEventListener("focus", refreshPermissions);
    return () => { disposed = true; unlisten?.(); window.removeEventListener("focus", refreshPermissions); };
  }, []);
  async function permissionAction(name: string, args?: Record<string, unknown>) {
    if (busy) return;
    setBusy(true);
    setError("");
    try {
      if (name === "request_mac_accessibility_permission") {
        setMacPermissions(await invoke<MacPermissions | null>(name));
      } else {
        await invoke(name, args);
      }
    } catch (cause) { setError(String(cause)); }
    finally { setBusy(false); }
  }
  async function action(name: string, args?: Record<string, unknown>) {
    if (busy) return;
    setBusy(true);
    setError("");
    try { update(await invoke<Snapshot>(name, args)); }
    catch (cause) { setError(String(cause)); }
    finally { setBusy(false); }
  }
  const label = status.state === "connected" ? "接続中" : status.state === "reconnecting" ? "再接続中" : "未接続";
  const icon = status.state === "connected" ? "✓" : status.state === "reconnecting" ? "↻" : "○";
  const needsMacPermissions = macPermissions !== null && (!macPermissions.accessibility || macPermissions.bluetooth !== "allowed");
  const bluetoothLabel = macPermissions?.bluetooth === "allowed" ? "許可済み" : macPermissions?.bluetooth === "notDetermined" ? "確認待ち" : macPermissions?.bluetooth === "denied" ? "許可されていません" : macPermissions?.bluetooth === "restricted" ? "このMacで制限されています" : "状態を確認できません";
  return <main>
    <header><h1>PocketKeys</h1><p>PC Receiver</p></header>
    {isMac && updateVersion && <section aria-label="アップデート">
      <p role="status">新版 {updateVersion} を利用できます</p>
      <button className="update-check" disabled={updateBusy} onClick={() => void checkUpdate(updateVersion)}>更新して再起動</button>
    </section>}
    {isMac && !updateVersion && updateStatus && <p role="status">{updateStatus}</p>}
    {needsMacPermissions && <section className="permission-setup" aria-label="Macのアクセス設定">
      <h2>Macのアクセスを設定</h2>
      <p>iPhoneからの操作を受け取るには、次の2つを確認してください。</p>
      <div className="permission-card">
        <h3>アクセシビリティ：{macPermissions.accessibility ? "許可済み" : "許可が必要"}</h3>
        {!macPermissions.accessibility && <>
          <p>PCの入力先へ文字やキーを送るために必要です。システム設定 → プライバシーとセキュリティ → アクセシビリティでPocketKeysを許可してください。</p>
          <button disabled={busy} onClick={() => permissionAction("request_mac_accessibility_permission")}>許可を求める</button>
          <button className="permission-secondary" disabled={busy} onClick={() => permissionAction("open_mac_permission_settings", { kind: "accessibility" })}>システム設定を開く</button>
        </>}
      </div>
      <div className="permission-card">
        <h3>Bluetooth：{bluetoothLabel}</h3>
        {macPermissions.bluetooth !== "allowed" && <>
          <p>{macPermissions.bluetooth === "notDetermined" ? "接続を始めるとmacOSが利用を確認します。" : "システム設定 → プライバシーとセキュリティ → BluetoothでPocketKeysを確認してください。"}</p>
          <button className="permission-secondary" disabled={busy} onClick={() => permissionAction("open_mac_permission_settings", { kind: "bluetooth" })}>システム設定を開く</button>
        </>}
      </div>
      <button className="permission-secondary" disabled={busy} onClick={refreshPermissions}>許可状態を再確認</button>
    </section>}
    <section className="status" aria-live="polite"><div className="state"><span aria-hidden="true">{icon}</span> {label}</div>
      <p>{status.detail}</p>
      {status.lastConnectionError && status.state !== "connected" && <p>直前の接続エラー：{status.lastConnectionError}</p>}
      {!status.inputReady && status.state === "connected" && macPermissions === null && <p>PCへの入力権限を確認してください</p>}</section>
    {error && <p className="error" role="alert">{error}</p>}
    <div className="actions">
      <button disabled={busy || status.state === "connected" || !status.autoReconnect} onClick={() => action("reconnect_now")}>今すぐ再接続</button>
      <button onClick={() => invoke("hide_menu")}>閉じる</button>
    </div>
    <button className="secondary" aria-expanded={settings} onClick={() => { invoke("cancel_auto_hide"); setSettings(v => !v); }}>補助操作</button>
    {settings && <section className="settings">
      {isMac && <button disabled={updateBusy} onClick={() => void checkUpdate()}>{updateBusy ? "確認中…" : "アップデートを確認"}</button>}
      <button onClick={() => action("set_auto_reconnect", { enabled: !status.autoReconnect })}>{status.autoReconnect ? "自動再接続を一時停止" : "自動再接続を再開"}</button>
      <button onClick={() => invoke("request_quit")}>アプリを終了</button>
      <button disabled={busy} onClick={() => action("set_autostart", { enabled: !status.autostart })}>{status.autostart ? "ログイン時の自動起動を解除" : "ログイン時の自動起動を有効にする"}</button>
      <button disabled={busy || (!status.peerPinned && !status.canPinPeer)} onClick={() => action("set_peer_pin", { enabled: !status.peerPinned })}>{status.peerPinned ? "接続端末の固定を解除" : "接続中の端末を固定"}</button>
      {status.connectionTimings.length > 0 && <details>
        <summary>直近の接続段階</summary>
        <ol>{status.connectionTimings.map((timing, index) =>
          <li key={index}>{timing.phase}: {timing.elapsedMs} ms</li>)}</ol>
      </details>}
      {status.inputTimings.length > 0 && <details>
        <summary>直近の入力処理時間（最大12件）</summary>
        <ol>{status.inputTimings.map((timing, index) =>
          <li key={index}>ID {timing.messageId ?? "—"} / フレーム組立 {timing.frameAssemblyMs ?? "—"} ms / 処理 {timing.processingMs} ms / 主スレッド待機 {timing.dispatchMs ?? "—"} ms / 入力 {timing.inputMs ?? "—"} ms / 状態更新 {timing.statusMs} ms / ACK書込 {timing.ackWriteMs} ms</li>)}</ol>
      </details>}
    </section>}
  </main>;
}

createRoot(document.getElementById("root")!).render(<React.StrictMode><App /></React.StrictMode>);
