# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

## [1.1.3] - 2026-11-30

### Fixed

- **Humble Books Next.js RSC Flight payload parsing** — Added Next.js App Router React Server Components (`self.__next_f.push`) Flight stream parser alongside legacy `#landingPage-json-data` parsing so Humble Bundle book feeds continue to resolve after upstream site changes, and refined genre classification heuristics (`2f1b998`).
- **Grafana micro-tile header & Y-axis legibility** — Preserved the machine/series header and live inline value on micro (`1x1`) Grafana tiles and improved Y-axis label contrast and legibility across compact and wide layouts (`a891379`).
- **Habit and Sky Tonight compositor legibility & clipping** — Resolved text clipping and font line-height overflow in Habit Streak and The Sky Tonight widgets across system, Atkinson Hyperlegible, and Lexend font stacks (`7fc00eb`).

### Security

- **Upgraded `curve25519-dalek` to `5.1.0` (`RUSTSEC-2026-0620`)** — Upgraded `ed25519-dalek` to `3.0.0` (`curve25519-dalek 5.1.0`) and `sha2` to `0.11.0` while preserving the Rust `1.86.0` MSRV, resolving `RUSTSEC-2026-0620` in `cargo-deny` supply-chain audits and refreshing lockfile-derived third-party notices (`084f948`).

## [1.1.2] - 2026-11-03

### Fixed

- **QNetworkReply memory leak** — Explicitly deleted completed and aborted `QNetworkReply` instances across `QNetworkAccessManager` callers, resolving continuous heap memory growth during prolonged daemon operation (`8d06aa9`).
- **FFI C-logging panic safety** — Wrapped Rust `xeneon_log_*` FFI boundary entry points in `std::panic::catch_unwind` to prevent C-stack unwinding crashes during logging, and fixed Braindump binding loop recursion (`3ed99b0`).
- **USB hidraw clean detachment** — Cleanly detached `hidraw` file descriptors on application exit, preventing ungraceful xHCI controller resets upon hub shutdown (`ac8192c`).
- **Sparkline distance-field glyph churn & heap bounding** — Eliminated continuous font distance-field texture allocations in dynamic Sparkline text elements, and set glibc heap arena bounds to minimize fragmentation during long-running hub sessions (`5cedd61`).
- **Midnight habit rollover** — Added reactive midnight timer scheduling to rollover habit heatmap day cells immediately across date transitions (`fc832b2`).
- **Habit tile layout rebalance** — Rebalanced portrait and landscape habit widgets, expanding touch-friendly heatmap cells (up to 48px) and multi-habit quadrants (21px), distributing legend into single rows on wide cards, and eliminating bottom crowding (`af9c54a`).

### Added

- **Multi-habit heatmap 2x2 mini-grid** — Subdivided habit heatmap cells into an Okabe & Ito color-coded 2x2 mini-grid tracking up to four habits concurrently, complete with touch check-in sheet and per-habit streak counts (`b4b5e93`).
- **Sky Tonight astronomical observations** — Added ambient temperature and overnight low telemetry, optical dew and frost hazard warnings, interactive °F/°C display toggle, all dark hours observing window expansion, and planetary constellation tracking (`2805bf4`, `6453443`).
- **Humble Books categories & classification** — Added Hobbies category classification and improved Open Road Media sci-fi detection (`6b0c8a2`).
- **Braindump timestamp formatting** — Display notes older than one week formatted as `MMM dd HH:mm` for improved clarity (`117f809`).

### Performance

- **Background rendering optimization** — Gated off-screen widget backdrops, halved ambient bokeh particles, and paused update tickers on hidden sparklines to reduce CPU and GPU usage (`bd8c30a`).

## [1.1.1] - 2026-09-28

### Added

- **Quick Actions widget** — configurable host cards with one-tap Ping, SSH, and
  Mosh shortcuts plus Wake-on-LAN triggers. Supports inline tile editing, action
  schema (`actionsText`), a dedicated app icon, and desktop-notification feedback
  when a binary is not found.
