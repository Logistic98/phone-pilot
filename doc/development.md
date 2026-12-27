# 构建、测试与维护

PhonePilot 使用 Swift Package Manager 管理构建目标。最低部署版本、Swift 工具版本及目标依赖以 [Package.swift](../Package.swift) 为准。应用打包、签名、安装及验证由仓库根目录的 [`script/`](../script/) 统一管理。

## 工程结构

| 目录                                           | 职责                                            | 主要入口                                                                                                                                    |
| ---------------------------------------------- | ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| [`Sources/PhonePilot`](../Sources/PhonePilot/) | macOS 主应用、设备连接、视频处理和输入控制      | [应用入口](../Sources/PhonePilot/main.swift)、[会话管理](../Sources/PhonePilot/Live.swift)、[命令处理](../Sources/PhonePilot/Control.swift) |
| [`Sources/phonectl`](../Sources/phonectl/)     | CLI、MCP 服务、本机通信客户端和辅助触控状态探测 | [命令行入口](../Sources/phonectl/main.swift)、[工具定义](../Sources/phonectl/MCP.swift)                                                     |
| [`Sources/StreamCore`](../Sources/StreamCore/) | 通信协议、参数校验、连接检查和坐标换算          | [通信协议](../Sources/StreamCore/Protocol.swift)、[状态判断](../Sources/StreamCore/ConnectionChecks.swift)                                  |
| [`Tests`](../Tests/)                           | 核心逻辑、合成视频与技能的离线测试              | [核心检查](../Tests/StreamCoreTests/main.swift)、[视频检查](../Tests/Video/main.swift)、[技能测试](../Tests/Skills/)                       |
| [`skills`](../skills/)                         | 按需加载的应用操作说明、参考资料与运行脚本      | [技能维护](skills.md) |
| [`Resources`](../Resources/)                   | 应用标识、权限说明和多尺寸图标                  | [Info.plist](../Resources/Info.plist)                                                                                                       |

## 本地构建与运行

在仓库根目录执行以下命令，默认生成经过本机临时签名的 Release 包 `dist/PhonePilot.app`，不启动应用。构建和安装脚本会检查可执行文件是否含有本机用户目录或项目路径。

```bash
./script/build_and_run.sh build
```

省略 `build` 参数可在打包后启动应用。需要调试符号时显式选择 Debug 构建。调试包和 `.build/` 缓存可能含有本机路径，仅供本地使用。

```bash
CONFIGURATION=debug ./script/build_and_run.sh
```

同一 macOS 账户下只允许一个主应用实例。调试前需退出已安装版，再从 `dist/` 启动调试版。命令行客户端默认连接当前运行的实例，未发现实例时，`status` 会尝试启动已安装版。

```bash
dist/PhonePilot.app/Contents/MacOS/phonectl status
```

## 离线验证

核心检查、视频编码、MCP 工具定义和技能测试均可在未连接 iPhone 或 iPad 时验证。运行全部技能测试时，在仓库根目录执行 `python3 -B -m unittest discover -s Tests/Skills`。

### 1. 核心逻辑与应用资源

```bash
./script/check.sh
```

[核心检查脚本](../script/check.sh) 构建 Release 版本并运行 `Checks` 可执行目标，随后校验 Info.plist、图标规格、脚本语法以及应用与 MCP 服务的版本一致性。该目标不依赖 XCTest。部分 Command Line Tools 环境会输出 SwiftPM 无法定位 XCTest 平台路径的警告，需结合实际构建结果、检查输出及退出码判断。

### 2. 视频编码与分辨率切换

```bash
./script/check_video.sh
```

[视频检查脚本](../script/check_video.sh) 使用 VideoToolbox 编码合成画面，通过 `ffprobe` 解码并核对帧数和分辨率。预期依次输出 12 帧 360 × 720、12 帧 720 × 360 和 12 帧 360 × 720 的画面。检查还覆盖蓝牙短暂中断后的码流恢复，以及读取端短暂停顿后的连续解码。低延迟模式另行检查缩放、帧率限制和转屏后能否立即解码。脚本还会延迟确认第一帧，检查阻塞时是否只保留一帧，恢复后能否连续解码。模拟蓝牙设备会短暂或持续拒收松开报告，用于检查重试、超时和重复按下。本机像素流检查覆盖 BGRA 帧头、行长度、转屏、缓冲池复用及静止画面降频。该检查需要本机可执行 `ffprobe`，应用运行不依赖 FFmpeg。

