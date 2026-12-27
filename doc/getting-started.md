# 安装与设备接入

PhonePilot 支持独立运行和接入 Codex 两种方式。独立运行时，Mac 应用提供实时预览和鼠标操作。接入 Codex 时，安装脚本额外部署命令行客户端并注册 MCP 服务，设备连接和控制授权仍由 Mac 应用管理。

## 运行条件

USB 视频和蓝牙输入分别建立连接。Mac 端的控制授权同时管理设备输入、界面文字识别和视频导出。不同使用场景的接入条件如下。

| 使用场景                                | USB 视频 | 蓝牙配对 | 允许控制 | 辅助触控 |
| --------------------------------------- | -------- | -------- | -------- | -------- |
| 查询连接状态                            | 无需     | 无需     | 无需     | 无需     |
| 在 Mac 窗口预览                         | 需要     | 无需     | 无需     | 无需     |
| 读取界面文字或导出视频                  | 需要     | 需要     | 需要     | 无需     |
| 发送快捷键或文本                        | 需要     | 需要     | 需要     | 无需     |
| 通过鼠标或 Codex 点击、长按、拖动或滚动 | 需要     | 指针就绪 | 需要     | iPhone 需要，iPad 可选 |

项目面向 macOS 14 及以上的 Mac，移动设备使用 iOS 26 或 iPadOS 26 及以上系统。输入控制依赖 Mac 的低功耗蓝牙外设能力。iPhone 或 iPad 端无需安装 App、签名 WebDriverAgent、开启开发者模式或启用 UI 自动化。

## 应用安装

<a id="release"></a>
### 安装发布包

在 Releases 页面下载同一版本的 `.zip` 和 `.zip.sha256` 文件。在下载目录中执行 `shasum -a 256 -c 文件名.zip.sha256`，将文件名替换为实际下载的校验文件名。确认校验通过后解压，将 `PhonePilot.app` 放入当前用户的 `~/Applications/` 目录。该目录不存在时可先创建。

发布包包含 Apple 芯片和 Intel 两种架构，采用临时签名，未经 Apple 公证。若 macOS 拦截启动，可使用下方源码构建方式。更换应用标识时，请先退出旧版，将旧应用移至其他位置。首次启动新版时，系统可能重新询问相机和蓝牙权限。

仅在首次注册 Codex 服务时执行以下命令。此方式直接使用包内客户端，无需 Swift 工具链。

```bash
codex mcp add phone_pilot -- "$HOME/Applications/PhonePilot.app/Contents/MacOS/phonectl" mcp
codex mcp get phone_pilot
```

已有同名服务时，先检查注册路径。若原配置使用独立客户端，升级应用时也应同步升级该客户端。安装方式切换前，请确认原配置可以移除，再用 `codex mcp remove phone_pilot` 注销旧服务。

### 1. 检查源码构建环境

项目使用 Swift Package Manager 构建，要求 Swift 5.10 及以上版本，无外部 Swift 包依赖。可通过以下命令检查本机工具链。

```bash
xcode-select -p
swift --version
```

未安装 Command Line Tools 时，执行 `xcode-select --install` 并按系统提示完成安装。后续脚本均在仓库根目录执行。

### 2. 选择安装方式

**[1] 接入 Codex**

[安装脚本](../script/install.sh) 依次构建 Release 版本、完成本机临时签名、启动应用、安装独立客户端并注册 MCP 服务。执行前需确保终端可以访问 Codex CLI。

```bash
command -v codex
./script/install.sh
codex mcp get phone_pilot
```

服务名已存在时，脚本会核对客户端路径。若同名服务指向其他程序，脚本停止注册，保留原有配置。

**[2] 独立运行**

仅使用 Mac 预览和鼠标操作时，直接安装应用即可。该方式不依赖 Codex CLI，也不会注册 MCP 服务。

```bash
./script/build_and_run.sh install
```

应用包内已包含 `phonectl`。后续接入 Codex 时，可单独执行 `./script/install_connector.sh` 安装独立客户端。

### 3. 核对安装结果

| 安装项       | 默认位置或配置                                                                     |
| ------------ | ---------------------------------------------------------------------------------- |
| macOS 应用   | `~/Applications/PhonePilot.app`                                                    |
| 应用内客户端 | `~/Applications/PhonePilot.app/Contents/MacOS/phonectl`                            |
| 独立客户端   | `~/Library/Application Support/PhonePilot/bin/phonectl`                            |
| MCP 服务     | 服务名为 `phone_pilot`，传输方式为 `stdio`，启动命令为独立客户端路径，参数为 `mcp` |

