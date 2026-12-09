# Design

## Context

The Receiver currently scans and connects automatically, subscribes to TX and sends an unauthenticated hello. The iPhone accepts that hello as ready. Identifier pins are not cryptographic credentials. The experimental branch requires encrypted GATT access, but a pairing prompt was not observed; the connection's security properties remain unverified.

## Goals / Non-Goals

**Goals:** Authenticate a single peer on both sides, explicitly confirm initial registration, preserve automatic reconnection only after registration, and protect the session's data and operations on iOS, macOS and Windows.

**Non-Goals:** Multiple registered peers, cloud accounts, silent legacy fallback, or claiming that an OS pairing prompt alone proves peer identity.

## Decisions

- Unregistered devices wait for explicit registration; selection and confirmation happen on both screens. Derive a short comparison value from the actual authenticated handshake transcript, with bounded attempts and expiration. Reject mismatches and cancellation.
- Store peer credentials only after both approvals and authenticated key confirmation. Specify crash-safe and asymmetric completion recovery during protocol selection; never promote an incomplete registration to trusted.
- Each reconnect authenticates the stored peer using fresh handshake state. Protect subsequent messages against modification, injection, replay and downgrade, with unique nonces and authenticated session context. No application input or ready state precedes authentication. Include ACKs, capabilities and pointer traffic in the protected session.
- Evaluate reviewed, interoperable protocols and implementations rather than inventing cryptography. Rust snow and a shared Rust core for iOS via FFI are candidates only; Swift Noise identifies itself as proof of concept and is not approved. Establish transcript-bound confirmation and threat model through security review before implementation.
- Use Keychain on Apple platforms and evaluate user-scoped Windows DPAPI for private credentials; do not use machine-wide DPAPI. Exclude credentials from configuration backup, logs and diagnostics. Storage failure is fail-closed.
- Retain existing BLE transport where viable. Validate encryption, MTU fragmentation, lost/out-of-order traffic, timeout and reconnection on physical Windows and macOS. No assumption that an OS pairing dialog appears.
- Break legacy unauthenticated compatibility: update both sides, require registration, never convert existing identifier pins into trusted credentials. Preserve unrelated data. Establish protocol versioning and downgrade protection before implementation.
- Revocation immediately disables the local session; unilateral revocation produces an authentication failure at the other peer and explicit recovery, never automatic re-pairing.

## Threat model and review draft

- Assets: iPhone input text and commands, PC input authority, peer credentials, and the integrity of acknowledgments and session state.
- Attacker: a nearby device can advertise the same service, connect, relay, inject, modify, delay, drop and replay BLE traffic, attempt repeated registrations, and force disconnects. It can observe advertisements and interfere with registration. A compromised endpoint, malicious software running as the same OS user, physical access to unlocked devices, and denial of radio service are outside pairing's protection.
- Trust boundaries: advertisements, BLE identifiers and OS connection state are untrusted. Neither a successful GATT write nor an encryption flag proves the intended peer. Human comparison on the two actual device screens is the initial out-of-band trust decision; failure to compare correctly defeats this protection.
- Review candidate: compare a uniformly derived short authentication string bound to the complete handshake transcript, role identities, protocol version and both peer public keys. No application data or persistent trust before both approvals and key confirmation. The exact construction must be specified and independently reviewed with the chosen protocol; a generic transcript hash alone is not an approved protocol.
- Proposed review parameters, not security claims: at least 20 bits of comparison entropy, an absolute 120-second registration window and at most three failed comparisons before requiring a new explicit registration. For independent uniformly distributed guesses, three attempts have an idealized success probability at most 3/2^20; concurrent sessions, restarts, attacker-controlled transcripts, user errors and rate-limit bypass must be addressed separately. A restart must not silently reset an active lockout into unlimited attempts. Validate accessibility and usability before selecting final values.
- Registration must use provisional credentials and an explicit mutually authenticated commit. A crash or lost final acknowledgment can leave only one side committed: on restart, neither side may infer that the other committed or silently trust a replacement. Require an authenticated recovery exchange tied to the same provisional transaction, or explicit removal and fresh bilateral registration; specify exact transitions and expiry before implementation.
- All protected traffic, including ACKs and unacknowledged pointer updates, needs session-specific authenticated encryption and replay handling. Define ordering, loss, nonce allocation, retransmission and rekey behavior before choosing integration with existing queues. Do not infer security from application message IDs or BLE link encryption.
- Review gates: independent security review of protocol composition, comparison binding, confirmation and crash recovery; test downgrade, active MITM, concurrent/restarted attempts, modified/replayed ciphertext and storage failure. Record reviewer, version and findings; a draft is not review approval.

