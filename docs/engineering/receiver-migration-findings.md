# Receiver Migration: Retained Engineering Findings

This summarizes maintenance-relevant findings from the retired Python-to-Rust design archive. It is a dated investigation summary, not a current setup guide. For authoritative behavior, use the [current specification](../specification.md), [architecture](../architecture.md), [Protocol 2 reference](../protocol-v2.md), and source/tests.

## Compatibility boundary

- The iPhone is the BLE Peripheral and the PC Receiver is the Central. The service/characteristic UUIDs, V2 chunk header, ACK contract, and retry limits remain in the [Protocol 2 reference](../protocol-v2.md). The shared synthetic fixture is `tests/fixtures/protocol.json`.
- The current Rust Receiver supports ordinary text, commands, key combinations, and capability-gated pointer operations. It rejects former PC study operations; retained iOS study records are not imported or deleted. This is a deliberate support boundary, not evidence that old study data is disposable.
- Result deduplication is bounded and process-local. An ACK means the Receiver's input action completed, not that the target application saved the text. After an uncertain send, inspect the target before retrying.

## Risks and verification gaps

- A service UUID match and optional peer pin are not cryptographic application authentication. The [dated risk review](incident-and-cwe-review-2026-10-30.md) records this as a candidate issue, without asserting observed exploitation.
- Clipboard paste temporarily exposes sent text to the OS clipboard. Conditional restoration reduces overwrites but does not guarantee atomicity against other applications.
- The [integration incident](incident-2026-10-29-receiver-integration.md) records a macOS AppKit thread constraint and Windows clipboard-format failures investigated during migration. Those tests do not establish current native Windows or full physical BLE regression coverage.
- Compile and unit tests do not replace physical iPhone–PC BLE, input, IME, accessibility, permission, and long-running power checks. Track current gaps in the [roadmap](../roadmap.md).