应用启动后可先查询设备状态。该命令在未连接设备时也能执行，返回值包含权限和连接检查结果，不包含屏幕文字。

```bash
"$HOME/Applications/PhonePilot.app/Contents/MacOS/phonectl" status
```

<a id="permissions"></a>
## 设备接入与权限配置

通过 Mac 主窗口的“权限与连接”或 Command + 逗号打开连接检查面板。面板按设备状态自动更新，Mac 权限被拒绝时可通过“打开设置”进入对应配置页。

### 1. 接入 USB 视频

使用支持数据传输的 USB-C 线连接一台 iPhone 或 iPad，解锁后保持屏幕亮起。Mac 询问配件连接权限时选择“允许”。iPhone 或 iPad 出现“要信任此电脑吗”时，核对 Mac 后完成确认。

已信任的设备通常不会重复弹窗。面板中的“USB 屏幕视频”显示“画面正常”，且预览随设备界面同步更新时，视频接入完成。若面板显示“已信任，正在恢复视频”，请按 [USB 视频诊断](troubleshooting.md#usb) 检查采集状态。

### 2. 配置权限与蓝牙

| 检查项          | 配置入口                                        | 用途与验证方式                                                                           |
| --------------- | ----------------------------------------------- | ---------------------------------------------------------------------------------------- |
| Mac 相机        | 系统设置 → 隐私与安全性 → 相机                  | 允许 PhonePilot 读取外部设备屏幕视频。授权后如未生效，重新打开应用                        |
| Mac 蓝牙        | 系统设置 → 蓝牙，系统设置 → 隐私与安全性 → 蓝牙 | 打开系统蓝牙并允许 PhonePilot 访问，面板应显示“已允许”                                   |
| iPhone 或 iPad 蓝牙     | 设置 → 蓝牙                                     | 选择 PhonePilot 或对应的 Mac 名称，核对两端配对提示。完成后面板应显示“已连接”            |
| iPhone 或 iPad 辅助触控 | 设置 → 辅助功能 → 触控 → 辅助触控               | iPhone 需要开启。iPad 可先使用系统指针，若无响应再开启。状态显示“暂未读到”时，按 [辅助触控状态判断](troubleshooting.md#touch) 核实 |

iPad 原生支持 [蓝牙鼠标和触控板](https://support.apple.com/zh-cn/108938)。指针能否点击、拖动取决于设备和应用对输入的支持。使用辅助指针时可参考 [Apple 辅助触控设置](https://support.apple.com/zh-cn/111775)。

需要通过 Tab 移动焦点时，可在 iPhone 或 iPad 的“设置 → 辅助功能 → 键盘与键入 → 全键盘控制”中启用键盘导航。全键盘控制和辅助触控分别管理键盘焦点与指针操作，互不替代。

### 3. 授权控制

换机时，先暂停控制并断开原设备的蓝牙和 USB，再接入目标设备。仅更换数据线可能让视频和输入分属两台设备。

PhonePilot 无法自动确认 USB 和蓝牙连接是否来自同一台 iPhone 或 iPad。授权前在设备上切换页面，确认 Mac 预览同步变化，再核对蓝牙配对设备。连接多台设备时，仅保留目标 iPhone 或 iPad。

Mac 相机、Mac 蓝牙、USB 屏幕视频和 iPhone 或 iPad 蓝牙四项均就绪后，可在主窗口点击“允许控制”。辅助触控关闭时仍可使用键盘。指针操作还需确认 `pointerReady` 和设备端的辅助触控状态。授权后使用 `iphone_hover` 在预览空白处核对落点，方向相反时按 [横屏坐标映射](controls.md#orientation) 调整。

## 连接验证

| 验证项   | 操作                                             | 预期结果                                      |
| -------- | ------------------------------------------------ | --------------------------------------------- |
| 视频预览 | 在 iPhone 或 iPad 上切换页面                             | 预览同步更新，`live` 为 `true`                |
| 设备控制 | 允许控制后，在预览中点击目标控件                 | 真机响应点击，预览同步更新                    |
| MCP 接入 | 在新 Codex 会话中指定 `phone_pilot` 查询设备状态 | 返回 `iphone_status` 的结果，状态与主窗口一致 |
| 人工接管 | 在 PhonePilot 前台按 Esc                         | 主窗口恢复“仅预览”，`enabled` 为 `false`      |

蓝牙短暂中断时请保持 USB 连接。原设备在 60 秒内恢复蓝牙订阅且视频持续有效时，应用自动恢复控制。应用重启、USB 断开、等待超时或视频过期后，需要重新授权。后续可直接启动已安装应用，也可由 `iphone_status` 拉起应用。更新与卸载见 [应用维护](development.md#maintenance)。
