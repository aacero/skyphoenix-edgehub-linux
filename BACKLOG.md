# Backlog - Xeneon Edge Linux Hub

> **Project Fork & History:**
> This repository was forked from upstream (`skyphoenix-it/XeneonEdge_Linux`) after v1.0.0.
> Historical pre-fork backlog notes (Simon Kreitmayer's pre-1.0.0 decisions, commercial payment provider stubs, and legacy test post-mortems) have been archived to [docs/archive/BACKLOG_HISTORICAL.md](docs/archive/BACKLOG_HISTORICAL.md).

---

## Now — v1.1.4 Scope

- [ ] **Tiling Window Manager / Workspace Targeting (`hyprctl` / `swaymsg`)**:
  - Support triggering workspace navigation or window focus on Wayland tiling window managers directly from touch macro tiles or widgets.
  - Commands: `hyprctl dispatch workspace <N>`, `swaymsg workspace <N>`.
  - Configurable in widget actions with tactile status feedback.
- [ ] **Daily Quote Widget Upgrade & Layout Refinement**:
  - **Quote Library Expansion**: Ingest and categorize public-domain and permissively licensed quotations from curated sources ([Gemini Research Summary](https://share.gemini.google/eI8gCpn81C6C)):
    - *Project Gutenberg*: Classic wit, satire, and aphorisms (Ambrose Bierce's *The Devil's Dictionary*, Oscar Wilde's epigrams/comedies, Mark Twain's maxims/speeches, François de La Rochefoucauld, Voltaire).
    - *Wikiquote*: Attributed CC BY-SA 4.0 quotes sorted by topic (Humor, Satire, Inspiration) and author.
    - *Pre-1929 Anthologies* (Internet Archive / Google Books): Bartlett's *Familiar Quotations* (early editions), Hoyt's *New Cyclopedia of Practical Quotations* (1922).
    - *Machine-Readable Datasets*: BSD `fortune-mod`, Type.fit static JSON, and CC0/CC-BY datasets.
    - Maintain strict metadata provenance (`{ t: quote, a: author, s: source, r: rights }`) ensuring author public domain status (>70–100 years post-mortem) to respect compilation copyrights.
  - **Graphics & Layout Fix (Quotation Marks)**:
    - Resolve unbalanced quote styling in `ui/qml/widgets/QuoteWidget.qml` where an oversized opening quote (`“`) is displayed without a corresponding closing quote (`”`).
    - Harmonize quotation glyph geometry across size classes (`compact`, `wide`, `tall`, `full`) for balanced, symmetrical quotation presentation.

---

## Completed in v1.1.3

- [x] **v1.1.3 Release Execution & Distribution**:
  - [x] Version bump to `1.1.3` in `CMakeLists.txt`, `core/Cargo.toml`, and lockfiles.
  - [x] Update `CHANGELOG.md`, `RELEASE_NOTES.md`, AppStream metainfo, and release metadata contracts.
  - [x] Tag release `v1.1.3` and publish GitHub release with distribution artifacts.
- [x] **Supply-Chain Security (`RUSTSEC-2026-0620`)**:
  - [x] Upgraded `ed25519-dalek` to `3.0.0` (`curve25519-dalek 5.1.0`) and `sha2` to `0.11.0` while preserving Rust `1.86.0` MSRV, and regenerated third-party legal notices (`084f948`).
- [x] **Widget & UI Fixes**:
  - [x] **Humble Books Next.js RSC Flight Parsing**: Added React Server Components Flight payload extraction and refined genre classifiers (`2f1b998`).
  - [x] **Grafana Micro-Tile & Y-Axis Legibility**: Preserved machine header and inline value on micro tiles and improved Y-axis legibility (`a891379`).
  - [x] **Habit & Sky Tonight Compositor Legibility**: Resolved text clipping and font line-height overflow across font choices in the compositor suite (`7fc00eb`).

---

## Completed in v1.1.2

- [x] **v1.1.2 Release Execution & Distribution**:
  - [x] Version bump to `1.1.2` in `CMakeLists.txt`, `core/Cargo.toml`, and lockfiles.
  - [x] Update `CHANGELOG.md`, `RELEASE_NOTES.md`, and release metadata contracts.
  - [x] Full regression test suite pass (Rust unit tests, ctest, QuickTest QML suite).
  - [x] Tag release `v1.1.2` and publish GitHub release with distribution artifacts (`.AppImage`, Arch `.pkg.tar.zst`, `.deb`, `.rpm`, `SHA256SUMS.txt`).
- [x] **Reliability & Memory Leak Mitigations**:
  - [x] **QNetworkReply Memory Leak**: Explicitly deleted finished/aborted `QNetworkReply` instances across network callers, completely halting heap growth in continuous uptime (`8d06aa9`).
  - [x] **FFI C-Logging Panic Safety**: Wrapped `xeneon_log_*` FFI boundary entry points in `std::panic::catch_unwind` to prevent process termination on logging panics (`3ed99b0`).
  - [x] **USB Hidraw Clean Teardown**: Properly closed hidraw file descriptors upon app exit to avoid xHCI host controller reset (`ac8192c`).
  - [x] **Glyph Churn & Glibc Arena Bounding**: Eliminated distance-field glyph churn in Sparkline charts and bounded malloc arenas to prevent heap fragmentation (`5cedd61`).
- [x] **Habit Streak Widget: Multi-Habit Mini-Grid, Rollover & Layout Rebalancing**:
  - [x] **Multi-Habit Heatmap Mini-Grid (`2x2` matrix per day)**: Subdivides each of the 28 day cells into Okabe & Ito color-coded quadrants tracking up to 4 habits concurrently with touch check-in sheet (`b4b5e93`).
  - [x] **Calendar Day Rollover Reactivity**: Scheduled midnight rollover timer so heatmap cells advance automatically without restart (`fc832b2`).
  - [x] **Layout Rebalancing**: Expanded cell dimensions (up to 48px), horizontal multi-habit legend with streak counters, and elimination of bottom crowding (`af9c54a`).
- [x] **The Sky Tonight: Observing Conditions, Optics Alerts & Dark Hours**:
  - [x] Stargazer optics dew and frost alerts based on real-time dew depression ($\Delta T \le 1.5^\circ\text{C}$).
  - [x] Start-of-window temperature pill with overnight low (`45°F (Low 38°F)`), color-coded dew/frost badges in Hero card, and hourly temperature track.
  - [x] Interactive °F/°C unit toggle and dark hours observing window expansion (`2805bf4`, `6453443`).
- [x] **Performance & Widget Enhancements**:
  - [x] Background rendering optimization: gated off-screen backdrops, halved ambient bokeh particles, paused inactive sparklines (`bd8c30a`).
  - [x] Humble Books Hobbies category and SF classification heuristics (`6b0c8a2`).
  - [x] Braindump timestamp formatting for notes older than 7 days (`117f809`).
---

## Completed in v1.1.1

- [x] **v1.1.1 Release Execution & Artifact Distribution**:
  - [x] Version bump to `1.1.1` in `CMakeLists.txt` and `core/Cargo.toml`.
  - [x] Update `CHANGELOG.md` and release metadata with release notes.
  - [x] Tag release `v1.1.1`, publish GitHub release with signed artifacts (`.deb`, `.rpm`, `.AppImage`, Arch `.pkg.tar.zst`, `SHA256SUMS.txt`).
  - [x] Dogfood local installation on Arch Linux via `scripts/update-local.sh`.
- [x] **v1.1.1 Enhancements & Hardening**:
  - [x] **Wake-on-LAN**: 3-packet burst transmission spaced by 25ms and realistic 60s boot phase timer with live elapsed feedback (`core/src/wol.rs`, `ui/qml/widgets/SystemsWidget.qml`).
  - [x] **Screen Rotation**: Arbitrary custom delay in seconds (0..86400) with dedicated stepper/input controls in Hub and Manager.
  - [x] **Sky Tonight Widget**: Freshness timestamp, date header anchoring, active screen-revisit auto-refresh, and manual `↻` refresh button.
  - [x] **Calendar Widget**: Geometry-adaptive views (List/Agenda for vertical, Month grid for square, 7-day Week for wide horizontal), extended 90-day horizon, interactive header view switcher, and clickable day expander drawer.
  - [x] **Humble Bundle Widget**: Single-category filter toggle and "All" reset pills, plus top-tier bundle price resolution.


---

## Later — Future Milestones (v1.2+)

- [ ] **Home Assistant / Local IoT Control Widget**:
  - Dedicated first-party widget providing direct integration with local Home Assistant instances (REST API / WebSocket).
  - Displays live entity states: room temperature, humidity, air quality, power consumption.
  - Touch toggles for smart plugs, desk lighting, and scene presets.

---

## Completed in Earlier Fork Iterations

- [x] **MediaWidget Artwork Load Error Handling**: Displays artwork unavailable notice on image load failure.
- [x] **Routine Configuration Backup Safety Net (`config.toml.bak`)**: Automatically preserves prior version as `config.toml.bak` on save.

---

## Completed in Earlier Fork Iterations

- [x] **⚡ Quick Actions & Wake-on-LAN**: Configurable touch actions, fleet MAC targeting, 3-packet UDP burst, live boot phase timer.
- [x] **🚨 Reactive Alert-Driven Screen Surfacing**: Built into `Dashboard.qml` (`syncReactiveAlerts`, `evaluateAlertSurfacing`, `test_reactive_alerts_pause_and_surface`). Fleet offline events pause idle cycle and surface the alert.
- [x] **Continuous Widget Refinements**:
  - Moon widget: Centered layout with enlarged ~295px lunar disc and stacked info on 1x1 tiles.
  - The Sky Tonight: Responsive 2-column layout with hourly Sky Clarity bars and 5-planet ephemeris rows.
  - Systems widget: Full-screen `1x3` panoramic layout support across 2560px.
  - Orientation calibration: Synchronized landscape 2560x720 panel detection and rotation handling.
  - Calendar widget: Adaptive month/week/agenda views, 90-day horizon, day expanders.
  - Humble Bundle: Top-tier price detection and single-category toggle pills.

---

## Candidates & Technical Debt

- **Prune Upstream Commercial Licensing**:
  - The upstream codebase included Lemon Squeezy / Gumroad commercial payment stubs, webhooks, and key generation tooling.
  - Cleanly prune unused commercial payment files while keeping the offline local theme unlock system intact.
- **Dead Code Pruning**:
  - Remove dead `notificationBridge.send` fallback in `FocusWidget.qml`, `BreakWidget.qml`, and `MedsWidget.qml` (all bridges implement `sendPriority`).
- **Wallpaper / Theme Name Collision**:
  - `Theme.qml` and `WallpaperCatalog.qml` share 5 identical names (`aurora`, `ember`, `midnight`, `nebula`, `sunset`) where only 5 of 12 wallpapers match a theme. Decide if UI copy disambiguation is needed.
- **AUR Package Automation**:
  - Synchronize Arch Linux AUR `PKGBUILD` upon GitHub release tags.
- **Google Tasks Sync Provider for TasksWidget**:
  - Cloud synchronization backend for `TasksWidget.qml` against Google Tasks API v1 (`tasks.googleapis.com`).
  - Architecture: OAuth 2.0 loopback flow / token management in Rust core (`core/src/secrets.rs`), requests routed via `NetHub.qml` with offline kill-switch support.
  - UI: Task list selector in widget settings, bidirectional sync of completions and additions, fallback to local cache during offline/disconnected states.
- **Obsidian / Local Markdown Vault Sync for Notes & Tasks**:
  - Direct integration between `NotesWidget.qml` (and optionally `TasksWidget.qml`) and an Obsidian vault or local Markdown folder.
  - Architecture: Rust `core/` file watcher using `notify` (inotify on Linux) to detect external edits in real time and atomic file writes on touch edits.
  - Features: Target specific files (e.g., Daily Note `YYYY-MM-DD.md`, `Inbox.md`, or quick scratchpad), bidirectional touch-friendly markdown editing, and optional parsing of `- [ ]` / `- [x]` task checklists into `TasksWidget.qml`.