## Protocol candidate findings

- [Snow](https://github.com/mcginty/snow) implements Noise revision 34 and offers MIT or Apache-2.0 licensing; its maintainers link a 2024 audit. That audit is not approval of this application's pairing, FFI, transport or selected dependencies. Exact release and advisories remain to be reviewed.
- The [2024 Snow assessment](https://github.com/trailofbits/publications/blob/bf5f47b1b4a53560e36b81655142329751230883/reviews/2024-03-agilebits-snow-securityreview.pdf) reviewed commit `009411d2035a77ece57b0a6873169de7693a0aa0`, not an arbitrarily selected current release. Its March 2024 fix review reported eight of ten findings resolved; pre-message ephemeral key handling and ephemeral key zeroization remained unresolved at that time. Current status and applicability to the selected version and handshake are unknown and must be checked; cryptographic dependencies were not comprehensively assessed.
- On 2026-12-09, upstream [GHSA-5396-6p4r-5hxg](https://github.com/mcginty/snow/security/advisories/GHSA-5396-6p4r-5hxg) lists Snow 0.9.0–0.10.0 as affected by malformed key length handling and 0.10.3 as patched. Validate received and stored key lengths independently and test fail-closed behavior if evaluating Snow; this advisory does not select or approve the dependency.
- Upstream [issue 203](https://github.com/mcginty/snow/issues/203) remains open and reports session-key zeroization gaps in 0.9.6 and 0.10.0; its comments report the issue in 0.10.1. Applicability to 0.10.3 and all resolver configurations is unverified. Assess the chosen version's actual key lifetime and cleanup before approval.
- Windows [DPAPI](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata) user-scoped protection normally binds decryption to user credentials and the same machine, with exceptions including roaming profiles. It does not protect against all processes running as that same user. Its prompt-based flow is deprecated, with removal documented for April 2027; evaluate the noninteractive path.
- On 2026-12-09, a temporary macOS Swift `Security` probe successfully added, retrieved, deleted and confirmed absence of a synthetic generic-password Keychain item with a random service identifier. This establishes only basic access from the local Swift process, not iOS behavior, a signed app's access group, device lock behavior, reinstall, failure handling or Windows DPAPI. The item was deleted by the probe.
- On 2026-12-09, the Mac native probe found one matching iPhone advertisement, connected, discovered characteristics, subscribed successfully to TX, and disconnected. The user reported no pairing screen on either device during the test. The probe sent no hello, text or PC input. The iPhone build was configured to require encryption for TX subscription; the probe cannot independently observe link encryption, bonding or authentication method. Existing pairing state was not removed and cannot be assumed absent.
- [Noise revision 34](https://noiseprotocol.org/noise.html) limits each message to 65,535 bytes including authentication overhead. Existing protocol 2 permits a 262,144-byte reassembled message. A Noise-based design must define authenticated segmentation, bounded reassembly and failure semantics without silently lowering the existing message limit.
- Noise's post-handshake hash supports channel binding, but the specification does not by itself define this application's short-code verification, user approval, or crash-safe registration. A complete construction still needs independent review before selection.
- The initial `rustup` invocation failed with `Bad CPU type in executable` via the x86_64 `~/.cargo/bin/rustup`. The Homebrew Rust compiler is separately available; its sysroot has neither the iOS arm64 nor Windows MSVC target libraries installed. `/opt/homebrew/bin/rustup target list --installed` reports only x86_64-apple-darwin. Target names in `rustc --print target-list` do not establish installed libraries or build success. No toolchain installation or Windows build was attempted.

## Risks / Trade-offs

- A comparison code requires accessible presentation and correct user comparison; choose its length, attempt limits and expiry based on a documented attack model and review.
- FFI and platform key storage add build and operational complexity; Windows and iOS compatibility are not established.
- Disconnects or crashes during approval and storage can leave asymmetric state. Recovery must be tested without insecure fallback.
- BLE encryption requirements may affect compatibility and OS prompting differently; validate rather than assume.
- A compromised endpoint or malicious software running as the same user is outside what peer pairing alone can prevent.
