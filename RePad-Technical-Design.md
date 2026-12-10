# RePad 技术设计 V0.1

## 整体架构

```text
音视频  Windows 桌面 → RePad-Host（Sunshine 分支）→ Moonlight / RePad-iOS
控制    手机真人触控 → GameStream 兼容输入 → RePad-Host → 所选 Windows 键鼠后端
画面    RePad-iOS 解码帧 → 主画面 + 局部区域 → UIKit 触点回映 → 同一控制会话
```

**已确定。** 沿用 Sunshine 的配对、音视频会话、主机采集和编码及输入协议解析。硬件由 RePad-Host 在 Windows 侧访问，手机侧沿用同一串流会话。Windows 输入后端独立管理，默认保留上游的软件键鼠路径。原版 Moonlight 是兼容性基线。

**待验证。** Sunshine 固定版本、后端接入点、具体外设和驱动、客户端串流代码的复用方式、iOS 最低系统版本、分发方案。

## Windows 主机与 Moonlight 兼容

- **串流引擎**复用 Sunshine 在 Windows 上的画面采集和硬件编码。DXGI／Windows Graphics Capture 及 NVENC／AMF／QSV 等能力按固定上游版本与目标 GPU 验证。保留音频、视频、控制通道及已有配对流程。
- **二开范围。** 从 Sunshine 的 `src/input.cpp` 和 `src/platform/windows/input.cpp` 跟踪输入解析、平台调用和会话结束处理。锁定 tag／commit 后确认扩展点，以 C++ 小范围接入独立后端。设备枚举、配置、错误状态和日志留在 Windows 用户态，必要时扩展 Sunshine Web UI。保留与上游行为对照的构建。 [Sunshine 输入解析](https://github.com/LizardByte/Sunshine/blob/master/src/input.cpp) · [Windows 输入实现](https://github.com/LizardByte/Sunshine/blob/master/src/platform/windows/input.cpp)
- **协议回归。** 在同一台主机用原版 Moonlight 分别连接上游 Sunshine 和 RePad 构建，比较 PIN 配对、启动／退出、音视频和键鼠输入。确认客户端模式确实发送所测的绝对或相对输入。保留原有手柄行为并做回归，手柄扩展留待单独评估。

## 操作引擎与后端

统一模型至少覆盖键盘按下／释放、鼠标按钮按下／释放、绝对位置、相对位移、滚轮和会话释放。后端报告能力、连接状态及错误，按配置明确选择。触控层按触点跟踪状态，同一键由多个触点持有时，等最后一个触点结束再释放。后端按序处理按键边沿及点击前的位置，允许在保持语义的范围内合并连续移动事件。

| 后端 | 定位 | 需要验证或处理 |
| --- | --- | --- |
| Sunshine 原软件路径 | 通用桌面基线，保留上游配置和 Windows 输入方式 | 记录实际输入路径，输入类型与应用行为逐项验证 |
| CH9329 成品模块 | 首选硬件 POC 候选，串行通信与标准 USB HID | 具体成品接口、官方协议、绝对／相对模式、多键、断链或主机异常时能否清除按住状态、商用条款和供货 |
| 可编程 USB HID 外设 | ESP32-S3、RP2040／RP2350 等后续候选。优先 USB 直连，评估 CDC／厂商接口与 HID 复合设备 | 自研固件、通信接口、设备标识、热插拔和复位、固件维护、硬件认证。无线接口待独立评估 |
| 自研 VHF | 纯软件候选，Windows 内核态 HID source driver。网络、配对、映射和输入授权由用户态处理 | WDK／KMDF、ARM64／x64 构建、访问控制、签名、安装卸载、休眠恢复、系统稳定性和长期维护 |
| 上游 Virtual HID Driver／Broker | 可选的官方对照，按对应版本获取授权 | Sunshine 本体及普通串流、软件键鼠可先验证。按上游说明，Windows 上由该驱动／Broker 提供的虚拟设备需要有效付费机器许可，记录启用与回退情况 |

VHF 为 Windows 提供虚拟 HID 输入机制。系统枚举设备、测试程序收到输入、目标应用接受输入、运营方允许使用，是四项独立判断。CH9329、标准 USB HID 和 VHF 的游戏兼容性均待验证。 [Microsoft VHF](https://learn.microsoft.com/en-us/windows-hardware/drivers/hid/virtual-hid-framework--vhf-) · [WCH CH9329](https://www.wch.cn/products/CH9329.html) · [Sunshine 故障排查](https://docs.lizardbyte.dev/projects/sunshine/latest/md_docs_2troubleshooting.html)

### 状态管理

- 输入来自已配对且有控制权限的活动会话。后端端口及驱动接口仅向授权的本机进程开放，日志记录事件类型、计数和故障，避免记录用户输入内容。
- 客户端触控取消、切后台或主动断开时释放会话持有的输入。主机发现连接结束或超时也主动清理，防止客户端的释放消息丢失。休眠、设备拔插和后端故障时停止接受该会话的输入，清理待发送事件。
- 主机进程崩溃后，外设仍可能维持按下状态。候选外设需要实测接收侧超时、复位或等效释放机制。恢复前完成中性状态确认，重连不重放旧按键。后端不可用时向用户显示错误，切换前先清理状态，避免两个后端同时输出。
- 自研驱动选定后，按目标 Windows 版本和分发渠道确认签名及认证流程。生产环境保留 Windows 的代码完整性和安全配置。 [Microsoft 驱动签名选项](https://learn.microsoft.com/en-us/windows-hardware/drivers/dashboard/driver-signing-offerings)

## iOS 客户端与画面重组

- **连接与 UI**采用 Swift 和 UIKit，负责设备列表、配对、多点触控、键位编辑和区域浮窗。连接凭证存 Keychain。布局采用带版本号的 Codable／JSON，SQLite 或文件存储待选。
- **解码与渲染。** 每路视频用 VideoToolbox 解码到 `CVPixelBuffer`，经 `CVMetalTextureCache` 取 Metal 纹理，在 `MTKView` 合成主画面和各局部区域。同一帧供各区域采样。用实机验证低延迟显示、像素格式和色彩转换、帧投递、内存与发热。 [Apple VideoToolbox](https://developer.apple.com/documentation/videotoolbox/vtdecompressionsession-api-collection) · [Apple CVMetalTextureCache](https://developer.apple.com/documentation/corevideo/cvmetaltexturecache)
- **区域模型**使用 `id`、名称、归一化源矩形 `sourceRect`、手机布局矩形 `displayRect`、透明度、可见性、是否交互及层级。MVP 先实现一个可交互浮窗，给多区域、全屏、常驻镜像和分屏预留同一数据模型。
- **坐标回映。** 渲染与命中测试共享同一变换。按可见层级选中可交互区域，去掉安全区偏移、黑边和宽高比填充，应用旋转和缩放的逆变换，得到源区域内的比例坐标。把比例映射到原始视频，再用采集区域、缩放和显示器原点映射到主机输入坐标。取整规则与协议边界统一，命中黑边时丢弃触点。拖动沿用触点开始时选定的区域，取消时释放鼠标。
- **内容限制。** 放大只采样已有像素。源面板被遮挡、移动或随游戏的 UI 缩放重排时会影响可用性。保留手动显隐和重新框选。分辨率、方向或采集源变化时，更新变换后再接受触控。

## 工程与许可证

计划按 `RePad-Host`（Sunshine 分支）、`RePad-iOS`（客户端）、`RePad-Lab`（测试工具）组织。验证后视选型引入 `RePad-Hardware` 或 `RePad-Driver`。Android 后续规划。

| 组件 | 已查阅的上游信息 | 分发前要确认 |
| --- | --- | --- |
| Sunshine | 仓库公布 GPL v3 许可证文本 | 锁定版本、核对文件级声明及依赖。分发二开产物时，按适用条款保留声明和许可证，标明修改并以合规方式提供对应源代码、构建材料等 |
| Moonlight iOS、moonlight-common-c | 两个上游仓库均标注 GPL-3.0 | 区分原版客户端测试、设计参考和实际拷贝／链接。复用 GPL 代码前确定覆盖范围、源码交付方式及 App Store 分发条件。若计划闭源分发，先完成授权审查再决定客户端实现方式 |
| libvirtualhid、上游付费 Virtual HID Driver／Broker | 组件与驱动服务各有授权条款 | 分别核对固定版本的开源库条款、付费机器授权及再分发权。原型使用许可与打包交付权分别确认 |
| 自研驱动、固件和硬件 | 最终选型与许可待定 | 核查移植示例、SDK、固件依赖、供应商条款、USB 标识和目标市场认证。RePad 各独立组件的许可证待确定 |

分发前按实际依赖、链接方式及交付形式维护许可证清单，并核对目标市场及商店规则。具体游戏的远程输入许可单独向运营方确认。 [Sunshine LICENSE](https://github.com/LizardByte/Sunshine/blob/master/LICENSE) · [Moonlight iOS](https://github.com/moonlight-stream/moonlight-ios) · [moonlight-common-c](https://github.com/moonlight-stream/moonlight-common-c) · [libvirtualhid](https://github.com/LizardByte/libvirtualhid) · [Apple 审核指南](https://developer.apple.com/app-store/review/guidelines/)