- **Wake-on-LAN (WoL)** — moved from Quick Actions into the Systems fleet monitor
  for co-location with host metrics. Transmits a three-packet magic-packet burst
  spaced 25 ms apart for reliable delivery on noisy segments. Shows a real-time
  boot-phase timer with elapsed feedback while the target is booting.
- **MAC address management in Systems** — inline MAC address editor in the
  expanded deep-dive view; auto-discovers MAC addresses from Quick Actions host
  settings; breadcrumb-formatted address display.
- **Reactive screen surfacing** — the dashboard automatically pauses idle cycling
  and surfaces the affected screen when a fleet host goes offline or a reminder
  fires. Resumes cycling automatically once the alert is dismissed.
- **Geometry-adaptive Calendar** — Month grid for square tiles, 7-day Week view
  for wide horizontal tiles, List/Agenda for vertical tiles. Extends the
  lookahead horizon to 90 days. Clickable day-header expander drawer to drill
  into a single day's events.
- **Sky Tonight improvements** — freshness timestamp on the observing window
  forecast, anchored date header, active screen-revisit auto-refresh, and a
  manual ↻ refresh button.
- **Humble Books widget** — tracks live Humble Bundle book, comic, sci-fi, and
  cookbook bundles. Classifies bundles by category using a heuristic corpus.
  Shows tiered urgency colour highlights and countdown-sorted bundle cards.
  Top-tier full bundle pricing surfaced alongside Pay-What-You-Want tiers.
- **Category filter pills on Humble Books** — single-category toggle with an All
  reset; replaces the previous additive multi-select.
- **Custom screen rotation delay** — settings let you dial an arbitrary delay
  (0–86400 s) for how long the hub waits before rotating, with a dedicated
  stepper and direct numeric input.
- **Config rolling backup** — every standard save now atomically writes
  `config.toml.bak` alongside the live config. `--reset` continues to back up
  before clearing.
- **All premium and inspired themes unlocked** — Synthwave, Cyberpunk, Vaporwave,
  Matrix, Trilby, Keystone, Swirl, Cascade, and Fizz are now available to all
  users without a Pro key.
- **Systems widget 1×3 panoramic layout** — fills the full 2560 px panel width
  with an expanded fleet overview.
- **Planetary ephemeris and clarity tracks on Sky Tonight** — hourly sky-clarity
  bars and naked-eye planet rows (Mercury → Saturn) alongside the existing
  twilight window.
- **Photorealistic Moon disc** — phase-masked texture with configurable
  information fields and a centred layout on 1×1 tiles.

### Fixed

- Media widget shows an "Artwork unavailable" notice on `Image.Error` instead of
  a blank black box; artwork is only fetched while the tile is active and visible.
- Calendar correctly filters cancelled recurring event instances, processes
  `RECURRENCE-ID` overrides, and exhausts past-recurrence sequences.
- Sky Tonight observing window forecast now refreshes on re-visit and shows the
  current forecast date.
- Humble Books category pills switched from additive to exclusive toggle to
  prevent confusing no-result states.
- Wake-on-LAN click hit-testing on compact card tiles.
- WoL now sends the required three-packet burst; single-packet delivery was
  silently dropped on some switches.
- `RightNow` elapsed-duration label no longer overflows on narrow (0.5×) tiles.
- Orientation sensor correctly reports the native 2560×720 landscape panel
  without requiring a manual calibration step.

### Security

- Cover-art `Image` elements in Humble Books are now gated behind the widget's
  `active` flag, consistent with the existing NetHub egress gate. No outbound
  image requests are made when the widget is inactive or under test.

## [1.1.0] - 2026-09-25

### Added

- Moon phase widget surfaces rich lunar metrics on 2x2 and wider tiles,
  including moonrise/moonset times, lunar age in days, phase percentage, and
  upcoming full and new moon dates.
- Moon phase widget inherits latitude and longitude coordinates automatically
  from dashboard weather settings with an optional manual coordinate override.
