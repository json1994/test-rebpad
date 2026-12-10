import Foundation
import UIKit

struct SunshineServerInfo {
    let hostName: String
    let appVersion: String
    let gfeVersion: String
    let pairStatus: Bool
    let currentGame: Int
    let serverCodecModeSupport: Int
    let httpsPort: Int
}

struct SunshineApp: Identifiable, Hashable {
    let id: Int
    let title: String
}

struct LaunchResult {
    let rtspSessionUrl: String
    let riKeyData: Data
    let riKeyId: Int32
}

enum SunshineError: LocalizedError {
    case invalidURL
    case network(String)
    case xmlParse(String)
    case pairingFailed(String)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "无效的主机地址"
        case .network(let m): return "网络错误: \(m)"
        case .xmlParse(let m): return "响应解析失败: \(m)"
        case .pairingFailed(let m): return "配对失败: \(m)"
        case .launchFailed(let m): return "启动串流失败: \(m)"
        }
    }
}

/// Handles GameStream/Sunshine HTTP (:47989) & HTTPS mTLS (:47984) control APIs.
final class SunshineClient: NSObject, URLSessionDelegate {
    private let identity = ClientIdentity.shared
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 120 // Pairing holds getservercert open waiting for PIN entry
        cfg.timeoutIntervalForResource = 120
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    // MARK: - URLSessionDelegate (Self-signed server trust + Client mTLS identity)

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else if method == NSURLAuthenticationMethodClientCertificate {
            completionHandler(.useCredential, identity.urlCredential)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    // MARK: - Public APIs

    func fetchServerInfo(host: String, httpPort: Int = 47989, httpsPort: Int = 47984) async throws -> SunshineServerInfo {
        let uid = identity.uniqueId
        let uuid = UUID().uuidString.lowercased()

        // Try HTTPS first so Sunshine checks our mTLS client certificate and reports accurate PairStatus
        if let httpsURL = URL(string: "https://\(host):\(httpsPort)/serverinfo?uniqueid=\(uid)&uuid=\(uuid)"),
           let xml = try? await getXML(url: httpsURL, timeout: 6) {
            return parseServerInfo(xml: xml, fallbackHost: host, defaultHttpsPort: httpsPort)
        }

        // Fallback to HTTP (:47989) for unpaired hosts
        guard let httpURL = URL(string: "http://\(host):\(httpPort)/serverinfo?uniqueid=\(uid)&uuid=\(uuid)") else {
            throw SunshineError.invalidURL
        }
        let xml = try await getXML(url: httpURL, timeout: 6)
        return parseServerInfo(xml: xml, fallbackHost: host, defaultHttpsPort: httpsPort)
    }

    /// Executes the 5-step Sunshine PIN pairing flow.
    /// When `presetPin` is provided (4 digits from RePad Desktop), completes pairing automatically
    /// without manual Web UI confirmation. Otherwise generates a random 4-digit PIN and invokes `onPinGenerated`.
    func pair(
        host: String,
        httpPort: Int = 47989,
        httpsPort: Int = 47984,
        presetPin: String? = nil,
        onPinGenerated: (@MainActor (String) -> Void)? = nil
    ) async throws {
        let trimmedPreset = presetPin?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPreset = (trimmedPreset?.count == 4 && trimmedPreset?.allSatisfy(\.isNumber) == true)
        let pin = isPreset ? trimmedPreset! : String(format: "%04d", Int.random(in: 0...9999))
        if !isPreset, let onPinGenerated {
            await onPinGenerated(pin)
        }

        let salt = RePadCrypto.randomBytes(16)
        let saltHex = salt.hexString
        var saltAndPin = Data(salt)
        saltAndPin.append(contentsOf: pin.utf8)
        let aesKey = RePadCrypto.sha256(saltAndPin).prefix(16)

        let uid = identity.uniqueId
        let certHex = identity.certPEM.hexString
        let rawDeviceName = await MainActor.run { UIDevice.current.name }
        let safeDeviceName = rawDeviceName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "RePad-iOS"

        // Step 1: getservercert (immediate when host has preset PIN enabled; otherwise waits for Web UI)
        let url1 = try makeURL(
            "http://\(host):\(httpPort)/pair?uniqueid=\(uid)&uuid=\(UUID().uuidString.lowercased())&devicename=\(safeDeviceName)&updateState=1&phrase=getservercert&clientversion=1&salt=\(saltHex)&clientcert=\(certHex)"
        )
        let xml1 = try await getXML(url: url1, timeout: isPreset ? 15 : 120)
        guard xml1["paired"] == "1", let plainCertHex = xml1["plaincert"], let serverCertPEM = Data(hexString: plainCertHex) else {
            throw SunshineError.pairingFailed(xml1["_status_message"] ?? "主机未返回证书（请确认桌面端已开启预设 PIN 且 PIN 正确）")
        }

        // Step 2: clientchallenge
        let clientChallenge = RePadCrypto.randomBytes(16)
        guard let encChallenge = RePadCrypto.aes128EcbEncrypt(clientChallenge, key: Data(aesKey)) else {
            throw SunshineError.pairingFailed("加密 clientChallenge 失败")
        }
        let url2 = try makeURL(
            "http://\(host):\(httpPort)/pair?uniqueid=\(uid)&uuid=\(UUID().uuidString.lowercased())&devicename=\(safeDeviceName)&updateState=1&clientchallenge=\(encChallenge.hexString)"
        )
        let xml2 = try await getXML(url: url2, timeout: 15)
        guard xml2["paired"] == "1",
              let respHex = xml2["challengeresponse"],
              let encResp = Data(hexString: respHex),
              let decResp = RePadCrypto.aes128EcbDecrypt(encResp, key: Data(aesKey)),
              decResp.count >= 48 else {
            throw SunshineError.pairingFailed("主机挑战响应解密失败（PIN 不正确）")
        }
        let serverResponseHash = decResp.subdata(in: 0..<32)
        let serverChallenge = decResp.subdata(in: 32..<48)

        // Step 3: serverchallengeresp
        let clientSecret = RePadCrypto.randomBytes(16)
        guard let clientCertSig = RePadCrypto.x509Signature(fromCertPEM: identity.certPEM) else {
            throw SunshineError.pairingFailed("无法提取客户端证书签名")
        }
        var clientHashInput = Data()
        clientHashInput.append(serverChallenge)
        clientHashInput.append(clientCertSig)
        clientHashInput.append(clientSecret)
        let clientHash = RePadCrypto.sha256(clientHashInput)
        guard let encClientHash = RePadCrypto.aes128EcbEncrypt(clientHash, key: Data(aesKey)) else {
            throw SunshineError.pairingFailed("加密 clientHash 失败")
        }

        let url3 = try makeURL(
            "http://\(host):\(httpPort)/pair?uniqueid=\(uid)&uuid=\(UUID().uuidString.lowercased())&devicename=\(safeDeviceName)&updateState=1&serverchallengeresp=\(encClientHash.hexString)"
        )
        let xml3 = try await getXML(url: url3, timeout: 15)
        guard xml3["paired"] == "1",
              let secretHex = xml3["pairingsecret"],
              let pairingSecret = Data(hexString: secretHex),
              pairingSecret.count > 16 else {
            throw SunshineError.pairingFailed("主机未返回 pairingsecret")
        }

        let serverSecret = pairingSecret.subdata(in: 0..<16)
        let serverSig = pairingSecret.subdata(in: 16..<pairingSecret.count)

        guard let serverCertSig = RePadCrypto.x509Signature(fromCertPEM: serverCertPEM) else {
            throw SunshineError.pairingFailed("无法提取主机证书签名")
        }
        var verifyHashInput = Data()
        verifyHashInput.append(clientChallenge)
        verifyHashInput.append(serverCertSig)
        verifyHashInput.append(serverSecret)
        let expectedServerHash = RePadCrypto.sha256(verifyHashInput)
        guard expectedServerHash == serverResponseHash else {
            throw SunshineError.pairingFailed("PIN 不匹配（请核对 RePad Desktop 上显示的 4 位 PIN 码）")
        }
        guard RePadCrypto.verifySHA256(serverSecret, signature: serverSig, certPEM: serverCertPEM) else {
            throw SunshineError.pairingFailed("主机证书签名验证失败")
        }

        // Step 4: clientpairingsecret
        guard let clientSig = RePadCrypto.signSHA256(clientSecret, privateKeyPEM: identity.keyPEM) else {
            throw SunshineError.pairingFailed("客户端签名失败")
        }
        var clientPairingSecret = Data(clientSecret)
        clientPairingSecret.append(clientSig)
        let url4 = try makeURL(
            "http://\(host):\(httpPort)/pair?uniqueid=\(uid)&uuid=\(UUID().uuidString.lowercased())&devicename=\(safeDeviceName)&updateState=1&clientpairingsecret=\(clientPairingSecret.hexString)"
        )
        let xml4 = try await getXML(url: url4, timeout: 15)
        guard xml4["paired"] == "1" else {
            throw SunshineError.pairingFailed(xml4["_status_message"] ?? "主机拒绝客户端配对密钥")
        }

        // Step 5: pairchallenge over HTTPS mTLS (:47984)
        let url5 = try makeURL(
            "https://\(host):\(httpsPort)/pair?uniqueid=\(uid)&uuid=\(UUID().uuidString.lowercased())&devicename=\(safeDeviceName)&updateState=1&phrase=pairchallenge"
        )
        let xml5 = try await getXML(url: url5, timeout: 15)
        guard xml5["paired"] == "1" else {
            throw SunshineError.pairingFailed("HTTPS mTLS 最终校验失败")
        }
    }

    func fetchApps(host: String, httpsPort: Int = 47984) async throws -> [SunshineApp] {
        let uid = identity.uniqueId
        let url = try makeURL("https://\(host):\(httpsPort)/applist?uniqueid=\(uid)&uuid=\(UUID().uuidString.lowercased())")
        let data = try await getRawData(url: url, timeout: 10)
        let parser = AppListXMLParser()
        return parser.parse(data: data)
    }

    func launchOrResume(
        host: String,
        httpsPort: Int = 47984,
        appId: Int,
        currentGame: Int,
        width: Int,
        height: Int,
        fps: Int
    ) async throws -> LaunchResult {
        let uid = identity.uniqueId
        let riKey = RePadCrypto.randomBytes(16)
        let riKeyId = Int32.random(in: 1...Int32.max)
        let verb = (currentGame == appId && currentGame != 0) ? "resume" : "launch"

        let query = [
            "uniqueid=\(uid)",
            "uuid=\(UUID().uuidString.lowercased())",
            "appid=\(appId)",
            "mode=\(width)x\(height)x\(fps)",
            "additionalStates=1",
            "sops=0",
            "rikey=\(riKey.hexString)",
            "rikeyid=\(riKeyId)",
            "localAudioPlayMode=0",
            "surroundAudioInfo=196610",
            "remoteControllersBitmap=0",
            "gcmap=0",
            "gcpersist=0",
        ].joined(separator: "&")

        // If another app is running, cancel first so /launch succeeds cleanly
        if currentGame != 0 && currentGame != appId {
            _ = try? await cancel(host: host, httpsPort: httpsPort)
        }

        let url = try makeURL("https://\(host):\(httpsPort)/\(verb)?\(query)")
        let xml = try await getXML(url: url, timeout: 20)
        if let sessionUrl = xml["sessionUrl0"], !sessionUrl.isEmpty {
            return LaunchResult(rtspSessionUrl: sessionUrl, riKeyData: riKey, riKeyId: riKeyId)
        }
        throw SunshineError.launchFailed(xml["_status_message"] ?? "主机未返回 sessionUrl0")
    }

    func cancel(host: String, httpsPort: Int = 47984) async throws {
        let uid = identity.uniqueId
        let url = try makeURL("https://\(host):\(httpsPort)/cancel?uniqueid=\(uid)&uuid=\(UUID().uuidString.lowercased())")
        _ = try await getRawData(url: url, timeout: 8)
    }

    // MARK: - Helpers

    private func makeURL(_ str: String) throws -> URL {
        guard let url = URL(string: str) else { throw SunshineError.invalidURL }
        return url
    }

    private func getRawData(url: URL, timeout: TimeInterval) async throws -> Data {
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        do {
            let (data, _) = try await session.data(for: req)
            return data
        } catch {
            throw SunshineError.network(error.localizedDescription)
        }
    }

    private func getXML(url: URL, timeout: TimeInterval) async throws -> [String: String] {
        let data = try await getRawData(url: url, timeout: timeout)
        let parser = FlatXMLParser()
        return parser.parse(data: data)
    }

    private func parseServerInfo(xml: [String: String], fallbackHost: String, defaultHttpsPort: Int) -> SunshineServerInfo {
        SunshineServerInfo(
            hostName: xml["hostname"] ?? fallbackHost,
            appVersion: xml["appversion"] ?? "7.1.431.-1",
            gfeVersion: xml["GfeVersion"] ?? "3.23.0.74",
            pairStatus: xml["PairStatus"] == "1",
            currentGame: Int(xml["currentgame"] ?? "0") ?? 0,
            serverCodecModeSupport: Int(xml["ServerCodecModeSupport"] ?? "1") ?? 1,
            httpsPort: Int(xml["HttpsPort"] ?? "\(defaultHttpsPort)") ?? defaultHttpsPort
        )
    }
}

// MARK: - Lightweight XML Parsers

private final class FlatXMLParser: NSObject, XMLParserDelegate {
    private var result: [String: String] = [:]
    private var currentElement = ""
    private var currentText = ""

