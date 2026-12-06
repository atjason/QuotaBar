# QuotaBar

[English](README.md) | 简体中文

一款极简、轻量的原生 macOS 15+ 菜单栏小工具，用于实时查看 **Codex** 和 **Google Antigravity**（Gemini 与 Claude/GPT）订阅额度。

基于纯 **Swift + AppKit** 构建——零第三方依赖、无 WebView/Electron、无常驻后台服务、无数据上报。界面按需创建并在关闭时释放，闲置 CPU 接近于零，内存占用极低。

<p align="center">
  <img src="images/demo1.png" alt="QuotaBar 预览（充足状态）" width="280" />
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src="images/demo2.png" alt="QuotaBar 预览（60% 额度状态）" width="280" />
</p>

## 特性

- **极简且不占资源**：原生 AppKit 菜单栏应用，无 Dock 图标、零外部依赖，内存与 CPU 开销极低。
- **菜单栏仪表盘一目了然**：指针位置与颜色直观反映剩余 5h 额度（支持 Codex + Gemini 综合均值、仅 Codex 或仅 Gemini）。
- **清晰的额度展示**：展示 `5h` 与 `1w` 进度条（绿 `>=70%`、橙 `30%–69%`、红 `<30%`），`5h` 显示 `HH:mm` 重置时间，`1w` 显示 `xd xh` 倒计时。
- **高效刷新**：统一后台定时刷新（支持 5 / 10 / 15 / 30 分钟，默认 10 分钟），支持手动点击 **Refresh** 立即刷新、按来源单独开关；并发请求自动合并，网络异常时保留上次缓存并标注状态。
- **外观与快捷键**：支持浅色、深色与跟随系统。主面板按 `R` 刷新、`S` 打开设置。

## 快速开始

需要 macOS 15+（支持 Apple Silicon 与 Intel）。

### 下载发布包（推荐）

1. 前往 [GitHub Releases](https://github.com/atjason/QuotaBar/releases/latest) 下载 `QuotaBar-v<version>.zip`。
2. 解压后将 `QuotaBar.app` 拖入 `/Applications`（或 `~/Applications`）即可打开使用。
3. 官方发布包已完成 Apple Developer ID 签名与公证，下载后可直接启动。

### 从源码构建

需要 Xcode Command Line Tools（`xcode-select --install`）。

```sh
./scripts/build.sh
./scripts/install.sh
```

`build.sh` 会构建原生 Release 应用包 `dist/QuotaBar.app`（支持 `--universal` 构建通用二进制）；`install.sh` 会将其安装到 `~/Applications/QuotaBar.app` 并启动，无需 `sudo`。

## 额度来源

- **Codex**：以只读方式自动读取 `$CODEX_HOME/auth.json` 或 `~/.codex/auth.json`（不修改、不复制凭证），也可在设置中指定自定义路径。
- **Google Antigravity**：直接调用本地安装的官方 `agy` CLI（`agy usage --json`，不消耗模型调用）。自动检测 `~/.local/bin/agy`、`/opt/homebrew/bin/agy`、`/usr/local/bin/agy`、`~/bin/agy` 及 `PATH`，也可在设置中手动指定路径。使用前请先在终端完成 `agy` 登录。

## 配置与代理

- 运行配置（`~/quotabar/config.json`）和额度缓存（`~/quotabar/cache.json`，不含任何 Token）仅保存在本地，文件权限为 `0600`。完整配置项参见 `config.example.json`。
- 自动遵循 macOS 系统代理，全程保持 TLS 校验。

## 开发与验证

```sh
./scripts/check.sh                   # 运行单元测试与源码检查
./scripts/measure.sh                 # 测量应用物理内存占用与 CPU 使用率
./scripts/release.sh                 # 构建、签名、公证并打包通用 .zip
./scripts/release.sh --publish v0.1.1  # 自动升版、打标、推送并发布 GitHub Release
```

## 开源协议

[MIT](LICENSE)
