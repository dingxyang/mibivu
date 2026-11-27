# Mibivu

Mibivu 是 macOS 单应用性能录制器。选择一个正在运行的应用即可录制，也可以选择本机的 `.app` 并从启动请求开始计时。

## 录制

1. 左侧选择一个应用，点击「开始录制」。如需观察冷启动，先退出目标应用，再点「打开 .app 并录制」。
2. 使用「标记阶段」标注空闲、开始操作、操作结束和回到空闲。界面显示内存时间线、进程启停、应用与录制器各自的 footprint 和 CPU。
3. 在「空闲基线」或「回到空闲」标记后等至少五秒，可比较最近两轮已确认进程的基线。两次都需要读到完整 footprint，且进程身份集合相同。
4. 点击「停止录制」，通过「导出」保存 JSON 或 CSV。JSON 包含逐进程读数、身份与归属依据。CSV 包含时间线汇总和阶段事件。单次录制最多 60 分钟。

## 录制历史

结束有读数的录制时，Mibivu 会自动保存到本机 `~/Library/Application Support/Mibivu/Recordings/`，正常退出时也会等待保存。从左下角的「录制历史」可以按时间查看、重新打开录制或导出。删除选中项和清空历史均需确认，会永久删除本机历史文件。此前导出的文件可单独保留。强制退出时，进行中的录制可能丢失。

## 数据口径

- **Footprint** 是 macOS 计入进程的内存负担。**RSS** 是驻留页，包含共享驻留页。总量是已确认进程的指标之和，RSS 汇总可能重复计算共享页。
- 采样每秒执行。进程归属定期刷新。启动时间轴从打开请求开始，第一份读数在系统返回 PID 后采集，峰值为已采样数据中的最大值。
- 进程归属来自经 PID、UID、启动时间和可执行路径复核的进程树。系统 WebKit 服务还可经资源组匹配归属。资源组使用可选的 XNU 私有 libproc 查询，失败时回退到进程树，并显示归属未确认或清单不完整。若其他运行 App 共享资源组，资源组匹配降级。未归属的进程不进入总量。[XNU 资源组说明](https://github.com/apple-oss-distributions/xnu/blob/main/doc/observability/coalitions.md) · [XNU 接口定义](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/proc_info_private.h)
- 录制器只采样，不终止目标进程，不读取目标的堆内容。Go 堆分析和 Safari Web Inspector 可以作为单独的调试步骤。

## 构建

使用 macOS 13 或更高版本运行，用 Xcode 的 Swift 6 工具链构建。Swift、AppKit 与原生 libproc，无第三方包，无需安装依赖。采样在串行后台队列上执行，内存图用 AppKit 绘制。

```sh
swift test
./Scripts/build-app.sh
open dist/Mibivu.app
```

默认构建本机架构并 ad-hoc 签名。若同时需要 Intel 和 Apple Silicon，运行 `MIBIVU_UNIVERSAL=1 ./Scripts/build-app.sh`。图标来源和命名筛选见 [设计记录](Assets/DESIGN.md)。

## 许可证

Mibivu 采用 [MIT 许可证](LICENSE)。
