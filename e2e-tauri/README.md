# Cowork (Tauri) WebDriver E2E

This exercises the **real desktop shell** (`chump-desktop`) using [Tauri’s WebDriver stack](https://v2.tauri.app/develop/tests/webdriver/): **`tauri-driver`** + the platform native WebDriver server.

## Platform support (upstream)

| OS | Status |
|----|--------|
| **Linux** | Supported (`WebKitWebDriver` from `webkitgtk-webdriver`, named `webkit2gtk-driver` on Ubuntu 24.04 and older). CI runs here. |
| **Windows** | Supported (Edge WebDriver + `tauri-driver`). Not wired in this repo yet. |
| **macOS** | **Not supported by Apple** for WKWebView — there is no official desktop WebDriver. Options: run Linux E2E in CI/Docker, or evaluate community tools (e.g. `tauri-plugin-webdriver-automation` + `tauri-wd` on macOS). |

## Local (Linux only)

```bash
# system packages (Debian/Ubuntu example — see CI workflow for the exact set)
sudo apt-get install -y webkit2gtk-4.1 libwebkit2gtk-4.1-dev libayatana-appindicator3-dev \
  webkitgtk-webdriver xvfb build-essential pkg-config libssl-dev librsvg2-dev

cargo install tauri-driver --locked
./scripts/ci/run-tauri-e2e.sh
```

On **macOS**, `scripts/ci/run-tauri-e2e.sh` prints a skip message and exits `0` so local scripts do not fail; use the PWA Playwright suite (`scripts/ci/run-ui-e2e.sh`) for local UI automation, or rely on the **Linux** Cowork job in GitHub Actions.