本机像素流还覆盖 4∶3 的 iPad 画面。输入在 1200 × 1600 和 1600 × 1200 之间切换时，输出应依次为 480 × 640、640 × 480 和 480 × 640。脚本同时模拟高频转向、过期指令、横屏指针反转和连续动作间的条件切换。停滞检测测试通过一对本地套接字连接客户端和控制器，验证中断拖动后会释放按键并保留控制会话。

### 3. MCP 工具定义

```bash
swift build -c release --product phonectl
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | .build/release/phonectl mcp
```

响应中的 `result.tools` 应包含 13 个 `iphone_` 工具。核对工具名称、必填参数和参数范围时，以 [MCP.swift](../Sources/phonectl/MCP.swift) 和 [接口文档](api.md) 为准。该请求只读取工具定义，不触发设备输入。

## 真机验证

离线检查覆盖本机逻辑和模拟视频处理。USB 设备发现、蓝牙配对、指针映射及应用响应仍需在真机环境中验证。验证前按照 [安装与设备接入](getting-started.md) 完成连接，确认预览与配对设备一致。

| 验证场景     | 验证步骤                                       | 通过条件                                           |
| ------------ | ---------------------------------------------- | -------------------------------------------------- |
| 仅预览       | 保持未授权状态，在预览内点击并查询设备状态     | 设备无输入，状态可查，文字观察与视频导出受限       |
| 鼠标点击     | 允许控制后，在预览中点击目标控件               | 真机响应与预览中的点击位置一致                     |
| 操作反馈     | 将输入返回的 `after` 传给 `iphone_observe`     | 返回的 `ocrFrame` 大于 `after`，识别内容与真机一致 |
| 横竖屏切换   | 在支持旋转的应用内转屏，重新读取文字并验证落点 | 窗口适配新画面，文字坐标与点击位置一致             |
| 人工接管     | 在 PhonePilot 前台按 Esc                       | 输入停止，外部视频流结束，预览保留                 |
| 蓝牙短暂断连 | 保持 USB 视频有效，等待原设备在 60 秒内重连    | 输入停止，订阅恢复后自动允许控制，旧输入不重放     |
| 取消重连     | 在重连期间按 Esc，再恢复蓝牙                   | 仅保留预览，不再自动恢复控制                       |
| 切换设备 | 暂停控制，断开原设备的蓝牙和 USB，再连接另一类设备 | 设备类型和分辨率更新，旧授权失效，重新授权后核对指针落点 |
| USB 重连     | 在无敏感操作时断开并重新接入 USB               | 预览恢复，控制权限保持关闭                         |

## 生成发布包

先完成离线验证，再执行 `./script/package_release.sh`。脚本在临时目录分别构建 arm64 和 x86_64 版本，合并两个架构的应用和命令行工具，校验签名后在 `dist/` 生成通用 ZIP 包及 SHA-256 校验文件。打包时只复制必要的应用资源，不读取本机安装目录。

<a id="maintenance"></a>
## 应用更新与卸载

| 更新范围          | 执行命令                            | 影响范围                                                                                                      |
| ----------------- | ----------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| 完整安装          | `./script/install.sh`               | 重新构建应用和独立客户端，检查 MCP 注册                                                                       |
| 仅更新应用        | `./script/build_and_run.sh install` | 更新应用及包内客户端，保留独立客户端                                                                          |
| 仅更新 MCP 客户端 | `./script/install_connector.sh`     | 更新独立客户端并检查服务配置，不更新应用内的状态探测程序                                                      |
| 重新生成图标      | `swift script/make_icon.swift`      | 根据 [绘图脚本](../script/make_icon.swift) 生成多尺寸图标，随后执行资源检查并同步 [文档图标](assets/icon.png) |

更新前应暂停正在执行的任务。若本机通信接口同时发生变化，应用和独立客户端需要同步更新。重新签名后，macOS 可能要求重新确认相机和蓝牙权限。更新 MCP 配置后，在新的 Codex 会话中检查工具列表。

卸载时先暂停控制并退出应用。已注册 MCP 服务的环境，先执行 `codex mcp get phone_pilot` 核对客户端路径，确认后执行 `codex mcp remove phone_pilot`。随后在访达中移除 `~/Applications/PhonePilot.app` 和 `~/Library/Application Support/PhonePilot`。不再使用该配对时，可在 iPhone 或 iPad 蓝牙设置中忽略对应设备。

## 参考资料

- Apple [AVCaptureDevice](https://developer.apple.com/documentation/avfoundation/avcapturedevice/)
- Apple [辅助触控与指针设备](https://support.apple.com/zh-cn/111775)
