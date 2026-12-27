# PhonePilot

PhonePilot 是一款在 macOS 上通过实时视频控制 iPhone 或 iPad 的工具。用户可以在 Mac 的实时预览窗口中直接操作设备，也可以在 Codex 会话中提交任务，查看执行过程并随时接管设备。

应用通过 USB 采集屏幕视频，使用低功耗蓝牙发送键盘和指针输入，并将设备操作能力封装为 MCP 工具供 Codex 调用。iPhone 或 iPad 端无需安装应用、开启开发者模式或配置快捷指令。

![PhonePilot 总体架构。iPhone 或 iPad 通过 USB 向 Mac 传输视频，PhonePilot 向 Codex 返回识别结果，并将操作指令转换为蓝牙输入。](doc/assets/connection.webp)

## 主要能力

| 场景       | 能力                                                                  |
| ---------- | --------------------------------------------------------------------- |
| 屏幕预览   | 实时显示 iPhone 或 iPad 屏幕，适配横竖屏切换，按窗口尺寸等比缩放              |
| 设备操作   | 支持点击、长按、连续拖动、滚轮、快捷键、文本输入和返回主屏幕              |
| Agent 协作 | 通过 MCP 向 Codex 提供设备状态查询、界面文字识别和输入控制能力        |
| 视频输出   | 通过命令行输出 H.264 视频流或供本地程序直接读取的 BGRA 像素流               |
| 人工接管   | 用户可在 Mac 端暂停控制。蓝牙短暂中断时停止输入，原设备重连后自动恢复 |

## 系统架构

PhonePilot 采用 Swift 开发，使用 Swift Package Manager 管理构建目标。macOS 应用统一维护设备连接和控制会话，鼠标与 Codex 共用相同的控制权限和输入通道。

| 模块                                | 主要职责                                                             |
| ----------------------------------- | -------------------------------------------------------------------- |
| [`PhonePilot`](Sources/PhonePilot/) | 管理设备连接、实时预览、文字识别、视频编码和蓝牙输入                 |
| [`phonectl`](Sources/phonectl/)     | 提供 CLI 和基于标准输入输出的 MCP 服务，通过 Unix 套接字访问本机应用 |
| [`StreamCore`](Sources/StreamCore/) | 定义本机通信协议，提供参数校验、设备状态判断和预览坐标换算能力       |

应用基于 AppKit 构建预览窗口，通过 CoreMediaIO 和 AVFoundation 发现设备并采集视频，使用 CoreBluetooth 发送蓝牙输入。Vision 按需识别画面中的文字和坐标，供 Codex 调用。需要逐帧分析画面时，本地程序可通过 [`phonectl video`](doc/api.md#video) 读取 H.264 视频流。需要直接分析像素时，使用 `phonectl video --local` 可省去 H.264 编解码。

## 执行链路

1. **检查设备**　Codex 通过 `iphone_status` 查询视频、蓝牙和控制授权状态。
2. **定位目标**　PhonePilot 通过 `iphone_observe` 返回当前画面的文字、置信度和位置。
3. **发送输入**　Codex 根据任务和当前界面选择输入方式，PhonePilot 通过蓝牙将操作发送至 iPhone 或 iPad。
4. **核对结果**　Codex 将输入完成时的帧号 `after` 传给下一次观察请求，根据更新后的画面判断操作是否生效。

输入时序、识别超时和转屏处理见 [MCP 工具与命令行接口](doc/api.md#observe)。

## 快速开始

### 1. 准备环境

| 环境      | 要求                                                            |
| --------- | --------------------------------------------------------------- |
| Mac       | macOS 14 及以上，发送输入时需支持低功耗蓝牙外设模式             |
| iPhone 或 iPad | 目标系统为 iOS 26 或 iPadOS 26 及以上，使用支持数据传输的 USB-C 线连接       |
| 构建工具  | 仅源码构建需要 Swift 5.10 及以上，安装 Command Line Tools 即可 |
| Codex CLI | 注册 MCP 服务时需要，仅使用 Mac 应用时可跳过                    |

### 2. 安装应用

可从仓库的 Releases 页面下载适用于 Apple 芯片和 Intel Mac 的通用包。解压后，将 `PhonePilot.app` 放入 `~/Applications/`。发布包采用临时签名，未经 Apple 公证。校验和 Codex 配置见 [安装发布包](doc/getting-started.md#release)。

如需从源码安装，在仓库根目录执行以下命令，构建并启动 PhonePilot，同时注册 `phone_pilot` 服务。

```bash
./script/install.sh
codex mcp get phone_pilot
```

应用安装到 `~/Applications/PhonePilot.app`。仅需本地预览和鼠标操作时，可单独执行 `./script/build_and_run.sh install`。

### 3. 连接设备

1. 允许 PhonePilot 访问 Mac 相机和蓝牙。连接数据线并解锁 iPhone 或 iPad，出现配件或信任提示时按系统要求确认。已信任的设备无需重复操作。
2. 在 iPhone 或 iPad 的“设置 → 蓝牙”中选择 PhonePilot 或对应的 Mac 名称，完成配对。iPhone 需要在“设置 → 辅助功能 → 触控 → 辅助触控”中开启指针操作。iPad 可先使用系统指针，点击无响应时再开启辅助触控。
3. 核对 USB 预览和蓝牙配对指向同一台 iPhone 或 iPad，在 Mac 主窗口点击“允许控制”。

仅预览屏幕无需蓝牙配对，键盘输入无需开启辅助触控。设备状态及权限配置可在主窗口的“权限与连接”中查看。

### 4. 操作与接管

授权后，可直接用鼠标操作预览画面，也可在新的 Codex 会话中通过 `phone_pilot` 控制 iPhone 或 iPad。执行期间，Mac 窗口持续显示设备画面。

接管前，请在 PhonePilot 前台按 Esc 或点击“暂停并接管”。直接触碰 iPhone 或 iPad 不会自动暂停控制。

允许控制期间，同一 macOS 账户下的其他进程也可访问本机接口，识别出的文字可能进入 Codex 会话。处理敏感内容前应先暂停控制。详见 [权限与数据访问范围](doc/architecture.md#privacy)。

## 文档导航

| 主题                                         | 文档内容                                             |
| -------------------------------------------- | ---------------------------------------------------- |
| [安装与设备接入](doc/getting-started.md)     | 安装方式、权限配置、USB 视频接入与蓝牙配对           |
| [设备操作与人工接管](doc/controls.md)        | 鼠标操作、键盘输入、横屏校正与控制权切换             |
| [系统架构与核心链路](doc/architecture.md)    | 模块职责、视频采集、输入控制、会话恢复与数据访问范围 |
| [MCP 工具与命令行接口](doc/api.md)           | 工具参数、状态字段、帧号校验与视频输出        |
| [按需使用应用技能](doc/skills.md)            | 技能的发现、加载、安装与维护                         |
| [连接诊断与故障排查](doc/troubleshooting.md) | 视频中断、蓝牙连接、指针定位、响应延迟与接口异常     |
| [构建、测试与维护](doc/development.md)       | 工程结构、本地调试、离线检查、真机验证与版本更新     |
