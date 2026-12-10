import UIKit

enum TouchControlMode: String {
    case direct = "直触"
    case trackpad = "触控板"
}

/// Multi-touch control overlay sharing the exact same video geometry as MetalVideoRenderer.
/// Also conforms to UIKeyInput to support iOS soft-keyboard typing into the remote host.
final class StreamTouchView: UIView, UIKeyInput {
    var mode: TouchControlMode = .direct
    var videoRectProvider: (() -> CGRect)?
    var videoResolution = CGSize(width: 1920, height: 1080)
    weak var bridge: MoonlightBridge?

    private var activeTouches: [UITouch: CGPoint] = [:]
    private var primaryTouch: UITouch?
    private var primaryTouchStartTime: TimeInterval = 0
    private var primaryTouchMoved = false
    private var leftButtonHeld = false
    private var twoFingerStartTime: TimeInterval = 0
    private var twoFingerMoved = false
    private var lastTwoFingerCenterY: CGFloat = 0
    private var lastMoveSentTime: TimeInterval = 0
    private let minMoveInterval: TimeInterval = 0.012 // Cap move flood at ~80 Hz to prevent serial/network backlog

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Safety Cleanup

    func releaseAllActiveInputs() {
        if leftButtonHeld {
            bridge?.sendMouseButton(1, pressed: false) // BUTTON_LEFT = 1
            leftButtonHeld = false
        }
        activeTouches.removeAll()
        primaryTouch = nil
    }

    // MARK: - Coordinate Mapping (Shared with MetalVideoRenderer)

    /// Maps a point in this view into normalized [0..1] source video coordinates.
    /// Returns nil when hitting letterbox/pillarbox black bars unless clampToRect is true.
    private func normalizedVideoPoint(for viewPoint: CGPoint, clampToRect: Bool = false) -> CGPoint? {
        let rect = videoRectProvider?() ?? bounds
        guard rect.width > 1, rect.height > 1 else { return nil }
        if !clampToRect && !rect.contains(viewPoint) {
            return nil
        }
        let nx = (viewPoint.x - rect.minX) / rect.width
        let ny = (viewPoint.y - rect.minY) / rect.height
        return CGPoint(x: max(0, min(1, nx)), y: max(0, min(1, ny)))
    }

    private func sendAbsolutePosition(for viewPoint: CGPoint, clampToRect: Bool = false) -> Bool {
        guard let norm = normalizedVideoPoint(for: viewPoint, clampToRect: clampToRect) else { return false }
        let refW = Int16(max(1, min(32767, Int(videoResolution.width))))
        let refH = Int16(max(1, min(32767, Int(videoResolution.height))))
        let x = Int16(max(0, min(Int(refW) - 1, Int((norm.x * CGFloat(refW)).rounded()))))
        let y = Int16(max(0, min(Int(refH) - 1, Int((norm.y * CGFloat(refH)).rounded()))))
        bridge?.sendMousePositionX(x, y: y, refWidth: refW, refHeight: refH)
        return true
    }

    // MARK: - Touch Handling

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let now = CACurrentMediaTime()
        for t in touches {
            activeTouches[t] = t.location(in: self)
        }

        if activeTouches.count == 2 {
            // Transition into two-finger gesture (right-click tap or vertical scroll)
            if leftButtonHeld {
                bridge?.sendMouseButton(1, pressed: false)
                leftButtonHeld = false
            }
            twoFingerStartTime = now
            twoFingerMoved = false
            let ys = activeTouches.keys.map { $0.location(in: self).y }
            lastTwoFingerCenterY = (ys.reduce(0, +)) / CGFloat(max(1, ys.count))
            return
        }

