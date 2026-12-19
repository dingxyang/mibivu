# Mibivu

面向 macOS 的轻量级系统性能录制与磁盘管理工具，纯原生 Swift + AppKit 构建，零第三方依赖。集成了**软件管理**、**多应用性能录制对比**、**磁盘清理**、**空间透视**、**AI Agent 检查**与**本地开发工具**模块。

## 功能特性

- **软件管理**：扫描 `/Applications` 与 `~/Applications` 中的已安装应用，自动关联 `~/Library` 下的应用支持、缓存、偏好设置、沙盒容器、日志等目录，支持一键清理缓存与彻底卸载（移至废纸篓）。
- **性能录制与多应用对比**：支持实时附加或选择本地 `.app` 冷启动录制（单次最长 60 分钟），自动跟踪主进程、子进程与 WebKit 服务进程的 Footprint、RSS 与 CPU，支持多应用同屏对比、阶段标记与 JSON/CSV 导出。
- **磁盘清理**：分类扫描用户应用缓存、应用日志与崩溃报告、主流浏览器缓存、开发者与构建缓存（Xcode/SwiftPM/Homebrew/npm 等）、废纸篓以及下载目录安装包/大文件，支持按类/按项勾选与访达定位，默认安全移至废纸篓。
- **空间透视**：基于并发目录扫描与 Squarified Treemap（矩形树图）可视化磁盘空间占用，支持快速切换主目录/应用程序/资源库/下载或自定义目录、逐层下钻、面包屑导航、悬停详情与一键移至废纸篓。
- **AI Agent 检查**：全方位巡检本机 Claude、Codex、AGY（Antigravity）与 Gemini 的环境与配置健康（JSON/TOML 语法、MCP Server、Hooks、Skills、指令文件体积）、日志与缓存空间清理、运行进程与驻留子进程监控，以及明文 API Key 脱敏检测与高危自动放行规则审计。
- **菜单栏端口面板**：点击菜单栏的网络图标，按端口、进程名或 PID 搜索当前可见的 TCP 监听进程。点击「结束」发送 SIGTERM，右键可确认强制结束。操作会影响该进程的所有端口，仅限当前用户的其他进程。Docker 标签可通过本机 Docker CLI 和 Unix 套接字启停容器。面板打开时每 4 秒刷新，关闭主窗口后仍常驻，按 ⌘Q 退出。
- **本地开发工具**：从侧栏或按 ⌘6 查看常用版本管理器与语言工具链（mise、nvm、Node.js、npm、Go、Rust、Cargo、rustup、Python、Java、Gradle）、移动端开发环境（Xcode、CocoaPods、adb、sdkmanager、Flutter、Dart、Watchman）以及 Agent CLI（codex、claude、agy）的版本与安装路径。列表覆盖应用 PATH、常见安装目录及 mise、nvm、SDKMAN、FVM 等管理的多个本地版本，可按 ⌘R 重新扫描。
- **本地历史与只读无侵入**：性能录制自动保存至本机历史随时回看；所有清理与卸载操作均内置受保护路径校验，常规删除默认移至废纸篓以便恢复。
- **GitHub 自动更新**：启动时按 24 小时间隔静默检查 GitHub Releases 最新版本，也可通过菜单栏 **「Mibivu → 检查更新…」** 手动触发；下载后自动校验 SHA-256、Ed25519 签名与 Bundle ID，并无缝替换当前 `.app` 后重启。

## 使用方法

1. **开始录制**：在左侧列表中选择正在运行的应用，点击 **「开始录制」**。如需观察冷启动过程，请先退出目标应用，再点击 **「打开 .app 并录制」**。
2. **标记阶段**：在操作前后点击 **「标记阶段」** 记录关键节点。在标记「空闲基线」或「回到空闲」后等待至少 5 秒，界面将自动对比最近两轮空闲基线的内存差异（需两轮均读到完整 Footprint 且进程集合一致）。
3. **停止与导出**：点击 **「停止录制」** 结束采样，通过 **「导出」** 将结果保存为 JSON 或 CSV。
4. **查看历史**：有读数的录制会自动保存至 `~/Library/Application Support/Mibivu/Recordings/`，可随时通过左下角 **「录制历史」** 回看、重新导出或清理。

