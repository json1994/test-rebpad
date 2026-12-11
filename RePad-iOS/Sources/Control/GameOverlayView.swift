import UIKit

enum SlotTargetRef: Equatable {
    case centerMain
    case bottomSub(Int)
    case leftAux(Int)
    case topLeft(Int)
    case topRight(Int)
    case dialSlot(pageIndex: Int, slotIndex: Int)
}

protocol GameOverlayViewDelegate: AnyObject {
    func gameOverlayDidSelectSlotForEdit(_ target: SlotTargetRef)
    func gameOverlayDidRequestSettings()
}

/// Multi-touch game control overlay implementing:
/// - Left half-floating / fixed WASD or Arrow joystick
/// - Right fixed center main button + 4/5-slot rotary dial skill arc with inner-ring pagination dots
/// - Horizontal bottom custom sub-keys, left-aligned reserved aux keys (hidden when unassigned), top-corner quick keys
/// - Full hitTest passthrough on open areas to StreamTouchView underneath
final class GameOverlayView: UIView {
    weak var delegate: GameOverlayViewDelegate?
    let dispatcher = InputStateDispatcher()

    var profile: GameLayoutProfile {
        didSet {
            rebuildStaticButtons()
            clampScrollIndex()
            setNeedsLayout()
            renderDialVisuals()
        }
    }

    var isEditMode: Bool = false {
        didSet {
            if isEditMode {
                releaseAllActiveInputs()
            }
            editBanner.isHidden = !isEditMode
            rebuildStaticButtons()
            setNeedsLayout()
            renderDialVisuals()
        }
    }

    // MARK: - Subviews & Layers

    private let editBanner = UILabel()
    private let guidesLayer = CAShapeLayer()

    // Joystick visuals
    private let joyBaseView = UIView()
    private let joyKnobView = UIView()
    private var joyDirLabels: [UILabel] = [] // [up, down, left, right]

    // Dial visuals
    private let dialOuterTrackLayer = CAShapeLayer()
    private let dialOuterDashLayer = CAShapeLayer()
    private let dialInnerArcLayer = CAShapeLayer()
    private let dialInnerDotsContainer = CALayer()
    private let dialSlotsContainer = UIView()
    private var dialSlotViews: [DialSlotView] = []
    private let centerMainButtonView = OverlayKeyButtonView()

    // Fixed / customizable slot button views
    private var topLeftViews: [OverlayKeyButtonView] = []
    private var topRightViews: [OverlayKeyButtonView] = []
    private var leftAuxViews: [OverlayKeyButtonView] = []
    private var bottomSubViews: [OverlayKeyButtonView] = []

    // MARK: - Geometry State (updated in layoutSubviews)

    private var joyZoneRect: CGRect = .zero
    private var joyRestCenter: CGPoint = .zero
    private var joyRadius: CGFloat = 61
    private var dialCenter: CGPoint = .zero
    private var dialRadius: CGFloat = 114
    private var dialInnerRadius: CGFloat = 66
    private var dialSlotSize: CGFloat = 52
    private var centerMainSize: CGFloat = 68

    // MARK: - Rotary Dial Continuous State

    private struct FlattenedDialItem {
        let pageIndex: Int
        let slotIndex: Int
        let slot: CustomKeySlot
        let accentColor: UIColor
    }

    private var flattenedDialItems: [FlattenedDialItem] = []
    private var scrollIndex: CGFloat = 0
    private var animTargetIndex: CGFloat?
    private var displayLink: CADisplayLink?
    private var lastHapticBucket: Int = 0
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let impactHaptic = UIImpactFeedbackGenerator(style: .light)

    // MARK: - Independent Multi-Touch Tracking

    private enum TouchRole {
        case joystick(anchorCenter: CGPoint)
        case fixedButton(view: OverlayKeyButtonView, target: SlotTargetRef, slot: CustomKeySlot)
        case dial(DialTouchState)
    }

    private final class DialTouchState {
        let startPoint: CGPoint
        var lastAngleDeg: CGFloat
        let startScrollIndex: CGFloat
        var isRotating: Bool = false
        var isHoldingSkill: Bool = false
        let hitItem: FlattenedDialItem?
        weak var hitView: DialSlotView?
        var holdWorkItem: DispatchWorkItem?

        init(startPoint: CGPoint, startAngleDeg: CGFloat, startScrollIndex: CGFloat, hitItem: FlattenedDialItem?, hitView: DialSlotView?) {
            self.startPoint = startPoint
            self.lastAngleDeg = startAngleDeg
            self.startScrollIndex = startScrollIndex
            self.hitItem = hitItem
            self.hitView = hitView
        }
    }

    private var trackedTouches: [UITouch: TouchRole] = [:]

    // MARK: - Init

    init(profile: GameLayoutProfile) {
        self.profile = profile
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        setupViews()
        rebuildStaticButtons()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
    }

    func attachBridge(_ bridge: MoonlightBridge?) {
        dispatcher.bridge = bridge
    }

    func releaseAllActiveInputs() {
        for (_, role) in trackedTouches {
            if case .dial(let st) = role {
                st.holdWorkItem?.cancel()
            }
        }
        trackedTouches.removeAll()
        dispatcher.releaseAll()
        resetJoystickVisual()
        for v in allFixedButtonViews() {
            v.setHighlighted(false, toggled: false)
        }
        for v in dialSlotViews {
            v.setHighlighted(false)
        }
    }

