import AVFoundation
import SwiftUI

struct HostConnectView: View {
    @AppStorage("repad_last_host") private var hostAddress: String = ""
    @AppStorage("repad_resolution") private var resolutionIndex: Int = 1 // 0: 720p, 1: 1080p
    @AppStorage("repad_fps") private var fps: Int = 60
    @AppStorage("repad_bitrate") private var bitrateMbps: Int = 15
    @AppStorage("repad_hevc") private var useHEVC: Bool = true

    @State private var client = SunshineClient()
    @State private var serverInfo: SunshineServerInfo?
    @State private var apps: [SunshineApp] = []
    @State private var presetPinInput: String = ""
    @State private var statusText: String = "扫描 RePad Desktop 二维码，或输入主机 IP + 预设 PIN 连接"
    @State private var errorText: String?
    @State private var pairingPin: String?
    @State private var isBusy: Bool = false
    @State private var showQRScanner: Bool = false
    @State private var activeStreamConfig: StreamSessionConfig?

    private var streamDimensions: (Int, Int) {
        resolutionIndex == 0 ? (1280, 720) : (1920, 1080)
    }

    private var trimmedPin: String {
        presetPinInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasValidPresetPin: Bool {
        trimmedPin.count == 4 && trimmedPin.allSatisfy(\.isNumber)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("快速连接（RePad Desktop）") {
                    Button {
                        showQRScanner = true
                    } label: {
                        HStack {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("扫码快速配对 / 连接")
                                    .fontWeight(.semibold)
                                Text("扫描电脑端 RePad Desktop 二维码免输 IP 与 PIN")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                    .disabled(isBusy)

                    TextField("电脑局域网 IP（如 192.168.1.10）", text: $hostAddress)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    HStack {
                        TextField("桌面端 4 位预设 PIN（可选）", text: $presetPinInput)
                            .keyboardType(.numberPad)
                            .onChange(of: presetPinInput) { newVal in
                                let filtered = String(newVal.filter(\.isNumber).prefix(4))
                                if filtered != newVal {
                                    presetPinInput = filtered
                                }
                            }
                        if !presetPinInput.isEmpty {
                            Button("清空") { presetPinInput = "" }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        Task { await connectHost(autoPairWithPresetPin: hasValidPresetPin) }
                    } label: {
                        HStack {
                            Text(isBusy ? "连接中..." : (hasValidPresetPin ? "连接并自动配对" : "检查主机状态"))
                            Spacer()
                            if isBusy { ProgressView() }
                        }
                    }
                    .disabled(trimmedHost().isEmpty || isBusy)
                }

                if let pin = pairingPin {
                    Section("传统手动配对") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("请在电脑浏览器打开 https://localhost:47990/pin 输入下方 PIN：")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(pin)
                                .font(.system(size: 40, weight: .bold, design: .monospaced))
                                .foregroundStyle(.blue)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 6)
                        }
                    }
                }

                if let info = serverInfo {
                    Section("主机信息") {
                        LabeledContent("主机名", value: info.hostName)
                        LabeledContent("配对状态", value: info.pairStatus ? "已配对 ✅" : "未配对")

                        if !info.pairStatus {
                            if hasValidPresetPin {
                                Button("使用预设 PIN (\(trimmedPin)) 自动配对") {
                                    Task { await startPresetPinPairing(pin: trimmedPin) }
                                }
                                .disabled(isBusy)
                            }
                            Button("生成随机 PIN（传统 Web UI 配对）") {
                                Task { await startManualPairing() }
                            }
                            .foregroundStyle(.secondary)
                            .disabled(isBusy)
                        }
                    }

                    if info.pairStatus {
                        Section("应用列表（点击开始串流）") {
                            if apps.isEmpty {
                                Text("未获取到应用，请确认主机已配置 Desktop")
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(apps) { app in
                                    Button {
                                        Task { await launchApp(app) }
                                    } label: {
                                        HStack {
                                            Image(systemName: "desktopcomputer")
                                            Text(app.title)
                                            Spacer()
                                            Image(systemName: "play.fill")
                                                .foregroundStyle(.blue)
                                        }
                                    }
                                    .disabled(isBusy)
                                }
                            }
                        }
                    }
                }

                Section("串流参数") {
                    Picker("分辨率", selection: $resolutionIndex) {
                        Text("720p (1280×720)").tag(0)
                        Text("1080p (1920×1080)").tag(1)
                    }
                    Picker("帧率", selection: $fps) {
                        Text("30 FPS").tag(30)
                        Text("60 FPS").tag(60)
                    }
                    Picker("码率", selection: $bitrateMbps) {
                        Text("8 Mbps").tag(8)
                        Text("15 Mbps").tag(15)
                        Text("25 Mbps").tag(25)
                    }
                    Toggle("优先使用 H.265 (HEVC)", isOn: $useHEVC)
                }

                Section("状态") {
                    Text(statusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let err = errorText {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("RePad")
        }
        .sheet(isPresented: $showQRScanner) {
            QRScannerSheet { scannedString in
                showQRScanner = false
                handleScannedQR(scannedString)
            } onCancel: {
                showQRScanner = false
            }
        }
        .fullScreenCover(item: $activeStreamConfig) { cfg in
            StreamViewContainer(config: cfg) {
                activeStreamConfig = nil
            }
            .ignoresSafeArea()
        }
    }

    private func trimmedHost() -> String {
        hostAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor
    private func handleScannedQR(_ payload: String) {
        guard let components = URLComponents(string: payload),
              components.scheme?.lowercased() == "repad",
              components.host?.lowercased() == "pair" else {
            errorText = "无法识别该二维码，请扫描 RePad Desktop 中的配对二维码"
            return
        }
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item -> (String, String)? in
            guard let val = item.value else { return nil }
            return (item.name.lowercased(), val)
        })
        guard let host = items["host"], !host.isEmpty else {
            errorText = "二维码缺少主机 IP 信息"
            return
        }

        hostAddress = host
        let pin = items["pin"] ?? ""
        presetPinInput = String(pin.filter(\.isNumber).prefix(4))
        errorText = nil
        statusText = "已识别主机 \(items["name"] ?? host)，正在自动连接..."

        Task {
            await connectHost(autoPairWithPresetPin: !presetPinInput.isEmpty)
        }
    }

    @MainActor
    private func connectHost(autoPairWithPresetPin: Bool = false) async {
        let host = trimmedHost()
        guard !host.isEmpty else { return }
        isBusy = true
        errorText = nil
        statusText = "正在查询 \(host)..."

        do {
            let info = try await client.fetchServerInfo(host: host)
            serverInfo = info
            if info.pairStatus {
                statusText = "已连接到 \(info.hostName)，正在读取应用列表..."
                apps = try await client.fetchApps(host: host, httpsPort: info.httpsPort)
                statusText = "已就绪：点击 Desktop 即可开始控制电脑"
                isBusy = false
            } else if autoPairWithPresetPin && hasValidPresetPin {
                isBusy = false
                await startPresetPinPairing(pin: trimmedPin)
            } else {
                apps = []
                statusText = "已发现主机 \(info.hostName)，请输入桌面端 4 位预设 PIN 或点击配对"
                isBusy = false
            }
        } catch {
            errorText = error.localizedDescription
            statusText = "连接失败，请确认手机与电脑在同一 Wi-Fi 且 RePad Desktop 主机已启动"
            isBusy = false
        }
    }

    @MainActor
    private func startPresetPinPairing(pin: String) async {
        let host = trimmedHost()
        guard !host.isEmpty else { return }
        isBusy = true
        errorText = nil
        statusText = "正在使用预设 PIN 自动完成加密配对..."
        defer { isBusy = false }

        do {
            try await client.pair(host: host, presetPin: pin)
            statusText = "预设 PIN 配对成功！正在加载桌面..."
            let info = try await client.fetchServerInfo(host: host)
            serverInfo = info
            if info.pairStatus {
                apps = try await client.fetchApps(host: host, httpsPort: info.httpsPort)
                statusText = "配对完成并已就绪：点击 Desktop 即可开始控制"
            }
        } catch {
            errorText = error.localizedDescription
            statusText = "预设 PIN 配对未完成"
        }
    }

    @MainActor
    private func startManualPairing() async {
        let host = trimmedHost()
        guard !host.isEmpty else { return }
        isBusy = true
        errorText = nil
        statusText = "等待在电脑浏览器输入 PIN..."
        defer {
            isBusy = false
            pairingPin = nil
        }

        do {
            try await client.pair(host: host) { pin in
                self.pairingPin = pin
            }
            statusText = "配对成功！正在刷新应用列表..."
            let info = try await client.fetchServerInfo(host: host)
            serverInfo = info
            if info.pairStatus {
                apps = try await client.fetchApps(host: host, httpsPort: info.httpsPort)
                statusText = "已就绪：点击 Desktop 即可开始控制电脑"
            }
        } catch {
            errorText = error.localizedDescription
            statusText = "配对未完成"
        }
    }

    @MainActor
    private func launchApp(_ app: SunshineApp) async {
        guard let info = serverInfo else { return }
        let host = trimmedHost()
        isBusy = true
        errorText = nil
        statusText = "正在启动 \(app.title)..."
        defer { isBusy = false }

        do {
            let (w, h) = streamDimensions
            let launch = try await client.launchOrResume(
                host: host,
                httpsPort: info.httpsPort,
                appId: app.id,
                currentGame: info.currentGame,
                width: w,
                height: h,
                fps: fps
            )
            RePadAppDelegate.setOrientation(.landscape, preferred: .landscapeRight)
            activeStreamConfig = StreamSessionConfig(
                host: host,
                serverInfo: info,
                launchResult: launch,
                width: w,
                height: h,
                fps: fps,
                bitrateKbps: bitrateMbps * 1000,
                useHEVC: useHEVC
            )
            statusText = "串流已启动"
        } catch {
            errorText = error.localizedDescription
            statusText = "启动串流失败"
        }
    }
}

extension StreamSessionConfig: Identifiable {
    var id: String { launchResult.rtspSessionUrl }
}

// MARK: - Native AVFoundation QR Scanner Sheet (Zero Dependencies)

private struct QRScannerSheet: View {
    let onScan: (String) -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            QRScannerRepresentable(onScan: onScan)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Spacer()
                    Button {
                        onCancel()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title)
                            .foregroundStyle(.white.opacity(0.9))
                            .padding()
                    }
                }
                Spacer()
                Text("对准电脑端 RePad Desktop 的配对二维码")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(.bottom, 44)
            }
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        QRScannerViewController(onScan: onScan)
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

