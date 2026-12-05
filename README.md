# QuotaBar

English | [简体中文](README_cn.md)

A lightweight, native macOS 15+ menu-bar utility for monitoring **Codex** and **Google Antigravity** (Gemini & Claude/GPT) subscription quotas.

Built with pure **Swift + AppKit** — zero third-party dependencies, no WebView/Electron, no background daemons, and no telemetry. Views are created lazily and released on close, keeping idle CPU near zero and memory footprint minimal.

<p align="center">
  <img src="images/demo1.png" alt="QuotaBar Preview — Healthy" width="280" />
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src="images/demo2.png" alt="QuotaBar Preview — 60% Gauge" width="280" />
</p>

## Features

- **Simple & ultra-lightweight**: Native AppKit menu-bar app with no Dock icon, zero external packages, and minimal RAM/CPU overhead.
- **At-a-glance menu bar gauge**: Needle angle and color reflect remaining 5h quota (Combined average of Codex + Gemini, Codex, or Gemini).
- **Clear quota breakdown**: `5h` and `1w` progress bars with color thresholds (green `>=70%`, orange `30%–69%`, red `<30%`), `HH:mm` reset time for `5h`, and `xd xh` countdown for `1w`.
- **Smart refresh**: Periodic background refresh (Codex every 10 min, Antigravity every 30 min) plus manual **Refresh**, with in-flight request coalescing and stale-cache fallback on errors.
- **Appearance & shortcuts**: Supports System, Light, and Dark modes. Press `R` to refresh, `S` to open Settings.

## Quick Start

Requires macOS 15+ and Xcode Command Line Tools (`xcode-select --install`).

```sh
./scripts/build.sh
./scripts/install.sh
```

`build.sh` produces a native release bundle at `dist/QuotaBar.app` (pass `--universal` for a universal binary). `install.sh` copies it to `~/Applications/QuotaBar.app` and launches it — no `sudo` required.

## Providers

- **Codex**: Automatically reads `$CODEX_HOME/auth.json` or `~/.codex/auth.json` in read-only mode (never modifies or copies tokens). You can also specify a custom path in Settings.
- **Google Antigravity**: Queries `agy usage --json` directly via the locally installed `agy` CLI (zero model calls). Auto-detects `~/.local/bin/agy`, `/opt/homebrew/bin/agy`, `/usr/local/bin/agy`, `~/bin/agy`, and `PATH`, or uses a custom path from Settings. Make sure you have signed in to `agy` in your terminal first.

## Configuration & Proxy

- Runtime settings (`~/quotabar/config.json`) and cached quota snapshots (`~/quotabar/cache.json`, no tokens) are stored locally with `0600` permissions. See `config.example.json` for all keys.
- Uses macOS system proxy settings by default. An optional local HTTP proxy (`127.0.0.1:6152`) can be enabled in Settings. TLS verification is always enabled.

## Development

```sh
./scripts/check.sh      # Run unit tests and source checks
./scripts/measure.sh    # Measure physical memory footprint and CPU usage
```
