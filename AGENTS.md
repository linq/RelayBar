## Agent skills

### Issue tracker

Issues and specs live as local markdown files under `.scratch/<feature-slug>/`. See `docs/agents/issue-tracker.md`.

### Triage labels

Default five canonical labels (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context layout (`GLOSSARY.md` and `docs/adr/` at repo root, created lazily when needed). See `docs/agents/domain.md`.

### UI verification

Export Dark/Light snapshots (Debug builds only) via `swift run RelayBarApp -- --export-snapshots <dir>`. Demo fixtures (`DemoSnapshotFactory`) live in `Sources/RelayBarApp/AppLaunchOptions.swift`.

### Releases

Tag pushes (`vX.Y.Z`) require `RelayCoreVersion.current` in `Sources/RelayCore/RelayCore.swift` to match `X.Y.Z` (enforced by `.github/workflows/build-release.yml`). Watch the tag workflow to completion before reporting a release done.