    // MARK: - Setup

    private func setupViews() {
        // Edit mode zone guides
        guidesLayer.fillColor = UIColor.clear.cgColor
        guidesLayer.strokeColor = UIColor(hex: "#4AF2A1", alpha: 0.35).cgColor
        guidesLayer.lineWidth = 1.0
        guidesLayer.lineDashPattern = [5, 4]
        layer.addSublayer(guidesLayer)

        // Dial tracks & inner pagination arc
        dialOuterTrackLayer.fillColor = UIColor.clear.cgColor
        dialOuterTrackLayer.strokeColor = UIColor(hex: "#4AF2A1", alpha: 0.16).cgColor
        dialOuterTrackLayer.lineCap = .round
        layer.addSublayer(dialOuterTrackLayer)

        dialOuterDashLayer.fillColor = UIColor.clear.cgColor
        dialOuterDashLayer.strokeColor = UIColor.white.withAlphaComponent(0.16).cgColor
        dialOuterDashLayer.lineWidth = 1.0
        dialOuterDashLayer.lineDashPattern = [4, 4]
        layer.addSublayer(dialOuterDashLayer)

        dialInnerArcLayer.fillColor = UIColor.clear.cgColor
        dialInnerArcLayer.strokeColor = UIColor.white.withAlphaComponent(0.18).cgColor
        dialInnerArcLayer.lineWidth = 2.0
        dialInnerArcLayer.lineCap = .round
        layer.addSublayer(dialInnerArcLayer)

        layer.addSublayer(dialInnerDotsContainer)

        // Joystick visuals
        joyBaseView.isUserInteractionEnabled = false
        joyBaseView.backgroundColor = UIColor(hex: "#080E1A", alpha: 0.52)
        joyBaseView.layer.borderWidth = 1.5
        joyBaseView.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        addSubview(joyBaseView)

        for _ in 0..<4 {
            let lbl = UILabel()
            lbl.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
            lbl.textColor = UIColor.white.withAlphaComponent(0.45)
            lbl.textAlignment = .center
            joyBaseView.addSubview(lbl)
            joyDirLabels.append(lbl)
        }

        joyKnobView.isUserInteractionEnabled = false
        joyKnobView.backgroundColor = UIColor(hex: "#4AF2A1", alpha: 0.25)
        joyKnobView.layer.borderWidth = 2.0
        joyKnobView.layer.borderColor = UIColor(hex: "#4AF2A1").cgColor
        joyBaseView.addSubview(joyKnobView)

        // Dial slots container + fixed center main button
        dialSlotsContainer.isUserInteractionEnabled = false
        dialSlotsContainer.backgroundColor = .clear
        addSubview(dialSlotsContainer)

        centerMainButtonView.isUserInteractionEnabled = false
        centerMainButtonView.isPrimaryMain = true
        addSubview(centerMainButtonView)

        // Edit mode banner
        editBanner.isHidden = true
        editBanner.text = "编辑模式：点击任意键槽改键/隐藏 · 拨动转盘可切轮编辑 · 不会发送给电脑"
        editBanner.font = .systemFont(ofSize: 12, weight: .semibold)
        editBanner.textColor = UIColor(hex: "#4AF2A1")
        editBanner.backgroundColor = UIColor(hex: "#080E1A", alpha: 0.85)
        editBanner.textAlignment = .center
        editBanner.layer.cornerRadius = 12
        editBanner.layer.masksToBounds = true
        editBanner.layer.borderWidth = 1
        editBanner.layer.borderColor = UIColor(hex: "#4AF2A1", alpha: 0.5).cgColor
        addSubview(editBanner)
    }

    private func rebuildStaticButtons() {
        (topLeftViews + topRightViews + leftAuxViews + bottomSubViews).forEach { $0.removeFromSuperview() }
        topLeftViews.removeAll()
        topRightViews.removeAll()
        leftAuxViews.removeAll()
        bottomSubViews.removeAll()

        let alpha = CGFloat(max(0.25, min(1.0, profile.opacity)))

        for slot in profile.topLeftKeys {
            let v = OverlayKeyButtonView()
            v.style = .pill
            v.configure(slot: slot, editMode: isEditMode, accentColor: UIColor.white.withAlphaComponent(0.75))
            v.alpha = alpha
            addSubview(v)
            topLeftViews.append(v)
        }

        for slot in profile.topRightKeys {
            let v = OverlayKeyButtonView()
            v.style = .pill
            v.configure(slot: slot, editMode: isEditMode, accentColor: UIColor(hex: "#38BDF8"))
            v.alpha = alpha
            addSubview(v)
            topRightViews.append(v)
        }

        for slot in profile.leftAuxKeys {
            let v = OverlayKeyButtonView()
            v.style = .circle
            v.configure(slot: slot, editMode: isEditMode, accentColor: UIColor.white.withAlphaComponent(0.7))
            v.alpha = alpha
            addSubview(v)
            leftAuxViews.append(v)
        }

        for slot in profile.bottomSubKeys {
            let v = OverlayKeyButtonView()
            v.style = .circle
            v.configure(slot: slot, editMode: isEditMode, accentColor: UIColor(hex: "#A78BFA"))
            v.alpha = alpha
            addSubview(v)
            bottomSubViews.append(v)
        }

        centerMainButtonView.style = .circle
        centerMainButtonView.configure(slot: profile.centerMain, editMode: isEditMode, accentColor: UIColor(hex: "#4AF2A1"))
        centerMainButtonView.alpha = alpha

        joyBaseView.isHidden = !profile.joystick.enabled
        joyBaseView.alpha = alpha
        let labels = profile.joystick.mapping.labels
        joyDirLabels[0].text = labels.up
        joyDirLabels[1].text = labels.down
        joyDirLabels[2].text = labels.left
        joyDirLabels[3].text = labels.right

        // Flatten dial pages into a circular array
        flattenedDialItems = []
        for (pIdx, page) in profile.dial.pages.enumerated() {
            let color = UIColor(hex: page.accentHex)
            for (sIdx, slot) in page.slots.enumerated() {
                flattenedDialItems.append(FlattenedDialItem(pageIndex: pIdx, slotIndex: sIdx, slot: slot, accentColor: color))
            }
        }
    }