    func parse(data: Data) -> [String: String] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        currentText = ""
        if elementName == "root" {
            if let code = attributeDict["status_code"] { result["_status_code"] = code }
            if let msg = attributeDict["status_message"] { result["_status_message"] = msg }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && elementName != "root" {
            result[elementName] = trimmed
        }
        currentText = ""
    }
}

private final class AppListXMLParser: NSObject, XMLParserDelegate {
    private var apps: [SunshineApp] = []
    private var inApp = false
    private var currentElement = ""
    private var currentText = ""
    private var appId: Int?
    private var appTitle: String?

    func parse(data: Data) -> [SunshineApp] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return apps
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        currentText = ""
        if elementName == "App" {
            inApp = true
            appId = nil
            appTitle = nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if inApp {
            if elementName == "ID" { appId = Int(trimmed) }
            if elementName == "AppTitle" { appTitle = trimmed }
            if elementName == "App" {
                if let id = appId, let title = appTitle {
                    apps.append(SunshineApp(id: id, title: title))
                }
                inApp = false
            }
        }
        currentText = ""
    }
}

// MARK: - Hex Helpers

extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }

    init?(hexString: String) {
        let chars = Array(hexString)
        guard chars.count % 2 == 0 else { return nil }
        var data = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let byte = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            data.append(byte)
            i += 2
        }
        self = data
    }
}
