# QuotaBar engineering rules

1. Extreme low memory is the primary design constraint. Prefer AppKit system widgets, lazy UI, one shared ephemeral HTTP client, no dependencies or background services. Benchmark release builds before accepting new features.
2. Only monitor Codex and Antigravity (Gemini + Claude/GPT). English UI. 10-minute background refresh; refresh on menu open and manual action. Coalesce in-flight requests.
3. Never spawn Codex, Gemini, shell, Python, or Node subprocesses from the app. Antigravity quota is fetched via the official `agy` CLI (`login --status` and `usage --json`) directly locally, or on user-configured SSH hosts via `/usr/bin/ssh` directly (`BatchMode=yes`, strict timeout, process-group cleanup, no local shell, no persistent daemon). Never silently add a local RPC fallback.
4. Codex auth.json is strictly read-only. Never log or copy tokens. Use TLS verification. Do not bypass quota permission errors or account restrictions.
5. Missing values are unknown, not 0/100. Retain cached data on full failure, label stale; partial data must be visible as such. Reset is server-provided or unknown. No model calls.
6. Runtime config in ~/quotabar/ only, with secrets in Keychain. System proxy only. No telemetry.
7. Run `swift test`, `scripts/check.sh`, and a native macOS release build after changes. Test live only with user authorization; never put secrets into fixtures. Record footprint via `scripts/measure.sh`.
8. After every successful local build of the native macOS app bundle, quit any running QuotaBar instance and wait for it to exit. Copy `dist/QuotaBar.app` to `/Applications/QuotaBar.app`, verify the installed bundle signature and executable against the build output, then launch `/Applications/QuotaBar.app` and confirm it is running from that path.