    private func clampScrollIndex() {
        let total = max(1, flattenedDialItems.count)
        scrollIndex = scrollIndex.truncatingRemainder(dividingBy: CGFloat(total))
        if scrollIndex < 0 { scrollIndex += CGFloat(total) }
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        guard b.width > 100, b.height > 100 else { return }

        let safe = safeAreaInsets
        let leftSafe = max(safe.left, 20)
        let rightSafe = max(safe.right, 20)
        let topSafe = max(safe.top, 12)
        let bottomSafe = max(safe.bottom, 16)

        // Edit banner below top HUD pill
        let bannerW = min(b.width - 40, 480)
        editBanner.frame = CGRect(x: (b.width - bannerW) / 2, y: topSafe + 40, width: bannerW, height: 26)

        // 1. Top-left & Top-right customizable pill keys
        let pillH: CGFloat = 30
        var lx = leftSafe + 6
        for v in topLeftViews {
            let w: CGFloat = 68
            v.frame = CGRect(x: lx, y: topSafe + 4, width: w, height: pillH)
            if !v.isHidden { lx += w + 8 }
        }

        var rx = b.width - rightSafe - 6
        for v in topRightViews.reversed() {
            let w: CGFloat = 76
            v.frame = CGRect(x: rx - w, y: topSafe + 4, width: w, height: pillH)
            if !v.isHidden { rx -= (w + 8) }
        }

        // 2. Left Joystick Zone (bottom-left safe area)
        joyRadius = CGFloat(max(46, min(80, profile.joystick.diameter / 2.0)))
        let joyZoneW = max(b.width * 0.31, joyRadius * 2 + 44)
        let joyZoneH = max(b.height * 0.56, joyRadius * 2 + 34)
        joyZoneRect = CGRect(x: leftSafe, y: b.height - bottomSafe - joyZoneH, width: joyZoneW, height: joyZoneH)
        joyRestCenter = CGPoint(x: joyZoneRect.minX + joyRadius + 24, y: joyZoneRect.maxY - joyRadius - 12)

        if !trackedTouches.values.contains(where: { if case .joystick = $0 { return true }; return false }) {
            layoutJoystick(center: joyRestCenter, knobOffset: .zero)
        }

        // 3. Left-aligned reserved aux keys (strictly left-aligned with joystick edge, above joystick)
        let auxSize: CGFloat = 44
        let auxY = max(topSafe + 48, joyRestCenter.y - joyRadius - auxSize - 16)
        var auxX = joyRestCenter.x - joyRadius // Left-aligned with joystick outer rim!
        for v in leftAuxViews {
            v.frame = CGRect(x: auxX, y: auxY, width: auxSize, height: auxSize)
            if !v.isHidden { auxX += auxSize + 10 }
        }

        // 4. Right 4/5-slot Rotary Dial + Fixed Center Main Button
        let minDim = min(b.width, b.height)
        let scale = CGFloat(max(0.85, min(1.20, profile.dial.radiusScale)))
        centerMainSize = max(62, min(76, minDim * 0.185))
        dialSlotSize = (profile.dial.visibleSlots >= 5 ? 48 : 54) * min(1.1, max(0.88, minDim / 390.0))
        dialRadius = max(centerMainSize * 0.5 + dialSlotSize * 0.5 + 42, minDim * 0.345) * scale
        dialInnerRadius = (centerMainSize * 0.5 + (dialRadius - dialSlotSize * 0.5)) * 0.5

        dialCenter = CGPoint(
            x: b.width - rightSafe - centerMainSize * 0.5 - 12,
            y: b.height - bottomSafe - centerMainSize * 0.5 - 8
        )
        centerMainButtonView.frame = CGRect(
            x: dialCenter.x - centerMainSize * 0.5,
            y: dialCenter.y - centerMainSize * 0.5,
            width: centerMainSize,
            height: centerMainSize
        )
        dialSlotsContainer.frame = b

        // 5. Horizontal bottom custom sub-keys (between joystick and 8-o'clock dial slot)
        let subSize: CGFloat = 52
        let subSpacing: CGFloat = 14
        let visibleSubs = bottomSubViews.filter { !$0.isHidden }
        let totalSubW = CGFloat(visibleSubs.count) * subSize + CGFloat(max(0, visibleSubs.count - 1)) * subSpacing
        let dialLeftEdge = dialCenter.x - dialRadius - dialSlotSize * 0.5 - 16
        let joyRightEdge = joyRestCenter.x + joyRadius + 16
        let midX = (joyRightEdge + dialLeftEdge) * 0.5
        var subX = max(joyRightEdge, min(dialLeftEdge - totalSubW, midX - totalSubW * 0.5))
        let subY = b.height - bottomSafe - subSize - 10
        for v in bottomSubViews {
            v.frame = CGRect(x: subX, y: subY, width: subSize, height: subSize)
            if !v.isHidden { subX += subSize + subSpacing }
        }

        // Draw arc guides & edit zone boxes
        updateDialTrackPaths()
        updateEditGuides()
        renderDialVisuals()
    }

