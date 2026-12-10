import Foundation
import Security

/// Manages the persistent client identity (uniqueId + RSA-2048 X.509 cert + PKCS#12)
/// used for Sunshine PIN pairing and mTLS HTTPS authentication.
final class ClientIdentity {
    static let shared = ClientIdentity()

    private let p12Password = "repad-client-p12"
    private let defaultsUniqueIdKey = "com.repad.client.uniqueId"

    let uniqueId: String
    let certPEM: Data
    let keyPEM: Data
    let p12Data: Data
    let urlCredential: URLCredential

    private init() {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("RePadIdentity", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let certURL = dir.appendingPathComponent("client.crt")
        let keyURL = dir.appendingPathComponent("client.key")
        let p12URL = dir.appendingPathComponent("client.p12")

        if let savedUid = UserDefaults.standard.string(forKey: defaultsUniqueIdKey),
           let savedCert = try? Data(contentsOf: certURL),
           let savedKey = try? Data(contentsOf: keyURL),
           let savedP12 = try? Data(contentsOf: p12URL),
           let cred = Self.loadCredential(fromP12: savedP12, password: p12Password) {
            self.uniqueId = savedUid
            self.certPEM = savedCert
            self.keyPEM = savedKey
            self.p12Data = savedP12
            self.urlCredential = cred
            return
        }

        // Generate fresh identity
        let rand = RePadCrypto.randomBytes(8)
        let uid = rand.map { String(format: "%02x", $0) }.joined()
        guard let bundle = RePadCrypto.generateClientCertificate(withPassword: p12Password),
              let cred = Self.loadCredential(fromP12: bundle.p12Data, password: p12Password) else {
            fatalError("Failed to generate RePad client X.509 / PKCS#12 identity")
        }

        UserDefaults.standard.set(uid, forKey: defaultsUniqueIdKey)
        try? bundle.certPEM.write(to: certURL, options: .atomic)
        try? bundle.keyPEM.write(to: keyURL, options: .atomic)
        try? bundle.p12Data.write(to: p12URL, options: .atomic)

        self.uniqueId = uid
        self.certPEM = bundle.certPEM
        self.keyPEM = bundle.keyPEM
        self.p12Data = bundle.p12Data
        self.urlCredential = cred
    }

    private static func loadCredential(fromP12 data: Data, password: String) -> URLCredential? {
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let array = items as? [[String: Any]],
              let first = array.first,
              let identityRef = first[kSecImportItemIdentity as String] else {
            return nil
        }
        let identity = identityRef as! SecIdentity
        let certChain = first[kSecImportItemCertChain as String] as? [SecCertificate]
        return URLCredential(identity: identity, certificates: certChain, persistence: .forSession)
    }
}
