# Security Policy

## Reporting a vulnerability

No private security contact or disclosure process is configured in this repository. The project owner should add a private reporting channel before inviting public vulnerability reports. Until then, do not include exploit details, personal data, or credentials in a public issue; contact the repository owner through an already established private channel. Contact details are TBD.

## Security and privacy notes

- The PC receiver injects keys into the currently focused application. Grant only the OS permissions required to the trusted receiver process.
- The project uses local BLE and does not define custom authentication or pairing. Do not treat BLE reachability as application level authorization; use only in a trusted physical environment until the pairing/security model is reviewed.
- Text sent from iPhone is temporarily written to the PC clipboard for paste. The receiver restores saved clipboard data when supported, unless another application changes the clipboard first.
- iOS sent-text history stores message bodies by design in a separate file with complete file protection. Operation logs are metadata-only and must never contain body text, clipboard text, or shortcut labels.
- Do not put real credentials, keys, tokens, passwords, or private data in source, tests, fixtures, issue templates, screenshots, or logs.

## Repository audit observations

- No LICENSE file exists. License status is **TBD**; do not infer permission to use, modify, or redistribute the software.
- The tracked file list and working tree were checked for .env, PEM, key, and credential-named files; none were found by those filename checks. This is not a full secret scanner and does not prove that Git history or ignored local files contain no secrets.
- The former Python Receiver source and package metadata are retired. Existing installed Python logs and study files are outside this source tree and are not deleted or imported by the Rust app.
- No private vulnerability contact, CI secret configuration, or cloud credential integration was found.