    private func layoutJoystick(center: CGPoint, knobOffset: CGPoint) {
        let d = joyRadius * 2
        joyBaseView.frame = CGRect(x: center.x - joyRadius, y: center.y - joyRadius, width: d, height: d)
        joyBaseView.layer.cornerRadius = joyRadius

        let knobD = joyRadius * 0.78
        joyKnobView.frame = CGRect(
            x: joyRadius + knobOffset.x - knobD * 0.5,
            y: joyRadius + knobOffset.y - knobD * 0.5,
            width: knobD,
            height: knobD
        )
        joyKnobView.layer.cornerRadius = knobD * 0.5

        joyDirLabels[0].frame = CGRect(x: joyRadius - 12, y: 5, width: 24, height: 14)
        joyDirLabels[1].frame = CGRect(x: joyRadius - 12, y: d - 19, width: 24, height: 14)
        joyDirLabels[2].frame = CGRect(x: 5, y: joyRadius - 7, width: 20, height: 14)
        joyDirLabels[3].frame = CGRect(x: d - 25, y: joyRadius - 7, width: 20, height: 14)
    }

    private func resetJoystickVisual() {
        joyBaseView.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        layoutJoystick(center: joyRestCenter, knobOffset: .zero)
        for lbl in joyDirLabels {
            lbl.textColor = UIColor.white.withAlphaComponent(0.45)
        }
    }

    private var visibleDialCount: Int {
        max(4, min(5, profile.dial.visibleSlots))
    }

    private var dialArcStartDeg: CGFloat { 176.0 }
    private var dialArcEndDeg: CGFloat { 275.0 }
    private var dialStepDeg: CGFloat {
        (dialArcEndDeg - dialArcStartDeg) / CGFloat(max(1, visibleDialCount - 1))
    }

    private func polarPoint(center: CGPoint, radius: CGFloat, deg: CGFloat) -> CGPoint {
        let rad = deg * .pi / 180.0
        return CGPoint(x: center.x + cos(rad) * radius, y: center.y + sin(rad) * radius)
    }

    private func updateDialTrackPaths() {
        let startRad = (dialArcStartDeg - 10) * .pi / 180.0
        let endRad = (dialArcEndDeg + 10) * .pi / 180.0
        let outerPath = UIBezierPath(arcCenter: dialCenter, radius: dialRadius, startAngle: startRad, endAngle: endRad, clockwise: true)
        dialOuterTrackLayer.path = outerPath.cgPath
        dialOuterTrackLayer.lineWidth = dialSlotSize * 0.62
        dialOuterDashLayer.path = outerPath.cgPath

        let innerStart = 198.0 * .pi / 180.0
        let innerEnd = 252.0 * .pi / 180.0
        let innerPath = UIBezierPath(arcCenter: dialCenter, radius: dialInnerRadius, startAngle: innerStart, endAngle: innerEnd, clockwise: true)
        dialInnerArcLayer.path = innerPath.cgPath
    }

    private func updateEditGuides() {
        guard isEditMode else {
            guidesLayer.path = nil
            return
        }
        let path = UIBezierPath(roundedRect: joyZoneRect, cornerRadius: 14)
        guidesLayer.path = path.cgPath
    }

    private func renderDialVisuals() {
        guard bounds.width > 100, !flattenedDialItems.isEmpty else { return }

        let total = flattenedDialItems.count
        let visible = visibleDialCount
        let base = Int(floor(scrollIndex))
        let frac = scrollIndex - CGFloat(base)
        let globalAlpha = CGFloat(max(0.25, min(1.0, profile.opacity)))

        // Reuse or create enough DialSlotView instances (visible + 2 edge transition slots)
        let needed = visible + 2
        while dialSlotViews.count < needed {
            let v = DialSlotView()
            dialSlotsContainer.addSubview(v)
            dialSlotViews.append(v)
        }
        for v in dialSlotViews { v.isHidden = true }

        var viewCursor = 0
        for offset in -1...visible {
            var itemIdx = (base + offset) % total
            if itemIdx < 0 { itemIdx += total }
            let item = flattenedDialItems[itemIdx]
            let posInArc = CGFloat(offset) - frac
            let angle = dialArcStartDeg + posInArc * dialStepDeg

            var fade: CGFloat = 1.0
            var scale: CGFloat = 1.0
            if posInArc < 0 {
                fade = max(0, 1.0 + posInArc * 1.25)
                scale = 0.72 + 0.28 * fade
            } else if posInArc > CGFloat(visible - 1) {
                fade = max(0, 1.0 - (posInArc - CGFloat(visible - 1)) * 1.25)
                scale = 0.72 + 0.28 * fade
            }
            guard fade > 0.03, viewCursor < dialSlotViews.count else { continue }

            let view = dialSlotViews[viewCursor]
            viewCursor += 1
            view.isHidden = false
            view.itemIndex = itemIdx
            view.configure(slot: item.slot, accentColor: item.accentColor, editMode: isEditMode)
            let pt = polarPoint(center: dialCenter, radius: dialRadius, deg: angle)
            view.bounds = CGRect(x: 0, y: 0, width: dialSlotSize, height: dialSlotSize)
            view.center = pt
            view.transform = CGAffineTransform(scaleX: scale, y: scale)
            view.alpha = fade * globalAlpha
            view.layer.cornerRadius = dialSlotSize * 0.5
        }

        // Render inner-ring concentric pagination dots
        renderInnerPaginationDots()
    }

