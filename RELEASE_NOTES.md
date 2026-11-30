# EdgeHub v1.1.3

Release version: `v1.1.3`
Release stage: stable

EdgeHub v1.1.3 is a maintenance, widget-reliability, and supply-chain security release that restores Humble Bundle book feed parsing for Next.js RSC Flight pages, improves Grafana micro-tile headers and Y-axis legibility, resolves Habit and Sky Tonight text clipping under Wayland compositor font stacks, and upgrades `curve25519-dalek` to `5.1.0` (`RUSTSEC-2026-0620`).

## Highlights

### Humble Books Next.js RSC Flight Support
- **Next.js App Router Flight Parser**: Extracts bundle metadata directly from React Server Components (`self.__next_f.push`) Flight streams in addition to legacy `#landingPage-json-data` blocks so live bundle tracking remains resilient to Humble Bundle frontend updates.
- **Refined Genre Classifiers**: Improved category matching and publisher heuristics for book, sci-fi, technical, and hobby bundles.

### Grafana, Habit & Sky Tonight UI Refinements
- **Grafana Micro-Tile & Axis Legibility**: Preserves machine headers and live inline metric values on `1x1` micro tiles and sharpens Y-axis tick label legibility.
- **Habit & Sky Tonight Font-Stack Fit**: Eliminates text clipping and line-height overflow across System (`Inter`/`Roboto`), Atkinson Hyperlegible, and Lexend font stacks under Wayland compositors.

### Supply-Chain Security
- **`curve25519-dalek 5.1.0` (`RUSTSEC-2026-0620`)**: Upgraded `ed25519-dalek` to `3.0.0` (`curve25519-dalek 5.1.0`) and `sha2` to `0.11.0` while maintaining the Rust `1.86.0` MSRV and regenerating lockfile-derived third-party license notices.

## Installation & Artifacts

- **Arch Linux / CachyOS / Omarchy**: Native `.pkg.tar.zst` packages generated via `./scripts/update-local.sh`.
- **Standalone AppImage**: Self-contained executable with bundled Qt 6.9 and delta update support.
- **Debian / Ubuntu**: Native `.deb` package built for Ubuntu 26.04 LTS.
- **Fedora / RHEL**: Native `.rpm` package built for Fedora 43+.