private final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let onScan: (String) -> Void
    private let captureSession = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var hasScanned = false

    init(onScan: @escaping (String) -> Void) {
        self.onScan = onScan
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        guard let videoDevice = AVCaptureDevice.default(for: .video),
              let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
              captureSession.canAddInput(videoInput) else {
            showFallbackLabel("无法访问相机，请检查系统相机权限")
            return
        }
        captureSession.addInput(videoInput)

        let metadataOutput = AVCaptureMetadataOutput()
        guard captureSession.canAddOutput(metadataOutput) else {
            showFallbackLabel("无法初始化二维码扫描")
            return
        }
        captureSession.addOutput(metadataOutput)
        metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
        metadataOutput.metadataObjectTypes = [.qr]

        let preview = AVCaptureVideoPreviewLayer(session: captureSession)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        previewLayer = preview

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.captureSession.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if captureSession.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.captureSession.stopRunning()
            }
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !hasScanned,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              obj.type == .qr,
              let value = obj.stringValue else {
            return
        }
        hasScanned = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        captureSession.stopRunning()
        onScan(value)
    }

    private func showFallbackLabel(_ text: String) {
        let lbl = UILabel()
        lbl.text = text
        lbl.textColor = .white
        lbl.textAlignment = .center
        lbl.numberOfLines = 0
        lbl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            lbl.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            lbl.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            lbl.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
    }
}
