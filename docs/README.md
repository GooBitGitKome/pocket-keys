# Documentation Guide

Start with the current guides. Dated engineering investigations are kept separately as evidence; they are not setup instructions for the current Rust Receiver. Superseded Python and versioned design documents have been removed from this tree after current protocol and maintenance findings were extracted.

## Reading order

The [root README documentation section](../README.md#documentation--文書案内) groups guides by purpose. Use it to find setup, current behavior, development, and release information. For contribution rules, see [CONTRIBUTING.md](../CONTRIBUTING.md), [AGENTS.md](../AGENTS.md), and [AI_USAGE.md](../AI_USAGE.md).

## Version and release status

Version numbers have separate meanings and source locations. The [versioning policy](versioning.md) is the single reference for the current values and their authoritative files. The v0.1.0 tag identifies the prototype baseline; no published release is verified. The root [CHANGELOG](../CHANGELOG.md) records current work under **Unreleased**; it does not imply a release.

## Development records

- [Development guidelines manual](development-guidelines.md): reusable principles for versioning, the lifecycle, human/AI roles, and records.
- [Development lifecycle](development-lifecycle.md): issue, requirements, design, implementation, review, release, and acceptance verification.
- [Requirements](requirements/README.md) and [design](design/README.md): where to record change-specific work. The PC installer [requirements](requirements/pc-receiver-distribution.md) and [design](design/pc-receiver-distribution.md) track work toward distribution.
- [ADR](adr/README.md): important technical decisions and their alternatives.
- `openspec/changes/`: existing change proposals and their requirements and design. Link to the existing record rather than duplicating it.

## Engineering investigations

These records are dated evidence, not current behavior guarantees:

- [Engineering investigations](engineering/README.md): retained migration findings, Receiver incidents, and risk review. Verify findings against current source before acting.
- [Repository documentation prompt](ai/repository-documentation-prompt.md): prior maintenance instructions, not an application specification.

Earlier versioned specifications and study procedures are available from repository history if a past decision must be investigated. They are not part of the current documentation set.

## How to record changes

1. For an observable behavior change, update `specification.md` and the relevant user or developer guide.
2. Add the change to the root `CHANGELOG.md` under **Unreleased**. Keep test results and unverified checks accurate.
3. Update version fields only according to [versioning.md](versioning.md). Ordinary commits do not each need a new application version or historical specification snapshot.
4. Keep current instructions in this tree and dated investigations under `engineering/`. Add a versioned specification only when a reviewed milestone calls for one.