    private func renderInnerPaginationDots() {
        dialInnerDotsContainer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let pageCount = profile.dial.pages.count
        guard pageCount > 0 else { return }

        let total = max(1, flattenedDialItems.count)
        let rounded = ((Int(scrollIndex.rounded()) % total) + total) % total
        let activePage = flattenedDialItems[rounded].pageIndex

        let span: CGFloat = min(50.0, CGFloat(max(1, pageCount - 1)) * 18.0)
        let startDeg: CGFloat = 225.0 - span * 0.5

        for i in 0..<pageCount {
            let deg = pageCount == 1 ? 225.0 : startDeg + (span * CGFloat(i) / CGFloat(pageCount - 1))
            let pt = polarPoint(center: dialCenter, radius: dialInnerRadius, deg: deg)
            let isActive = (i == activePage)
            let color = UIColor(hex: profile.dial.pages[i].accentHex)

            if isActive {
                let halo = CAShapeLayer()
                halo.path = UIBezierPath(arcCenter: pt, radius: 7.5, startAngle: 0, endAngle: .pi * 2, clockwise: true).cgPath
                halo.fillColor = color.withAlphaComponent(0.24).cgColor
                dialInnerDotsContainer.addSublayer(halo)

                let dot = CAShapeLayer()
                dot.path = UIBezierPath(arcCenter: pt, radius: 4.5, startAngle: 0, endAngle: .pi * 2, clockwise: true).cgPath
                dot.fillColor = color.cgColor
                dot.strokeColor = UIColor(hex: "#080E1A").cgColor
                dot.lineWidth = 1.2
                dialInnerDotsContainer.addSublayer(dot)
            } else {
                let dot = CAShapeLayer()
                dot.path = UIBezierPath(arcCenter: pt, radius: 3.0, startAngle: 0, endAngle: .pi * 2, clockwise: true).cgPath
                dot.fillColor = UIColor.white.withAlphaComponent(0.35).cgColor
                dialInnerDotsContainer.addSublayer(dot)
            }
        }
    }

    // MARK: - Spring Animation (CADisplayLink)

