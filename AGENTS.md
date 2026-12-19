# AGENTS.md

Guidance for coding agents in this repository. `CLAUDE.md` is a symlink to this file.

## Project

- Flutter app for macOS and iOS: scan over WSD (WS-Scan). Printing is out of scope for the
  first release (backlog).
- The app talks to the printer directly on the local network. There is no server component.
- Bundle ID: `dev.seilbekskindirov.merescandock.app` (all platforms). It must not change
  after the first App Store Connect upload.

## Working agreement

- Follow the plan-first pipeline of `core:dev-flow` (`references/pipeline.md`).
- Plans: `.agents/plans/`; backlog: `.agents/plans/backlog/`; agent specs: `.agents/specs/`.
- Integration branch: `dev`. Do not push to `main` without the owner's approval.
- Gate: `make verify` (added by the first plan).

## Tripwires

- This repository is public. Do not commit device serial numbers, network names, real
  host addresses, credentials, or captured traffic that contains them. Use redacted
  fixtures.
- Printer admin credentials are not needed for WSD scanning. Do not add a credential
  store for them.
