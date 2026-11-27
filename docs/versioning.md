# Versioning Policy

The project uses 0.x.y application versions until the formal 1.0.0 release. The v0.1.0 tag is the starting point for this version sequence while the prototype remains in progress; earlier application version numbers were experimental. A tag alone does not imply a published distribution.

- Before 1.0.0, increase the minor number for a meaningful feature addition or an incompatible change, and the patch number for backward-compatible fixes or maintenance. Document compatibility and migration effects explicitly.
- Reserve 1.0.0 for the formal release after the owner approves its quality and readiness.
- After 1.0.0, use Semantic Versioning: major for incompatible changes, minor for backward-compatible functionality, and patch for backward-compatible fixes or maintenance.

## Version fields

| Field | Meaning | Current source declaration |
|---|---|---|
| Application version | Sender and Receiver product version | 0.1.0 |
| Specification version | Documented behavior revision, separate from SemVer | 2.7 |
| BLE protocol version | Wire compatibility integer | 2 |
| iOS build | Monotonically increasing iOS build identifier | 7 |

## Authoritative files

| Value | Runtime authority | Required mirrors or related declarations |
|---|---|---|
| PC application version | `apps/pc-receiver/src-tauri/tauri.conf.json` | Both Cargo package versions and `apps/pc-receiver/package.json` / `package-lock.json`; the desktop hello uses its Cargo package version |
| iOS application version | Xcode `MARKETING_VERSION` in `apps/ios/pocket-keys.xcodeproj/project.pbxproj` | Matches the PC product version for a coordinated release |
| Specification version | `VersionInfo.specificationVersion` in iOS Core | PC hello declaration and `docs/specification.md` |
| Protocol version | `VersionInfo.protocolVersion` in iOS Core | PC hello declaration and `docs/protocol-v2.md` |
| iOS build | Xcode `CURRENT_PROJECT_VERSION` | No PC counterpart |

Run `npm run check:versions --prefix apps/pc-receiver` to check current declarations. The old Python version module and root Python package metadata are no longer product authorities.

## Updating a version

1. Ordinary development keeps current version fields and records user-visible changes under **Unreleased** in root `CHANGELOG.md`.
2. Before a reviewed release, choose the SemVer increment. Update Tauri config, both Cargo manifests/lockfiles, the UI package/lockfile, and iOS marketing version together; increment the iOS build for that iOS release.
3. Change specification version only when the documented revision advances. Change protocol version only when wire compatibility policy requires it.
4. Run the version check and relevant tests/builds. Move Unreleased notes to a dated heading only after release approval.
5. For a release, after review and approval create an annotated `vMAJOR.MINOR.PATCH` tag. Publication requires separate authorization and an approved channel.

Application, specification, protocol, and iOS build versions have distinct purposes. A source version adjustment alone is not a release.

## Historical research formats

The iOS application retains historical Experiment Mode records. The Rust Receiver does not provide PC study/evaluation capabilities or migrate the old Python PC study database.