        if activeTouches.count == 1, let first = touches.first {
            primaryTouch = first
            primaryTouchStartTime = now
            primaryTouchMoved = false
            let pt = first.location(in: self)

            if mode == .direct {
                // InputStream.c sends abs position + button press reliably in strict FIFO order
                // on CTRL_CHANNEL_MOUSE and breaks any move batch on button press, so sending
                // them back-to-back guarantees the click lands at pt before any drag move.
                if sendAbsolutePosition(for: pt, clampToRect: false) {
                    lastMoveSentTime = now
                    bridge?.sendMouseButton(1, pressed: true)
                    leftButtonHeld = true
                }
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if activeTouches.count == 2 {
            let ys = activeTouches.keys.map { $0.location(in: self).y }
            let centerY = ys.reduce(0, +) / CGFloat(max(1, ys.count))
            let dy = centerY - lastTwoFingerCenterY
            if abs(dy) > 4 {
                twoFingerMoved = true
                // Scale vertical swipe to high-res wheel distance (120 = 1 notch)
                let scrollAmt = Int16(max(-600, min(600, Int(dy * 6.0))))
                bridge?.sendScrollHighRes(scrollAmt)
                lastTwoFingerCenterY = centerY
            }
            for t in touches {
                activeTouches[t] = t.location(in: self)
            }
            return
        }

        guard let primary = primaryTouch, touches.contains(primary) else { return }
        let cur = primary.location(in: self)
        let prev = activeTouches[primary] ?? cur
        let dx = cur.x - prev.x
        let dy = cur.y - prev.y
        if hypot(dx, dy) > 2.5 {
            primaryTouchMoved = true
        }
        activeTouches[primary] = cur

        switch mode {
        case .direct:
            let now = CACurrentMediaTime()
            if now - lastMoveSentTime >= minMoveInterval {
                lastMoveSentTime = now
                _ = sendAbsolutePosition(for: cur, clampToRect: leftButtonHeld)
            }
        case .trackpad:
            let gain: CGFloat = 1.6
            let ix = Int16(max(-300, min(300, Int((dx * gain).rounded()))))
            let iy = Int16(max(-300, min(300, Int((dy * gain).rounded()))))
            if ix != 0 || iy != 0 {
                bridge?.sendMouseMoveDeltaX(ix, deltaY: iy)
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let now = CACurrentMediaTime()
        let prevCount = activeTouches.count

        for t in touches {
            activeTouches.removeValue(forKey: t)
        }

        if prevCount == 2 && !twoFingerMoved && (now - twoFingerStartTime) < 0.3 {
            // Two-finger quick tap -> Right click (BUTTON_RIGHT = 3)
            bridge?.sendMouseButton(3, pressed: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                self?.bridge?.sendMouseButton(3, pressed: false)
            }
        } else if let primary = primaryTouch, touches.contains(primary) {
            if mode == .direct {
                if leftButtonHeld {
                    _ = sendAbsolutePosition(for: primary.location(in: self), clampToRect: true)
                    bridge?.sendMouseButton(1, pressed: false)
                    leftButtonHeld = false
                }
            } else if mode == .trackpad {
                if !primaryTouchMoved && (now - primaryTouchStartTime) < 0.25 {
                    bridge?.sendMouseButton(1, pressed: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                        self?.bridge?.sendMouseButton(1, pressed: false)
                    }
                }
            }
            primaryTouch = nil
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        releaseAllActiveInputs()
    }

    // MARK: - UIKeyInput (iOS Soft Keyboard -> Win32 VK -> Sunshine -> CH9329F)

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType {
        get { .no }
        set {}
    }

    func insertText(_ text: String) {
        for ch in text {
            if let (vk, needShift) = Self.asciiToVK(ch) {
                if needShift {
                    bridge?.sendKeyCode(0xA0, pressed: true, modifiers: 0x01)
                }
                bridge?.sendKeyCode(vk, pressed: true, modifiers: needShift ? 0x01 : 0x00)
                bridge?.sendKeyCode(vk, pressed: false, modifiers: needShift ? 0x01 : 0x00)
                if needShift {
                    bridge?.sendKeyCode(0xA0, pressed: false, modifiers: 0x00)
                }
            } else {
                bridge?.sendUtf8Text(String(ch))
            }
        }
    }

    func deleteBackward() {
        bridge?.sendKeyCode(0x08, pressed: true, modifiers: 0) // VK_BACK
        bridge?.sendKeyCode(0x08, pressed: false, modifiers: 0)
    }

    private static func asciiToVK(_ ch: Character) -> (UInt16, Bool)? {
        switch ch {
        case "a"..."z":
            return (UInt16(ch.asciiValue! - 97) + 0x41, false)
        case "A"..."Z":
            return (UInt16(ch.asciiValue! - 65) + 0x41, true)
        case "0"..."9":
            return (UInt16(ch.asciiValue!), false)
        case " ": return (0x20, false)
        case "\n": return (0x0D, false)
        case "\t": return (0x09, false)
        case "-": return (0xBD, false)
        case "_": return (0xBD, true)
        case "=": return (0xBB, false)
        case "+": return (0xBB, true)
        case "[": return (0xDB, false)
        case "{": return (0xDB, true)
        case "]": return (0xDD, false)
        case "}": return (0xDD, true)
        case "\\": return (0xDC, false)
        case "|": return (0xDC, true)
        case ";": return (0xBA, false)
        case ":": return (0xBA, true)
        case "'": return (0xDE, false)
        case "\"": return (0xDE, true)
        case "`": return (0xC0, false)
        case "~": return (0xC0, true)
        case ",": return (0xBC, false)
        case "<": return (0xBC, true)
        case ".": return (0xBE, false)
        case ">": return (0xBE, true)
        case "/": return (0xBF, false)
        case "?": return (0xBF, true)
        case "!": return (0x31, true)
        case "@": return (0x32, true)
        case "#": return (0x33, true)
        case "$": return (0x34, true)
        case "%": return (0x35, true)
        case "^": return (0x36, true)
        case "&": return (0x37, true)
        case "*": return (0x38, true)
        case "(": return (0x39, true)
        case ")": return (0x30, true)
        default: return nil
        }
    }
}
