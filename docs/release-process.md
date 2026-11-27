# Release Process

No automated release workflow or remote repository is configured in the inspected checkout. The v0.1.0 prototype baseline tag does not imply publication. Apply this checklist manually for each release until a project owner approves automation.

1. Finish implementation and review the resulting diff.
2. Run the Rust core and desktop tests/checks, UI build, version check, and `swift test` as listed in the [build guide](build.md).
3. Build the iOS app with Xcode; run manual BLE, IME, accessibility, and OS input checks on supported physical devices.
4. Run git diff --check; run configured static checks. No linter or formatter is currently configured.
5. Verify current behavior in docs/specification.md and architecture/usage docs.
6. Update README and root CHANGELOG.md; preserve older history.
7. Update the Tauri product version, Rust and UI mirrors, and iOS marketing/build numbers according to `docs/versioning.md`. Confirm protocol version changes only if wire compatibility is intentionally changing.
8. Open a pull request using the repository template. Obtain human review and approval.
9. Merge according to repository owner policy. That merge policy is TBD because no GitHub configuration or remote is present.
10. Create an annotated vX.Y.Z tag on the reviewed commit. Verify the tag points to the intended commit.
11. Publish the release and distribution artifacts only through a project owner approved channel. The distribution channel is TBD.

Do not describe a build as released merely because a version string or changelog entry exists. Keep test results and unverified platform checks explicit. AI assisted changes follow exactly the same review and test process.
