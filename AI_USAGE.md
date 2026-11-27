# AI-Assisted Development

## Purpose

This project may use AI coding agents to assist with development and maintenance. AI use is a development aid, not a source of project truth. The human leads requirements, design decisions, test design, final review, and release decisions; implementation is shared. See the [development lifecycle](docs/development-lifecycle.md).

## Possible uses

Agents may assist with repository analysis, code generation, refactoring, documentation, test authoring, debugging, and review preparation.

## Validation

Do not assume generated code or documentation is correct. Review it against source and tests; run relevant automated tests, builds, and manual checks where possible. Clearly state checks that were not run and retain failures in the report. Review privacy, security, compatibility, and data migrations as for any other contribution.

## Source of truth

Conversation history is not a specification. Keep durable decisions in source, tests, docs/specification.md, CHANGELOG.md, and reviewed issues/pull requests. Distinguish:

- **FACT:** verified in source, tests, configuration, or repository history.
- **INFERENCE:** a reasonable interpretation that is not directly guaranteed by code.
- **PROPOSAL:** a suggested future change that has not been approved.
- **UNKNOWN:** unavailable or insufficient evidence.

AI agents should identify which category applies when a claim could otherwise be mistaken for a commitment or guarantee.

## Disclosure

No specific AI product or model is required. Contributors may note AI assistance in a pull request, but project policy does not require routine disclosure. External legal or platform requirements still apply.