- Braindump widget supports in-place text entry, direct item editing on compact
  tiles, and one-tap deletion via a trashcan icon without opening settings.
- Native Grafana and Prometheus PromQL time-series vector chart widget with
  customizable Y-axis bounds, optional zero-baseline anchoring, and grid labels.
- Systems fleet monitor widget tracking multiple remote Prometheus
  node_exporter hosts with IPv6 parsing, latency tracking, and hot switching.
- Automatic idle screen cycling with configurable intervals and smooth transitions.
- Double-tap and double-click shortcuts to open the expanded detail view on any
  widget tile.
- Native Omarchy desktop environment detection and system menu shortcut integration.

### Fixed

- Eliminated startup race conditions and socket lock contention on hub restart.
- Fixed cold-start fallback and host-selection synchronization in Systems widget.
- Bundled Inter and JetBrains Mono fonts for consistent cross-platform typography.
- Hardened offscreen UI test execution when run from active graphical desktop sessions.

## [1.0.0] - 2026-07-28

### Added

- Break, Focus, and medication reminders can now raise a persistent,
  full-screen Hub alert with a strong visual hierarchy and explicit actions.
  Reminder-class desktop notifications are urgent and stay present until
  dismissed by the user.
- History charts now show readable value and elapsed-time axes when the tile has
  enough room, plus current-window averages and raw peak markers.
- CPU, GPU, Memory, Network, HTTP/JSON, and KPI graphs can be shown as a smooth
  trend with the raw trace preserved, a direct line, or individual bars.
- Arbitrary HTTP/JSON and KPI values can use a truthful scale from zero or an
  explicitly labelled rolling range.
- Real widget and preset golden-image baselines, contrast scans, minimum type
  size checks, compiled-resource warning gates, and an assertion-backed
  enumerated QML requirements matrix.
- Focused physical-panel workflows for touch, Manager-to-Hub reflection,
  page mirroring, drag reorder, orientation, notification, and MPRIS checks.
- Instrumented resource, cold-start, rotation-frame, configuration, HTTP, and
  widget fault-injection measurement tooling.
- An immersive Hub option that hides global navigation while preserving each
  widget's own settings access.

### Changed

- Every first-party widget now has a content hierarchy designed around its
  supported size instead of stretching one layout into every tile.
- Preset selection renders real widgets and explains the intended audience and
  purpose before adding a screen.
- Manager previews use the same theme, accent, wallpaper, orientation, packing,
  and active-screen state as the Hub.
- Text, secondary labels, controls, and backdrop treatments use shared
  readability and density rules across themes and accents.
- Qt Virtual Keyboard was removed from QML, linking, packaging, AppImage
  bundling, CI, and runtime dependencies. Text entry now uses a physical
  keyboard or a desktop-provided input method.

### Fixed

- KPI variations are no longer silently stretched across the full graph height,
  and Network automatic scaling now leaves labelled headroom above a peak.
- Preset thumbnails in the Manager no longer overlap when catalog tiles have no
  runtime IDs.
- Manager preset thumbnails and the detailed preset preview now follow the
  Hub's reported orientation, including after a live rotation.
- The Manager preset dialog now keeps its content and footer actions clear of
  every dialog edge with consistent button padding.
- Manager preset cards now support keyboard focus, Return/Space selection, and
  named assistive-technology actions.
- Text clipping and ancestor clipping across compact, wide, tall, portrait, and
  landscape widget layouts.
- Abrupt orientation changes, startup HID enumeration races, and stale Manager
  orientation reflection.
- Manager placement on the Edge panel under KDE Wayland.
- Missing bundled wallpapers in Manager previews.
- Pending widget data being lost during clean shutdown.
- A widget runtime exception affecting more than the throwing handler.
- Configuration recovery for truncated, invalid, and schema-mismatched files.
- Qt 6.7 compatibility in the compiled QML test and Manager preview adapters.
- The Weather no-egress attestation now supplies the explicit location required
  by the current widget contract.

