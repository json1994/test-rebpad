import SwiftUI
import UIKit

struct StreamSessionConfig {
    let host: String
    let serverInfo: SunshineServerInfo
    let launchResult: LaunchResult
    let width: Int
    let height: Int
    let fps: Int
    let bitrateKbps: Int
    let useHEVC: Bool
}

/// Fullscreen landscape game-mode streaming controller hosting MetalVideoRenderer,
/// StreamTouchView, edge-gesture deferral, idle-timer lock, and a collapsible floating menu pill.
final class StreamViewController: UIViewController, MoonlightBridgeDelegate, GameOverlayViewDelegate {
    private let config: StreamSessionConfig
    private let onDismiss: () -> Void

    private let bridge = MoonlightBridge()
    private var renderer: MetalVideoRenderer?
    private var decoder: VideoToolboxDecoder?
    private let touchView = StreamTouchView()
    private let gameOverlay = GameOverlayView(profile: GameLayoutStore.shared.activeProfile)

    // Collapsible floating game-mode toolbar
    private let menuContainer = UIStackView()
    private let togglePillButton = UIButton(type: .system)
    private let expandedBar = UIStackView()
    private let statusLabel = UILabel()
    private let overlayToggleButton = UIButton(type: .system)
    private let editLayoutButton = UIButton(type: .system)
    private let layoutSettingsButton = UIButton(type: .system)
    private let modeButton = UIButton(type: .system)
    private let keyboardButton = UIButton(type: .system)
    private var isMenuExpanded = false
    private var isCleanedUp = false

    private var statsTimer: Timer?
    private let statsLock = NSLock()
    private var frameCountWindow: Int = 0
    private var lastDecodeMs: Double = 0
    private var activeCodecName: String = ""

