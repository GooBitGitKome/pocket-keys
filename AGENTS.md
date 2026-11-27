# Agent Instructions

Before modifying this repository:

1. Read README.md.
2. Read docs/specification.md.
3. Read docs/architecture.md.
4. Read CONTRIBUTING.md.
5. Check CHANGELOG.md.
6. Inspect relevant source code.
7. Inspect relevant tests.

Do not assume undocumented behavior or invent requirements. If intent is unclear, preserve existing behavior or report the ambiguity while continuing independent work.

Before changing code, identify affected modules, tests, documentation, compatibility, and data migration behavior. After changing code, run relevant tests/builds where possible, review the diff, verify existing behavior, and update user-facing docs and Unreleased changelog for observable changes. Report failures and unrun checks accurately.

Never commit API keys, passwords, tokens, private keys, credentials, event logs, or user data. Do not expose secrets in logs or reports. Do not silently change public behavior, drop compatibility, or fabricate test results.

AI agents must distinguish **FACT** (verified), **INFERENCE** (not guaranteed by direct evidence), **PROPOSAL** (not approved), and **UNKNOWN** (insufficient evidence) when reporting uncertain project information. Repository files are the source of truth, not prior conversations.

Follow CONTRIBUTING.md, AI_USAGE.md, and docs/versioning.md. Make no release, external communication, merge, or publication unless specifically authorized.


## iOS Simulator and Xcode Policy

- NEVER download, install, update, or delete iOS Simulator runtimes without explicit user approval.
- NEVER execute `xcodebuild -downloadPlatform`, `xcrun simctl runtime add`, or similar installation commands without approval.
- NEVER automatically create or boot iOS simulators for testing.
- Prefer static analysis, unit tests, mocks, and compilation checks.
- Before any simulator-dependent operation, explain:
  1. Why a simulator is required.
  2. Whether an installed runtime can be reused.
  3. Expected disk usage.
  4. The exact commands to be executed.
- If no suitable runtime is installed, stop and request permission.
- Do not treat a user request to "test the app" as permission to install simulator runtimes.
