# RePad-Lab (CH9329F 验证套件)

无第三方依赖（macOS 下直接复用 Python 标准库 `termios` 与 CoreGraphics `ctypes`），用于执行 RePad POC 002 硬件验证，并作为后续 Mac / Windows 控制桥接的干净参考实现。

## 文件说明

- [ch9329.py](ch9329.py)：CH9329 / CH9329F 状态化串口驱动（支持 115200 波特率、8 修饰键 + 6 键无冲、绝对坐标 `0..4095`、相对位移自动分包、滚轮及退出自动释放）。
- [macos_probe.py](macos_probe.py)：macOS CoreGraphics 读回工具，用于测量光标实际落点误差及按键/鼠标按住状态。
- [poc_test.py](poc_test.py)：POC 002 验证入口。

## 常用命令

```bash
# 运行全部安全自动化检查（不点击、不输入文字）：信息 + 100 帧延迟 + 绝对精度 + 相对移动 + 修饰键清理
python3 RePad-Lab/poc_test.py safe-all

# 单独检查某一项
python3 RePad-Lab/poc_test.py info
python3 RePad-Lab/poc_test.py latency --samples 100
python3 RePad-Lab/poc_test.py abs-accuracy
python3 RePad-Lab/poc_test.py rel-move

# 交互式测试（3 秒倒计时后执行，请先切到空白编辑器或安全测试窗口）
python3 RePad-Lab/poc_test.py interactive-keys --delay 3
python3 RePad-Lab/poc_test.py interactive-mouse --delay 3

# 紧急释放所有按住的键盘与鼠标状态
python3 RePad-Lab/poc_test.py release
```
