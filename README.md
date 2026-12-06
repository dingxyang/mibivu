# Mibivu

面向 macOS 的轻量级单应用性能录制器，用于观察单个应用（含子进程与 WebKit 服务进程）的内存占用、CPU 变化与冷启动表现。纯原生 Swift + AppKit 构建，零第三方依赖。

## 功能特性

- **实时与冷启动录制**：可直接选中正在运行的应用开始录制，也可选择本地 `.app` 包从启动请求开始全程计时采样（单次最长 60 分钟）。
- **多进程完整统计**：自动跟踪目标应用的主进程、子进程以及系统 WebKit 服务进程，实时展示内存时间线、进程启停事件，以及应用与录制器各自的 Footprint 与 CPU。
- **阶段标记与基线对比**：录制过程中可随时标记「空闲基线」「开始操作」「操作结束」「回到空闲」，自动对比操作前后的空闲内存基线，快速判断内存是否回落。
- **本地历史与数据导出**：结束录制后自动保存到本机，随时在「录制历史」中回看或管理；支持导出 **JSON**（含逐进程读数与归属信息）与 **CSV**（含时间线汇总与阶段事件）。
- **只读无侵入**：仅按秒采集系统性能指标，不修改目标进程状态，不读取目标堆内存。
- **内置更新**：支持自动检查 GitHub Releases 新版本，一键下载校验并更新。

## 安装

**系统要求**：macOS 13 (Ventura) 或更高版本，支持 Apple Silicon 与 Intel。

1. 前往 [Releases](https://github.com/dingxyang/mibivu/releases) 页面下载最新的 `.zip` 安装包。
2. 解压后将 `Mibivu.app` 移入「应用程序」文件夹即可使用。

安装后，应用默认会定期静默检查更新；也可以通过菜单栏 **「Mibivu → 检查更新…」** 手动检查或关闭自动检查。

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

## 从源码构建

需要 macOS 13+ 及 Xcode（Swift 6 工具链），无需安装任何外部依赖：

```sh
# 运行测试
swift test

# 构建并打开应用（默认本机架构、ad-hoc 签名）
./Scripts/build-app.sh
open dist/Mibivu.app
```

常用构建选项：

- **通用二进制（Apple Silicon + Intel）**：`MIBIVU_UNIVERSAL=1 ./Scripts/build-app.sh`
- **发布压缩包与 SHA-256 校验文件**：`MIBIVU_VERSION=0.2.0 MIBIVU_ARCHIVE=1 ./Scripts/build-app.sh`
- **自动发布**：推送 `v*` 标签（如 `git tag v0.2.0 && git push origin v0.2.0`）将由 GitHub Actions 自动完成测试、通用二进制构建并创建 Release。

图标来源与命名记录见 [设计记录](Assets/DESIGN.md)。

## 许可证

Mibivu 基于 [MIT 许可证](LICENSE) 开源。
