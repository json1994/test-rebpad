# RePad Desktop

跨平台（macOS / Windows）桌面主机控制台，负责：
- 一键启动/停止/守护 `RePad-Host`（Sunshine + CH9329F 硬件 HID 引擎）
- 实时监测 CH9329F 串口与硬件 HID 状态
- 管理 4 位预设 PIN（热更新生效、连续 5 次失败自动锁定 60 秒）与扫码配对二维码
- 系统托盘常驻、查看已信任设备与实时主机日志

## macOS 编译与打包独立安装包

```bash
cmake -S . -B build -G Ninja -DCMAKE_PREFIX_PATH=/opt/homebrew/opt/qtbase
ninja -C build
./package_macos.sh
```

打包产物位于 `dist/`：
- `dist/RePadDesktop.app`（内嵌 `Sunshine.app` 与全部 Qt6 / OpenSSL / miniupnpc 动态库，零 Homebrew 依赖）
- `dist/RePadDesktop-macOS-arm64.dmg`（可直接拷到其他 Apple Silicon Mac 拖拽安装）

## 在另一台 Mac 上首次运行

1. 打开 `RePadDesktop-macOS-arm64.dmg`，将 `RePadDesktop.app` 拖进 `Applications`。
2. 首次打开若系统提示未公证，在终端执行一次：
   ```bash
   xattr -cr /Applications/RePadDesktop.app
   ```
3. 插入 CH9329F 硬件模块（参数已永久保存在芯片内，免驱即插即用），在系统弹窗中授予 **屏幕录制** 权限即可。