### Security

- Strengthened control-socket permission tests, secret-reference handling,
  remote file-authority rejection, network containment, and bridge failure-path
  coverage.
- Owner-issued Pro keys continue to verify offline against the shipped issuer
  public key.

## [1.0.0-beta.1] - 2026-07-21

Stability, fidelity and correctness pass. Everything below is user-visible unless
marked *(internal)*.

### Fixed
- **The Edge now shows the screen you're editing.** Selecting a screen in the
  Manager - or adding one - left the panel stuck on the first screen. The Manager
  now tells the hub which screen is selected and the panel follows.
- **Landscape orientation is no longer shown as portrait in the Manager.** The hub
  reported its raw sensor rotation instead of what it was actually displaying, so
  with no sensor reading (the hub's landscape default) the Manager preview drew
  the panel upright. It now reports what the panel really shows.
- **The Manager preview no longer squeezes a landscape Edge.** In landscape the
  preview moves full-width above the controls instead of being crushed into a
  narrow column beside them; portrait keeps the preview alongside.
- **Animated backgrounds animate in the Manager preview.** Orbs, waves, aurora,
  starfield and friends were drawn as still images in the preview while moving on
  the panel. They now match, and still respect reduce-motion.
- **A widget can no longer be resized past the space left.** Dragging a widget
  larger on a full screen briefly showed it overflowing (and appearing to scroll)
  before snapping back. The resize now only offers sizes that fit, so a screen
  always stays one screen - while dragging, not just afterwards.
- **Version reporting.** Both apps always reported `0.1.0` regardless of the build,
  the Manager ignored `--version` entirely, and the hub answered it only when no
  other copy was running. As a direct consequence, **"Check for updates" could
  never detect a newer release** - it had no real version to compare. Fixed.
- **Memory.** Fixed leaks that could grow the app to many gigabytes: three
  scene-graph traversals that re-walked the same nodes exponentially, and dashboard
  rows that were never reclaimed when a removed widget's fade was interrupted.
- The preview has a **minimum size** so a narrow Manager window can't shrink it
  to nothing.

### Changed
- **Calm is the default look.** New installs start on the Nord palette rather than
  the previous dark default.
- **Inspired themes renamed.** The distro-flavoured palettes are now named after
  the idea rather than the project (Trilby, Keystone, Swirl, Cascade, Fizz) and
  grouped as "Inspired". Saved themes are unaffected.
- **The preset picker previews what you get** - each preset's layout is drawn with
  the real packer, colour-coded by widget category and labelled with the widget
  names, so you can tell the presets apart before adding one.

### Known issues
- **AppImage self-update is not verified.** An earlier unreleased draft listed it
  as delivered; the
  update *check* now works correctly, but the download-and-patch (zsync) path has
  never been exercised against a published release. Treat it as unproven until a
  release is cut and the round trip is tested.

### Candidate changes accumulated after alpha.2

#### Added
- **Pro tier (licensing).** Offline, signed Ed25519 licence keys (`XE1.…`),
  verified on-device with no network and no hardware fingerprint; any bad key
  fails soft to Free. A paste-your-key dialog in the Manager (About) verifies as
  you type and re-gates live over the control socket without a restart. The first
  premium content is a **premium theme pack** (Synthwave, Cyberpunk, Vaporwave,
  Matrix + the five distro themes); ~20 themes stay free and nothing functional is
  ever gated. Issuer tooling (`tools/license-tool`, `scripts/mint-license.sh`) and
  `docs/LICENSING.md` for selling via Lemon Squeezy / Gumroad.
- **W1 - per-size widget layouts.** Every widget genuinely designed for each size
  it declares, in both orientations, keyed off `sizeClass` (not the modal overlay).
  Waves 1–3 across all widgets; `habit` gained a real transposed `1x1.5` map.
- **W2 - Manager UX clarity.** A defined scope vocabulary with a tag on every
  control, honest copy, live Appearance preview, and a post-setup Screens picker
  so the preset library is no longer wizard-only.
- **W3 - widget smoothness.** Tile reorder MOVES instead of teleporting (Dashboard
  and the Manager's Edge clone), removed tiles fade out and added tiles arrive,
  eased gauges, and stable sensor rows that update values without rebuilding.
- **AppImage update metadata.** Embedded `X-AppImage-UpdateInformation`
  (gh-releases-zsync) for the intended discovery path. The published-artifact
  delta-update round trip remains a release blocker, as noted above.
- **Diagnostics:** the Network tab surfaces the NetHub egress counters.
- Nine runtime end-to-end scenarios (up from one) driving the real hub binary.

#### Changed
- **Accessibility-forward defaults:** Atkinson Hyperlegible is the default font,
  and a fresh install is calm/quiet (animated background and widget glow off).
  Motion transitions stay on; reduce-motion remains a separate, respected setting.
- `--reset` now backs up `config.toml` to `config.toml.bak` before clearing, and
  refuses if the backup fails - a mistyped `--reset` is no longer unrecoverable.
- The local update flow (`scripts/update-local.sh`) restarts BOTH the hub and the
  Manager onto the new build.

#### Fixed
- The RAM/gauge ring's centre reading overflowed when the mono font fell back to a
  proportional face (`Layout.maximumWidth` inert without a paired `preferredWidth`);
  fixed here and at three sibling sites.
- The Hydration expanded overlay overran its box in landscape (fixed literals);
  now room-derived.
- `tst_meds` failed every night between 00:00–00:10 (a bare `HH:mm` schedule read
  as a future dose); pinned to an injected clock.
- Three tests that never executed (QtTest's `test_*_data` data-provider trap),
  plus a family of gates that reported success while doing no work - all now
  assert their own subjects exist. A live-test lint (`check_live_tests.sh`) gates
  the class in CI.
- The Manager's About "GitHub" button opened `"#"` and did nothing.
- Security policy (`SECURITY.md`) pointed vulnerability reports at an unregistered
  domain; replaced with GitHub private vulnerability reporting.
- Docs CI had been red over a link that was actually valid; the checker now strips
  anchors and verifies them.
- The local dogfood build versioned *below* the installed release (a `pacman -U`
  downgrade); pkgver is now tag-derived.
- Removed ~202 MB of accidentally-committed makepkg build output.

#### Security
- Licence verification is offline and fails-soft; the private issuer seed is never
  in the repo or CI. GitHub private vulnerability reporting enabled.

---

## [1.0.0-alpha.2] - 2026-07-16
First signed release tag. Curated 15-screen preset library, HTTP/JSON
+ KPI primitive widgets behind the NetHub egress gate, org-managed policy, offline
licence-verification scaffolding, and the hardened control-socket / hermetic-test
foundations.

## [1.0.0-alpha.1] - 2026-07
Initial alpha: Rust core + Qt6/QML dashboard, first-run wizard, the widget set,
display matching, and the CI/coverage gates.

---

## Version History

| Version | Date | Description |
|---------|------|-------------|
| Unreleased | - | Maintenance |
| 1.1.1 | 2026-09-28 | Quick Actions, Systems WoL burst, adaptive Calendar, Sky Tonight ephemeris, Humble Books monitor, reactive alert surfacing, config rolling backup |
| 1.1.0 | 2026-09-25 | Moon density, Braindump quick edit/delete, Prometheus fleet monitor, Grafana vector chart, idle screen cycle |
| 1.0.0 | 2026-07-28 | Stable release: per-size widgets, Manager previews, persistent alerts, hardened recovery |
| 1.0.0-beta.1 | 2026-07-21 | Hub/Manager integration, hardware lifecycle, widget fidelity and release hardening |
| 1.0.0-alpha.2 | 2026-07-16 | First signed release tag |
| 1.0.0-alpha.1 | 2026-07 | Initial alpha |
| 0.0.0 | 2026-07-11 | Project inception - Phase 0 Discovery |