    private func animateScroll(to target: CGFloat) {
        animTargetIndex = target
        if displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    @objc private func handleDisplayLink() {
        guard let target = animTargetIndex else {
            displayLink?.invalidate()
            displayLink = nil
            return
        }
        let diff = target - scrollIndex
        if abs(diff) < 0.008 {
            scrollIndex = target
            animTargetIndex = nil
            displayLink?.invalidate()
            displayLink = nil
            renderDialVisuals()
            return
        }
        scrollIndex += diff * 0.24
        renderDialVisuals()
    }

    // MARK: - Hit Testing (Pass Untouched Regions to StreamTouchView!)

    private func allFixedButtonViews() -> [OverlayKeyButtonView] {
        [centerMainButtonView] + topLeftViews + topRightViews + leftAuxViews + bottomSubViews
    }

    private func fixedButtonHit(at point: CGPoint) -> (OverlayKeyButtonView, SlotTargetRef, CustomKeySlot)? {
        func check(_ views: [OverlayKeyButtonView], _ slots: [CustomKeySlot], _ makeRef: (Int) -> SlotTargetRef) -> (OverlayKeyButtonView, SlotTargetRef, CustomKeySlot)? {
            for (i, v) in views.enumerated() where i < slots.count && !v.isHidden {
                if v.frame.insetBy(dx: -6, dy: -6).contains(point) {
                    return (v, makeRef(i), slots[i])
                }
            }
            return nil
        }

        if !centerMainButtonView.isHidden && centerMainButtonView.frame.insetBy(dx: -4, dy: -4).contains(point) {
            return (centerMainButtonView, .centerMain, profile.centerMain)
        }
        if let hit = check(bottomSubViews, profile.bottomSubKeys, { .bottomSub($0) }) { return hit }
        if let hit = check(leftAuxViews, profile.leftAuxKeys, { .leftAux($0) }) { return hit }
        if let hit = check(topLeftViews, profile.topLeftKeys, { .topLeft($0) }) { return hit }
        if let hit = check(topRightViews, profile.topRightKeys, { .topRight($0) }) { return hit }
        return nil
    }

    private func isPointInDialRing(_ point: CGPoint) -> Bool {
        let dx = point.x - dialCenter.x
        let dy = point.y - dialCenter.y
        let dist = hypot(dx, dy)
        let minR = centerMainSize * 0.5 + 8
        let maxR = dialRadius + dialSlotSize * 0.5 + 18
        guard dist >= minR && dist <= maxR else { return false }

        var deg = atan2(dy, dx) * 180.0 / .pi
        if deg < 0 { deg += 360.0 }
        return deg >= (dialArcStartDeg - 18) && deg <= (dialArcEndDeg + 18)
    }

    private func isPointInJoystickRegion(_ point: CGPoint) -> Bool {
        guard profile.joystick.enabled else { return false }
        if profile.joystick.mode == .halfFloating {
            return joyZoneRect.contains(point)
        } else {
            return hypot(point.x - joyRestCenter.x, point.y - joyRestCenter.y) <= joyRadius + 16
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        if isEditMode {
            // In edit mode, capture taps on controls/dial/joystick; let top HUD pill (higher sibling) still receive taps
            return self
        }
        if fixedButtonHit(at: point) != nil { return self }
        if isPointInDialRing(point) { return self }
        if isPointInJoystickRegion(point) { return self }
        // Pass through to StreamTouchView underneath!
        return nil
    }

    // MARK: - Multi-Touch Handling

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let pt = t.location(in: self)

            // 1. Fixed / customizable buttons (including Center Main Button -> 0ms instant trigger)
            if let (btnView, target, slot) = fixedButtonHit(at: pt) {
                trackedTouches[t] = .fixedButton(view: btnView, target: target, slot: slot)
                if isEditMode {
                    btnView.setHighlighted(true, toggled: false)
                } else if slot.action.isAssigned {
                    triggerHapticImpact()
                    let sid = "slot:\(slot.id)"
                    if slot.behavior == .toggle {
                        let on = dispatcher.toggle(action: slot.action, sourceId: sid)
                        btnView.setHighlighted(false, toggled: on)
                    } else {
                        dispatcher.press(action: slot.action, sourceId: sid)
                        btnView.setHighlighted(true, toggled: false)
                    }
                }
                continue
            }

            // 2. Right Rotary Dial Skill Arc
            if isPointInDialRing(pt), !flattenedDialItems.isEmpty {
                animTargetIndex = nil
                let angleDeg = atan2(pt.y - dialCenter.y, pt.x - dialCenter.x) * 180.0 / .pi
                var hitView: DialSlotView?
                var hitItem: FlattenedDialItem?
                for v in dialSlotViews where !v.isHidden {
                    if hypot(pt.x - v.center.x, pt.y - v.center.y) <= dialSlotSize * 0.56,
                       v.itemIndex >= 0, v.itemIndex < flattenedDialItems.count {
                        hitView = v
                        hitItem = flattenedDialItems[v.itemIndex]
                        break
                    }
                }

                let state = DialTouchState(
                    startPoint: pt,
                    startAngleDeg: angleDeg,
                    startScrollIndex: scrollIndex,
                    hitItem: hitItem,
                    hitView: hitView
                )

                // Stationary >95ms hold triggers continuous Hold press in Play Mode
                if !isEditMode, let item = hitItem, item.slot.action.isAssigned, item.slot.behavior == .hold {
                    let work = DispatchWorkItem { [weak self, weak state] in
                        guard let self, let state, !state.isRotating else { return }
                        state.isHoldingSkill = true
                        self.triggerHapticImpact()
                        state.hitView?.setHighlighted(true)
                        self.dispatcher.press(action: item.slot.action, sourceId: "dial:\(item.slot.id)")
                    }
                    state.holdWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(95), execute: work)
                }

                lastHapticBucket = Int(scrollIndex.rounded())
                trackedTouches[t] = .dial(state)
                continue
            }

            // 3. Left Joystick
            if isPointInJoystickRegion(pt) {
                if isEditMode {
                    delegate?.gameOverlayDidRequestSettings()
                    continue
                }
                let anchor: CGPoint
                if profile.joystick.mode == .halfFloating {
                    anchor = CGPoint(
                        x: max(joyZoneRect.minX + joyRadius, min(joyZoneRect.maxX - joyRadius, pt.x)),
                        y: max(joyZoneRect.minY + joyRadius, min(joyZoneRect.maxY - joyRadius, pt.y))
                    )
                } else {
                    anchor = joyRestCenter
                }
                trackedTouches[t] = .joystick(anchorCenter: anchor)
                joyBaseView.layer.borderColor = UIColor(hex: "#4AF2A1", alpha: 0.72).cgColor
                updateJoystick(anchor: anchor, touchPoint: pt)
                continue
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            guard let role = trackedTouches[t] else { continue }
            let pt = t.location(in: self)

            switch role {
            case .joystick(let anchor):
                updateJoystick(anchor: anchor, touchPoint: pt)

            case .fixedButton:
                // Touch capture: drifting slightly outside button keeps holding until finger lifts
                break

            case .dial(let state):
                if !state.isRotating && !state.isHoldingSkill {
                    if hypot(pt.x - state.startPoint.x, pt.y - state.startPoint.y) >= 12.0 {
                        state.holdWorkItem?.cancel()
                        state.isRotating = true
                        selectionHaptic.prepare()
                    }
                }
                guard state.isRotating else { continue }
                let angleDeg = atan2(pt.y - dialCenter.y, pt.x - dialCenter.x) * 180.0 / .pi
                var dAngle = angleDeg - state.lastAngleDeg
                if dAngle > 180 { dAngle -= 360 }
                if dAngle < -180 { dAngle += 360 }
                state.lastAngleDeg = angleDeg

                scrollIndex -= dAngle / dialStepDeg
                renderDialVisuals()

                let bucket = Int(scrollIndex.rounded())
                if bucket != lastHapticBucket {
                    lastHapticBucket = bucket
                    if profile.hapticsEnabled {
                        selectionHaptic.selectionChanged()
                    }
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishTouches(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishTouches(touches, cancelled: true)
    }

    private func finishTouches(_ touches: Set<UITouch>, cancelled: Bool) {
        for t in touches {
            guard let role = trackedTouches.removeValue(forKey: t) else { continue }

            switch role {
            case .joystick:
                dispatcher.updateHeldVKs([], sourceId: "joystick")
                resetJoystickVisual()

            case .fixedButton(let btnView, let target, let slot):
                if isEditMode {
                    btnView.setHighlighted(false, toggled: false)
                    if !cancelled {
                        delegate?.gameOverlayDidSelectSlotForEdit(target)
                    }
                } else if slot.behavior == .hold {
                    dispatcher.release(action: slot.action, sourceId: "slot:\(slot.id)")
                    btnView.setHighlighted(false, toggled: false)
                }

            case .dial(let state):
                state.holdWorkItem?.cancel()
                if state.isHoldingSkill, let item = state.hitItem {
                    dispatcher.release(action: item.slot.action, sourceId: "dial:\(item.slot.id)")
                    state.hitView?.setHighlighted(false)
                } else if !state.isRotating {
                    if !cancelled, let item = state.hitItem {
                        if isEditMode {
                            delegate?.gameOverlayDidSelectSlotForEdit(.dialSlot(pageIndex: item.pageIndex, slotIndex: item.slotIndex))
                        } else if item.slot.action.isAssigned {
                            triggerHapticImpact()
                            let sid = "dial:\(item.slot.id)"
                            if item.slot.behavior == .toggle {
                                let on = dispatcher.toggle(action: item.slot.action, sourceId: sid)
                                state.hitView?.setHighlighted(on)
                            } else {
                                state.hitView?.flashTap()
                                dispatcher.tap(action: item.slot.action, sourceId: sid, holdMs: 35)
                            }
                        }
                    }
                } else {
                    snapDialAfterDrag(startScrollIndex: state.startScrollIndex)
                }
            }
        }
    }

    private func snapDialAfterDrag(startScrollIndex: CGFloat) {
        let visible = CGFloat(visibleDialCount)
        let target: CGFloat
        if profile.dial.rotationMode == .pageSnap {
            let basePage = (startScrollIndex / visible).rounded()
            let delta = scrollIndex - startScrollIndex
            let dir: CGFloat = abs(delta) >= 0.45 ? (delta > 0 ? 1 : -1) : 0
            target = (basePage + dir) * visible
            if dir != 0 && profile.hapticsEnabled {
                selectionHaptic.selectionChanged()
            }
        } else {
            target = scrollIndex.rounded()
        }
        animateScroll(to: target)
    }

    private func updateJoystick(anchor: CGPoint, touchPoint: CGPoint) {
        let maxR = joyRadius * 0.72
        var dx = touchPoint.x - anchor.x
        var dy = touchPoint.y - anchor.y
        let dist = hypot(dx, dy)
        if dist > maxR {
            dx = (dx / dist) * maxR
            dy = (dy / dist) * maxR
        }
        layoutJoystick(center: anchor, knobOffset: CGPoint(x: dx, y: dy))

        let normDist = dist / max(1, maxR)
        let deadzone = CGFloat(max(0.08, min(0.45, profile.joystick.deadzone)))
        let vks = profile.joystick.mapping.vkTuple
        var nextVKs: Set<UInt16> = []

        if normDist >= deadzone {
            let angle = atan2(dy, dx) // -pi..pi, 0=right, -pi/2=up, pi/2=down
            let deg = angle * 180.0 / .pi
            // Smooth 8-way 67.5-degree overlapping cones
            if deg > -157.5 && deg < -22.5 { nextVKs.insert(vks.up) }
            if deg > 22.5 && deg < 157.5 { nextVKs.insert(vks.down) }
            if deg > 112.5 || deg < -112.5 { nextVKs.insert(vks.left) }
            if deg > -67.5 && deg < 67.5 { nextVKs.insert(vks.right) }

            if profile.joystick.sprintOnOuterRing && normDist >= 0.92 {
                nextVKs.insert(0xA0) // LShift sprint
            }
        }

        dispatcher.updateHeldVKs(nextVKs, sourceId: "joystick")

        let mint = UIColor(hex: "#4AF2A1")
        let idle = UIColor.white.withAlphaComponent(0.45)
        joyDirLabels[0].textColor = nextVKs.contains(vks.up) ? mint : idle
        joyDirLabels[1].textColor = nextVKs.contains(vks.down) ? mint : idle
        joyDirLabels[2].textColor = nextVKs.contains(vks.left) ? mint : idle
        joyDirLabels[3].textColor = nextVKs.contains(vks.right) ? mint : idle
    }

    private func triggerHapticImpact() {
        guard profile.hapticsEnabled else { return }
        impactHaptic.impactOccurred()
    }
}

// MARK: - Subviews for Overlay Buttons & Dial Slots

private final class OverlayKeyButtonView: UIView {
    enum Style { case circle, pill }

    var style: Style = .circle
    var isPrimaryMain: Bool = false

    private let titleLabel = UILabel()
    private let keyBadgeLabel = UILabel()
    private var accentColor: UIColor = UIColor(hex: "#4AF2A1")
    private var isUnassigned: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.borderWidth = 1.5

        titleLabel.textAlignment = .center
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.72
        addSubview(titleLabel)

        keyBadgeLabel.textAlignment = .center
        keyBadgeLabel.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        keyBadgeLabel.adjustsFontSizeToFitWidth = true
        keyBadgeLabel.minimumScaleFactor = 0.7
        addSubview(keyBadgeLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(slot: CustomKeySlot, editMode: Bool, accentColor: UIColor) {
        self.accentColor = accentColor
        self.isUnassigned = !slot.action.isAssigned
        self.isHidden = (!editMode && isUnassigned)

        if isUnassigned {
            titleLabel.text = "+ \(slot.label)"
            titleLabel.textColor = UIColor.white.withAlphaComponent(0.55)
            keyBadgeLabel.text = "点击设置"
            keyBadgeLabel.textColor = UIColor.white.withAlphaComponent(0.4)
            backgroundColor = UIColor(hex: "#080E1A", alpha: 0.45)
            layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        } else {
            titleLabel.text = slot.label.isEmpty ? slot.action.shortKeyBadge : slot.label
            titleLabel.textColor = .white
            keyBadgeLabel.text = slot.action.shortKeyBadge
            keyBadgeLabel.textColor = accentColor
            backgroundColor = isPrimaryMain
                ? UIColor(hex: "#4AF2A1", alpha: 0.22)
                : UIColor(hex: "#080E1A", alpha: 0.74)
            layer.borderColor = (isPrimaryMain ? UIColor(hex: "#4AF2A1") : accentColor.withAlphaComponent(0.75)).cgColor
        }
        setNeedsLayout()
    }

    func setHighlighted(_ highlighted: Bool, toggled: Bool) {
        let active = highlighted || toggled
        UIView.animate(withDuration: 0.08) {
            self.transform = highlighted ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
            self.layer.borderColor = (active ? UIColor(hex: "#4AF2A1") : self.accentColor.withAlphaComponent(0.75)).cgColor
            self.backgroundColor = active
                ? UIColor(hex: "#4AF2A1", alpha: 0.34)
                : (self.isPrimaryMain ? UIColor(hex: "#4AF2A1", alpha: 0.22) : UIColor(hex: "#080E1A", alpha: 0.74))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = (style == .circle) ? min(bounds.width, bounds.height) * 0.5 : bounds.height * 0.5
        if style == .pill {
            titleLabel.frame = bounds.insetBy(dx: 8, dy: 2)
            keyBadgeLabel.isHidden = true
        } else {
            keyBadgeLabel.isHidden = false
            let h = bounds.height
            titleLabel.frame = CGRect(x: 4, y: h * 0.22, width: bounds.width - 8, height: h * 0.32)
            keyBadgeLabel.frame = CGRect(x: 4, y: h * 0.54, width: bounds.width - 8, height: h * 0.26)
        }
    }
}

private final class DialSlotView: UIView {
    var itemIndex: Int = -1
    private let keyLabel = UILabel()
    private let subLabel = UILabel()
    private var accentColor: UIColor = UIColor(hex: "#4AF2A1")

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.borderWidth = 2.0

        keyLabel.textAlignment = .center
        keyLabel.font = .monospacedSystemFont(ofSize: 13, weight: .bold)
        keyLabel.textColor = .white
        keyLabel.adjustsFontSizeToFitWidth = true
        keyLabel.minimumScaleFactor = 0.7
        addSubview(keyLabel)

        subLabel.textAlignment = .center
        subLabel.font = .systemFont(ofSize: 10, weight: .medium)
        subLabel.textColor = UIColor.white.withAlphaComponent(0.72)
        subLabel.adjustsFontSizeToFitWidth = true
        subLabel.minimumScaleFactor = 0.7
        addSubview(subLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(slot: CustomKeySlot, accentColor: UIColor, editMode: Bool) {
        self.accentColor = accentColor
        if !slot.action.isAssigned {
            keyLabel.text = editMode ? "+" : "·"
            subLabel.text = editMode ? "空槽" : ""
            backgroundColor = UIColor(hex: "#080E1A", alpha: 0.45)
            layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        } else {
            keyLabel.text = slot.action.shortKeyBadge
            subLabel.text = slot.label
            backgroundColor = UIColor(hex: "#080E1A", alpha: 0.80)
            layer.borderColor = accentColor.withAlphaComponent(0.85).cgColor
        }
    }

    func setHighlighted(_ active: Bool) {
        backgroundColor = active ? accentColor.withAlphaComponent(0.38) : UIColor(hex: "#080E1A", alpha: 0.80)
    }

    func flashTap() {
        setHighlighted(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
            self?.setHighlighted(false)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        keyLabel.frame = CGRect(x: 4, y: h * 0.20, width: bounds.width - 8, height: h * 0.34)
        subLabel.frame = CGRect(x: 4, y: h * 0.54, width: bounds.width - 8, height: h * 0.26)
    }
}