## 指标说明

- **Footprint vs. RSS**：**Footprint** 是 macOS 计入进程的实际内存负担（与活动监视器口径一致）；**RSS** 是进程驻留内存页，包含共享驻留页，因此多进程汇总时 RSS 可能会重复计算共享页。
- **采样频率**：每秒采样一次并定期刷新进程归属。冷启动模式下，时间轴从启动请求开始计时，首条读数在系统返回 PID 后采集。

<details>
<summary>进程归属与统计口径说明</summary>

- 进程归属基于经 PID、UID、启动时间和可执行路径复核的进程树；系统 WebKit 服务还会通过资源组（coalition）匹配归属。
- 资源组查询使用可选的 XNU 私有 `libproc` 接口，若查询失败或存在其他运行中应用共享资源组，则自动回退至进程树并标注归属状态。未确认归属的进程不计入总量。
- 参考文档：[XNU 资源组说明](https://github.com/apple-oss-distributions/xnu/blob/main/doc/observability/coalitions.md) · [XNU 接口定义](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/proc_info_private.h)

</details>

## 本地开发与构建

需要 macOS 13+ 及 Xcode（Swift 6 工具链），无需安装任何外部依赖：

```sh
# 运行测试
swift test

# 开发调试：一键增量构建 debug 版并启动（加 --fg 可在前台看终端日志）
./dev.sh

# 发布构建：生成 dist/Mibivu.app；发现同 Bundle ID 的已安装副本时安全替换并启动
./release.sh
```

`release.sh` 默认检查 `/Applications` 与 `~/Applications`。没有已安装副本时只保留构建产物；两处都有副本时会提示使用 `--dir` 指定目标。替换前会备份旧版本，复制或校验失败时自动恢复，应用数据不受影响。

常用选项：

- **前台查看开发日志**：`./dev.sh --fg`；也支持 `--debug`、`--release`
- **指定更新目录**：`./release.sh --dir ~/Applications`（支持 `--no-launch`、`--force`）
- **目标目录没有旧副本时全新安装**：`./release.sh --install --dir ~/Applications`
- **仅构建到 `dist/Mibivu.app`**：`./Scripts/build-app.sh`
- **通用二进制（Apple Silicon + Intel）**：`MIBIVU_UNIVERSAL=1 ./Scripts/build-app.sh`（同样适用于 `./release.sh`）
- **生成压缩包与 SHA-256 校验文件**：`MIBIVU_VERSION=0.2.0 MIBIVU_ARCHIVE=1 ./Scripts/build-app.sh`（同样适用于 `./release.sh`）

## 通过 GitHub Releases 发布更新

仓库内置 [`.github/workflows/release.yml`](.github/workflows/release.yml)，支持自动测试、通用二进制打包、**Ed25519 更新签名**与 GitHub Release 发布。

### 首次配置更新签名密钥

1. 本地生成 Ed25519 公私钥对：
   ```sh
   ./Scripts/update-sign.swift keygen
   ```
2. 将输出的 **Public Key** 填入 [`Assets/Info.plist`](Assets/Info.plist) 中的 `MibivuUpdaterPublicKey` 字段并提交。
3. 将输出的 **Private Key** 保存到 GitHub 仓库的 **Settings → Secrets and variables → Actions → New repository secret**，名称为 `MIBIVU_UPDATER_PRIVATE_KEY`（请妥善备份私钥，切勿提交到仓库）。

### 触发发布

1. **推送版本标签（推荐）**：
   ```sh
   git tag v0.2.0
   git push origin v0.2.0
   ```
2. **手动触发**：在 GitHub 仓库的 **Actions → Release → Run workflow** 中输入版本号（如 `0.2.0`）。

工作流会自动上传 `Mibivu-<version>.zip`、`Mibivu-<version>.zip.sha256` 与 `Mibivu-<version>.zip.sig`，客户端下载后会强制校验 SHA-256 与 Ed25519 签名，通过后自动替换并重启。

图标来源与命名记录见 [设计记录](Assets/DESIGN.md)。

## 许可证

Mibivu 基于 [MIT 许可证](LICENSE) 开源。