    init(config: StreamSessionConfig, onDismiss: @escaping () -> Void) {
        self.config = config
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Game Mode Immersion Settings

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { false }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        // Enter immersive landscape game mode
        UIApplication.shared.isIdleTimerDisabled = true
        RePadAppDelegate.setOrientation(.landscape, preferred: .landscapeRight)

        // 1. Metal Renderer
        if let metalRenderer = MetalVideoRenderer(frame: view.bounds) {
            self.renderer = metalRenderer
            let mtkView = metalRenderer.mtkView
            mtkView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(mtkView)
            NSLayoutConstraint.activate([
                mtkView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                mtkView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                mtkView.topAnchor.constraint(equalTo: view.topAnchor),
                mtkView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }

        // 2. Touch Control Layer (direct touch / trackpad underneath game overlay)
        touchView.translatesAutoresizingMaskIntoConstraints = false
        touchView.bridge = bridge
        touchView.videoResolution = CGSize(width: config.width, height: config.height)
        touchView.videoRectProvider = { [weak self] in
            self?.renderer?.mainVideoRect ?? self?.view.bounds ?? .zero
        }
        view.addSubview(touchView)
        NSLayoutConstraint.activate([
            touchView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            touchView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            touchView.topAnchor.constraint(equalTo: view.topAnchor),
            touchView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // 2.5. Game Overlay Layer (joystick + 4-slot rotary skill dial + custom keys)
        gameOverlay.translatesAutoresizingMaskIntoConstraints = false
        gameOverlay.attachBridge(bridge)
        gameOverlay.delegate = self
        gameOverlay.isHidden = !GameLayoutStore.shared.overlayEnabled
        view.addSubview(gameOverlay)
        NSLayoutConstraint.activate([
            gameOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            gameOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            gameOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            gameOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // 3. Collapsible Game-Mode Floating Menu
        setupFloatingMenu()

        // 4. VideoToolbox Decoder -> Metal Renderer
        decoder = VideoToolboxDecoder { [weak self] pixelBuffer, decodeMs in
            guard let self else { return }
            self.statsLock.lock()
            self.frameCountWindow += 1
            self.lastDecodeMs = decodeMs
            self.statsLock.unlock()
            self.renderer?.submitFrame(pixelBuffer)
        }

        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshStatsHUD()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )

        // 5. Start Moonlight/Sunshine stream
        bridge.delegate = self
        bridge.startStream(
            withAddress: config.host,
            appVersion: config.serverInfo.appVersion,
            gfeVersion: config.serverInfo.gfeVersion,
            rtspSessionUrl: config.launchResult.rtspSessionUrl,
            serverCodecModeSupport: Int32(config.serverInfo.serverCodecModeSupport),
            width: Int32(config.width),
            height: Int32(config.height),
            fps: Int32(config.fps),
            bitrate: Int32(config.bitrateKbps),
            useHEVC: config.useHEVC,
            riKeyData: config.launchResult.riKeyData,
            riKeyId: config.launchResult.riKeyId
        )
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        RePadAppDelegate.setOrientation(.landscape, preferred: .landscapeRight)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard self != nil else { return }
            RePadAppDelegate.setOrientation(.landscape, preferred: .landscapeRight)
        }
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        setNeedsStatusBarAppearanceUpdate()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        renderer?.mtkView.draw()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed || isMovingFromParent {
            cleanupSession()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        cleanupSession()
    }

    private func cleanupSession() {
        guard !isCleanedUp else { return }
        isCleanedUp = true
        statsTimer?.invalidate()
        statsTimer = nil
        gameOverlay.releaseAllActiveInputs()
        touchView.releaseAllActiveInputs()
        bridge.stopStream()
        decoder?.reset()
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = false
            RePadAppDelegate.setOrientation(.portrait, preferred: .portrait)
        }
    }

    @objc private func handleWillResignActive() {
        gameOverlay.releaseAllActiveInputs()
        touchView.releaseAllActiveInputs()
    }

    // MARK: - Collapsible Game-Mode Floating Menu

    private func setupFloatingMenu() {
        menuContainer.axis = .horizontal
        menuContainer.spacing = 6
        menuContainer.alignment = .center
        menuContainer.translatesAutoresizingMaskIntoConstraints = false
        menuContainer.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        menuContainer.layer.cornerRadius = 14
        menuContainer.layer.borderWidth = 0.5
        menuContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        menuContainer.layoutMargins = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        menuContainer.isLayoutMarginsRelativeArrangement = true

        // Always-visible compact toggle pill (shows live fps/rtt + tap to expand/collapse)
        togglePillButton.setTitle("RePad · 连接中", for: .normal)
        togglePillButton.setTitleColor(.systemGreen, for: .normal)
        togglePillButton.titleLabel?.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        togglePillButton.addTarget(self, action: #selector(toggleMenuExpanded), for: .touchUpInside)

        // Expandable controls
        expandedBar.axis = .horizontal
        expandedBar.spacing = 6
        expandedBar.alignment = .center
        expandedBar.isHidden = true

        statusLabel.text = ""
        statusLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        statusLabel.textColor = .lightGray

        configureButton(overlayToggleButton, title: GameLayoutStore.shared.overlayEnabled ? "键位:开" : "键位:关", action: #selector(toggleGameOverlay))
        configureButton(editLayoutButton, title: "编辑", action: #selector(toggleEditLayout))
        configureButton(layoutSettingsButton, title: "配置", action: #selector(openLayoutSettings))
        configureButton(modeButton, title: "直触", action: #selector(toggleMode))
        configureButton(keyboardButton, title: "键盘", action: #selector(toggleKeyboard))

        let closeBtn = UIButton(type: .system)
        configureButton(closeBtn, title: "断开", action: #selector(disconnectTapped), tint: .systemRed)

        [statusLabel, overlayToggleButton, editLayoutButton, layoutSettingsButton, modeButton, keyboardButton, closeBtn].forEach {
            expandedBar.addArrangedSubview($0)
        }
        refreshOverlayToolbarState()

        menuContainer.addArrangedSubview(togglePillButton)
        menuContainer.addArrangedSubview(expandedBar)

        view.addSubview(menuContainer)
        NSLayoutConstraint.activate([
            menuContainer.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            menuContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        ])
    }

    private func configureButton(_ button: UIButton, title: String, action: Selector, tint: UIColor = .white) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(tint, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        button.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        button.layer.cornerRadius = 8
        button.contentEdgeInsets = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    @objc private func toggleMenuExpanded() {
        isMenuExpanded.toggle()
        UIView.animate(withDuration: 0.18) {
            self.expandedBar.isHidden = !self.isMenuExpanded
            self.menuContainer.layoutIfNeeded()
        }
    }

    @objc private func toggleGameOverlay() {
        let next = !GameLayoutStore.shared.overlayEnabled
        GameLayoutStore.shared.overlayEnabled = next
        if !next {
            gameOverlay.releaseAllActiveInputs()
            gameOverlay.isEditMode = false
        }
        gameOverlay.isHidden = !next
        refreshOverlayToolbarState()
    }

    @objc private func toggleEditLayout() {
        if !GameLayoutStore.shared.overlayEnabled {
            GameLayoutStore.shared.overlayEnabled = true
            gameOverlay.isHidden = false
        }
        gameOverlay.isEditMode.toggle()
        refreshOverlayToolbarState()
    }

    @objc private func openLayoutSettings() {
        gameOverlay.releaseAllActiveInputs()
        let store = GameLayoutStore.shared
        let sheet = LayoutSettingsSheet(
            profile: store.activeProfile,
            allProfiles: store.profiles,
            onSelectProfile: { [weak self] id in
                store.selectProfile(id: id)
                self?.gameOverlay.profile = store.activeProfile
            },
            onCreateProfile: { [weak self] name in
                let created = store.createNewProfile(named: name)
                self?.gameOverlay.profile = created
                return created
            },
            onResetDefault: { [weak self] in
                store.resetActiveProfileToDefault()
                let reset = store.activeProfile
                self?.gameOverlay.profile = reset
                return reset
            },
            onSave: { [weak self] updated in
                store.updateActiveProfile(updated)
                self?.gameOverlay.profile = updated
                self?.dismiss(animated: true)
            },
            onClose: { [weak self] in
                self?.dismiss(animated: true)
            }
        )
        let host = UIHostingController(rootView: sheet)
        host.modalPresentationStyle = .formSheet
        present(host, animated: true)
    }

    private func refreshOverlayToolbarState() {
        let on = GameLayoutStore.shared.overlayEnabled
        overlayToggleButton.setTitle(on ? "键位:开" : "键位:关", for: .normal)
        overlayToggleButton.setTitleColor(on ? UIColor(hex: "#4AF2A1") : .lightGray, for: .normal)
        let editing = gameOverlay.isEditMode
        editLayoutButton.setTitle(editing ? "完成" : "编辑", for: .normal)
        editLayoutButton.setTitleColor(editing ? UIColor(hex: "#4AF2A1") : .white, for: .normal)
        editLayoutButton.backgroundColor = editing
            ? UIColor(hex: "#4AF2A1", alpha: 0.25)
            : UIColor.white.withAlphaComponent(0.16)
    }

    // MARK: - GameOverlayViewDelegate

    func gameOverlayDidSelectSlotForEdit(_ target: SlotTargetRef) {
        let profile = GameLayoutStore.shared.activeProfile
        let (title, currentSlot): (String, CustomKeySlot) = {
            switch target {
            case .centerMain:
                return ("中心主攻键", profile.centerMain)
            case .bottomSub(let idx):
                return ("横排副键 \(idx + 1)", profile.bottomSubKeys[idx])
            case .leftAux(let idx):
                return ("左侧预留槽 \(idx + 1)", profile.leftAuxKeys[idx])
            case .topLeft(let idx):
                return ("左上快捷槽 \(idx + 1)", profile.topLeftKeys[idx])
            case .topRight(let idx):
                return ("右上快捷槽 \(idx + 1)", profile.topRightKeys[idx])
            case .dialSlot(let pIdx, let sIdx):
                let pageName = profile.dial.pages[pIdx].name
                return ("\(pageName) · 槽 \(sIdx + 1)", profile.dial.pages[pIdx].slots[sIdx])
            }
        }()

        let sheet = SlotEditorSheet(
            slotTitleContext: title,
            slot: currentSlot,
            onSave: { [weak self] updatedSlot in
                var next = GameLayoutStore.shared.activeProfile
                switch target {
                case .centerMain:
                    next.centerMain = updatedSlot
                case .bottomSub(let idx):
                    if idx < next.bottomSubKeys.count { next.bottomSubKeys[idx] = updatedSlot }
                case .leftAux(let idx):
                    if idx < next.leftAuxKeys.count { next.leftAuxKeys[idx] = updatedSlot }
                case .topLeft(let idx):
                    if idx < next.topLeftKeys.count { next.topLeftKeys[idx] = updatedSlot }
                case .topRight(let idx):
                    if idx < next.topRightKeys.count { next.topRightKeys[idx] = updatedSlot }
                case .dialSlot(let pIdx, let sIdx):
                    if pIdx < next.dial.pages.count && sIdx < next.dial.pages[pIdx].slots.count {
                        next.dial.pages[pIdx].slots[sIdx] = updatedSlot
                    }
                }
                GameLayoutStore.shared.updateActiveProfile(next)
                self?.gameOverlay.profile = next
                self?.dismiss(animated: true)
            },
            onCancel: { [weak self] in
                self?.dismiss(animated: true)
            }
        )
        let host = UIHostingController(rootView: sheet)
        host.modalPresentationStyle = .formSheet
        present(host, animated: true)
    }

    func gameOverlayDidRequestSettings() {
        openLayoutSettings()
    }

    @objc private func toggleMode() {
        touchView.releaseAllActiveInputs()
        touchView.mode = (touchView.mode == .direct) ? .trackpad : .direct
        modeButton.setTitle(touchView.mode.rawValue, for: .normal)
    }

    @objc private func toggleKeyboard() {
        if touchView.isFirstResponder {
            touchView.resignFirstResponder()
        } else {
            touchView.becomeFirstResponder()
        }
    }

    @objc private func tapEsc() {
        bridge.sendKeyCode(0x1B, pressed: true, modifiers: 0)
        bridge.sendKeyCode(0x1B, pressed: false, modifiers: 0)
    }

    @objc private func tapEnter() {
        bridge.sendKeyCode(0x0D, pressed: true, modifiers: 0)
        bridge.sendKeyCode(0x0D, pressed: false, modifiers: 0)
    }

    @objc private func disconnectTapped() {
        cleanupSession()
        onDismiss()
    }

    private func refreshStatsHUD() {
        statsLock.lock()
        let fps = frameCountWindow
        let dec = lastDecodeMs
        frameCountWindow = 0
        statsLock.unlock()
        guard !activeCodecName.isEmpty else { return }
        let rtt = bridge.estimatedRttMs()
        let rttText = rtt >= 0 ? "\(rtt)ms" : "--"
        togglePillButton.setTitle("\(fps)fps · \(rttText)", for: .normal)
        statusLabel.text = "Dec \(String(format: "%.1f", dec))ms"
    }

    // MARK: - MoonlightBridgeDelegate

    func moonlightDidSetupVideo(with codec: RePadVideoCodec, width: Int32, height: Int32, fps: Int32) {
        decoder?.configure(codec: codec)
        DispatchQueue.main.async { [weak self] in
            self?.touchView.videoResolution = CGSize(width: Int(width), height: Int(height))
            self?.activeCodecName = codec == .HEVC ? "HEVC" : "H.264"
            self?.togglePillButton.setTitle("\(fps)fps · \(self?.activeCodecName ?? "")", for: .normal)
        }
    }

    func moonlightDidReceiveVideoAccessUnit(_ annexBData: Data, isKeyFrame: Bool, frameNumber: Int32) -> Bool {
        decoder?.decode(annexBData: annexBData, isKeyFrame: isKeyFrame) ?? true
    }

    func moonlightDidUpdateStage(_ stageName: String) {
        DispatchQueue.main.async { [weak self] in
            self?.togglePillButton.setTitle(stageName, for: .normal)
        }
    }

    func moonlightDidConnect() {
        DispatchQueue.main.async { [weak self] in
            self?.togglePillButton.setTitleColor(.systemGreen, for: .normal)
        }
    }

    func moonlightDidDisconnectWithError(_ errorMessage: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let msg = errorMessage {
                self.togglePillButton.setTitleColor(.systemRed, for: .normal)
                self.togglePillButton.setTitle("断开: \(msg)", for: .normal)
                self.isMenuExpanded = true
                self.expandedBar.isHidden = false
            } else {
                self.onDismiss()
            }
        }
    }

    func moonlightDidLog(_ message: String) {
        print("[Moonlight] \(message)")
    }
}

/// SwiftUI wrapper to present StreamViewController fullscreen.
struct StreamViewContainer: UIViewControllerRepresentable {
    let config: StreamSessionConfig
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> StreamViewController {
        StreamViewController(config: config, onDismiss: onDismiss)
    }

    func updateUIViewController(_ uiViewController: StreamViewController, context: Context) {}
}
