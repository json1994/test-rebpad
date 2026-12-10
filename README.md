# RePad V0.1

RePad 是一款面向 iPhone 的通用 PC 游戏串流工具。游戏运行在用户自己的 Windows 电脑上。手机接收实时音视频，通过虚拟摇杆、自定义触控键位和可操作的局部放大画面，让 PC 游戏更适合在小屏幕上进行手动操作。

## 三大引擎

| 引擎 | 职责 | V0.1 技术方向 |
| --- | --- | --- |
| Streaming Engine（串流引擎） | PC 采集、编码、音视频传输和 iOS 解码显示 | 保留 Sunshine 串流能力和原版 Moonlight 兼容性 |
| Control Engine（操作引擎） | 触控映射、键鼠事件、后端路由和按键状态管理 | 二次开发 Sunshine 的 Windows 输入层，保留原软件输入，验证独立 USB HID 后端 |
| Region Engine（画面重组引擎） | 局部裁剪、放大、布局及触控坐标回映 | iOS 端用 UIKit、VideoToolbox 和 Metal，单路视频解码后复用同一帧 |

## 当前阶段

- **已确定。** Windows 主机与原生 iOS 客户端的架构。手机只连接 Sunshine 或其 RePad 分支。原版 Moonlight 用于基线测试，最终由自研 iOS 客户端提供触控布局和画面重组。
- **当前 P0。** 用原版 Sunshine 和 Moonlight 在局域网验证键鼠输入，再在普通 Windows 应用和自研测试程序中验证候选后端。可点击的局部放大属于首版 MVP，排在操作引擎 POC 之后。
- **候选。** CH9329 成品模块优先用于硬件预研。可编程 USB HID 外设和自研 VHF 驱动保留为候选。上游付费虚拟 HID 单独评估。
- **待验证。** 输入完整性、延迟、坐标精度、断线释放、具体应用兼容性及发布条件。AutoHotkey「鼠标可移动、点击未生效」仅为用户报告，复现及原因判定待完成。

测试限自有或获明确授权的主机、应用和账号。涉及游戏时，以运营方允许的方式开展真人手动操作。硬件和虚拟 HID 在系统中可用，并不能保证游戏接受或允许使用。

## 文档索引

| 文档 | 内容 |
| --- | --- |
| [RePad-PRD.md](RePad-PRD.md) | 产品需求、首版范围、使用流程、合规边界 |
| [RePad-Technical-Design.md](RePad-Technical-Design.md) | Sunshine 二开、iOS 渲染、输入后端、坐标映射、许可证 |
| [RePad-POC.md](RePad-POC.md) | 验证顺序、用例、指标、测试记录表和阶段决策 |
