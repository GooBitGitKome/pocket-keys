# Contributing

Contributions from people and AI assisted tools use the same quality bar. Source code, tests, repository documentation, and reviewed issues/pull requests are the project record.

Follow the [development lifecycle](docs/development-lifecycle.md) for Issues, requirements, design, implementation, review, and acceptance verification.

## Before opening work

- Search existing source, tests, and docs. File a bug report or feature request when a user-visible change needs discussion.
- Use docs/specification.md for the current checkout; do not infer requirements from retired design notes in repository history. Raise contradictions explicitly.
- Keep changes focused. Avoid including unrelated pre-existing work in the same pull request.

## Branches and commits

Use descriptive branches such as feature/clipboard-copy, fix/ime-focus, docs/setup-guide, or refactor/receiver-state.

Conventional Commit style is recommended:

    feat: add receiver clipboard copy
    fix: preserve iOS keyboard focus during composition
    docs: describe local setup
    test: cover protocol capability negotiation
    refactor: simplify receiver lifecycle
    chore: update dependencies

Do not commit secrets, local build outputs, event logs, or personal data.

## Code and tests

- Keep Swift and Rust protocol behavior aligned. Update `tests/fixtures/protocol.json` and both implementations when changing wire data.
- Add or update tests for changed behavior. Run the Rust core/desktop tests and UI build from `docs/development.md`; run `swift test` for Core changes. For iOS UI/BLE changes, also build with Xcode and perform device checks when hardware is available.
- Report the exact commands and outcomes. Identify platform checks that were not run.
- CI checks are defined in `.github/workflows/ci.yml`. No project-wide linter, formatter, or coverage gate is configured. Follow the existing local style; do not claim tools ran when they did not.

## Documentation and compatibility

- Update docs/specification.md for behavior changes; update user/developer guides where applicable.
- Add user-visible changes to root CHANGELOG.md under Unreleased. Do not rewrite historical version documents to make them match current behavior.
- Document migrations, protocol compatibility, privacy effects, and known limitations.
- Keep app, specification, protocol, and build versions distinct. Follow docs/versioning.md.

## Pull requests and review

Use .github/PULL_REQUEST_TEMPLATE.md. Include summary, reason, relevant issue, changed behavior, tests, compatibility, and documentation status. A human reviewer should inspect code, tests, data migration, logs/privacy impact, and platform-specific behavior before merge. The repository currently has no configured branch protection or merge rule; maintainers must decide those requirements.

AI assistance disclosure is optional in the PR unless required by an external policy or requested by the reviewer. Regardless of disclosure, the contributor is responsible for verifying generated code and claims. See AI_USAGE.md.
