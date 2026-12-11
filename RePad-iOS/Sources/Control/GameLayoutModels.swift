import Foundation
import UIKit

// MARK: - Key Action & Catalog

enum KeyAction: Codable, Equatable, Hashable {
    case none
    case key(vk: UInt16, modifiers: UInt8)
    case mouseButton(Int)       // 1 = Left, 2 = Middle, 3 = Right
    case mouseScroll(Int16)     // +120 = Up, -120 = Down

    var isAssigned: Bool {
        if case .none = self { return false }
        return true
    }

    var shortKeyBadge: String {
        switch self {
        case .none:
            return "未设"
        case .key(let vk, let mods):
            var parts: [String] = []
            if (mods & 0x02) != 0 { parts.append("Ctrl") }
            if (mods & 0x04) != 0 { parts.append("Alt") }
            if (mods & 0x01) != 0 { parts.append("Shift") }
            if (mods & 0x08) != 0 { parts.append("Win") }
            parts.append(KeyCatalog.displayName(forVK: vk))
            return parts.joined(separator: "+")
        case .mouseButton(1): return "LMB"
        case .mouseButton(2): return "MMB"
        case .mouseButton(3): return "RMB"
        case .mouseButton(let b): return "M\(b)"
        case .mouseScroll(let d): return d >= 0 ? "滚轮↑" : "滚轮↓"
        }
    }
}

enum KeyBehavior: String, Codable, CaseIterable {
    case hold = "hold"
    case toggle = "toggle"

    var displayName: String {
        switch self {
        case .hold: return "按住生效"
        case .toggle: return "点按锁定"
        }
    }
}

enum JoystickMode: String, Codable, CaseIterable {
    case halfFloating = "halfFloating"
    case fixed = "fixed"

    var displayName: String {
        switch self {
        case .halfFloating: return "半浮动（王者手感）"
        case .fixed: return "严格固定"
        }
    }
}

enum JoystickMapping: String, Codable, CaseIterable {
    case wasd = "wasd"
    case arrows = "arrows"

    var displayName: String {
        switch self {
        case .wasd: return "W A S D"
        case .arrows: return "方向键 ↑↓←→"
        }
    }

    /// (up, down, left, right) Win32 VK codes
    var vkTuple: (up: UInt16, down: UInt16, left: UInt16, right: UInt16) {
        switch self {
        case .wasd: return (0x57, 0x53, 0x41, 0x44)
        case .arrows: return (0x26, 0x28, 0x25, 0x27)
        }
    }

    var labels: (up: String, down: String, left: String, right: String) {
        switch self {
        case .wasd: return ("W", "S", "A", "D")
        case .arrows: return ("↑", "↓", "←", "→")
        }
    }
}

enum DialRotationMode: String, Codable, CaseIterable {
    case pageSnap = "pageSnap"
    case slotStep = "slotStep"

    var displayName: String {
        switch self {
        case .pageSnap: return "整轮翻页"
        case .slotStep: return "逐格转盘"
        }
    }
}

struct CustomKeySlot: Codable, Identifiable, Equatable {
    var id: String
    var label: String
    var action: KeyAction
    var behavior: KeyBehavior = .hold

    var isVisibleInPlayMode: Bool {
        action.isAssigned
    }
}

struct DialPage: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var accentHex: String
    var slots: [CustomKeySlot]
}

struct JoystickConfig: Codable, Equatable {
    var enabled: Bool = true
    var mode: JoystickMode = .halfFloating
    var mapping: JoystickMapping = .wasd
    var diameter: Double = 122
    var deadzone: Double = 0.18
    var sprintOnOuterRing: Bool = false
}

struct DialConfig: Codable, Equatable {
    var visibleSlots: Int = 4                 // Default 4 slots, user can switch 4 or 5
    var rotationMode: DialRotationMode = .pageSnap
    var radiusScale: Double = 1.0             // 0.85 .. 1.20
    var pages: [DialPage]
}

/// Versioned layout profile (shared schema for future RePad-Desktop sync).
struct GameLayoutProfile: Codable, Identifiable, Equatable {
    var schemaVersion: Int = 1
    var id: String
    var name: String
    var opacity: Double = 0.82
    var hapticsEnabled: Bool = true

    var joystick: JoystickConfig
    var centerMain: CustomKeySlot
    var dial: DialConfig

    /// Horizontal bottom custom sub-keys (between joystick and right dial)
    var bottomSubKeys: [CustomKeySlot]
    /// Left-aligned reserved auxiliary keys above joystick (hidden when unassigned)
    var leftAuxKeys: [CustomKeySlot]
    /// Top-left & top-right customizable quick slots
    var topLeftKeys: [CustomKeySlot]
    var topRightKeys: [CustomKeySlot]

    static func defaultHonorStyle() -> GameLayoutProfile {
        GameLayoutProfile(
            schemaVersion: 1,
            id: "default-honor-4slot",
            name: "王者4槽转盘（默认）",
            opacity: 0.82,
            hapticsEnabled: true,
            joystick: JoystickConfig(
                enabled: true,
                mode: .halfFloating,
                mapping: .wasd,
                diameter: 122,
                deadzone: 0.18,
                sprintOnOuterRing: false
            ),
            centerMain: CustomKeySlot(
                id: "center-main",
                label: "主攻",
                action: .mouseButton(1),
                behavior: .hold
            ),
            dial: DialConfig(
                visibleSlots: 4,
                rotationMode: .pageSnap,
                radiusScale: 1.0,
                pages: [
                    DialPage(
                        id: "page-1",
                        name: "战斗技能",
                        accentHex: "#4AF2A1",
                        slots: [
                            CustomKeySlot(id: "p1-s1", label: "技能1", action: .key(vk: 0x51, modifiers: 0)), // Q
                            CustomKeySlot(id: "p1-s2", label: "技能2", action: .key(vk: 0x45, modifiers: 0)), // E
                            CustomKeySlot(id: "p1-s3", label: "大招", action: .key(vk: 0x52, modifiers: 0)),  // R
                            CustomKeySlot(id: "p1-s4", label: "交互", action: .key(vk: 0x46, modifiers: 0)),  // F
                        ]
                    ),
                    DialPage(
                        id: "page-2",
                        name: "道具 / 快捷",
                        accentHex: "#38BDF8",
                        slots: [
                            CustomKeySlot(id: "p2-s1", label: "道具1", action: .key(vk: 0x31, modifiers: 0)), // 1
                            CustomKeySlot(id: "p2-s2", label: "道具2", action: .key(vk: 0x32, modifiers: 0)), // 2
                            CustomKeySlot(id: "p2-s3", label: "道具3", action: .key(vk: 0x33, modifiers: 0)), // 3
                            CustomKeySlot(id: "p2-s4", label: "道具4", action: .key(vk: 0x34, modifiers: 0)), // 4
                        ]
                    ),
                    DialPage(
                        id: "page-3",
                        name: "键鼠 / 扩展",
                        accentHex: "#A78BFA",
                        slots: [
                            CustomKeySlot(id: "p3-s1", label: "右键", action: .mouseButton(3)),
                            CustomKeySlot(id: "p3-s2", label: "属性", action: .key(vk: 0x43, modifiers: 0)), // C
                            CustomKeySlot(id: "p3-s3", label: "视角", action: .key(vk: 0x56, modifiers: 0)), // V
                            CustomKeySlot(id: "p3-s4", label: "拾取", action: .key(vk: 0x5A, modifiers: 0)), // Z
                        ]
                    ),
                ]
            ),
            bottomSubKeys: [
                CustomKeySlot(id: "sub-1", label: "闪避", action: .key(vk: 0xA0, modifiers: 0)), // LShift
                CustomKeySlot(id: "sub-2", label: "跳跃", action: .key(vk: 0x20, modifiers: 0)), // Space
            ],
            // Reserved left-aligned slots above joystick: unassigned by default -> hidden in play mode!
            leftAuxKeys: [
                CustomKeySlot(id: "laux-1", label: "左槽1", action: .none),
                CustomKeySlot(id: "laux-2", label: "左槽2", action: .none),
            ],
            topLeftKeys: [
                CustomKeySlot(id: "tl-1", label: "Esc", action: .key(vk: 0x1B, modifiers: 0)),
                CustomKeySlot(id: "tl-2", label: "Tab", action: .key(vk: 0x09, modifiers: 0)),
            ],
            topRightKeys: [
                CustomKeySlot(id: "tr-1", label: "地图", action: .key(vk: 0x4D, modifiers: 0)), // M
                CustomKeySlot(id: "tr-2", label: "背包", action: .key(vk: 0x42, modifiers: 0)), // B
            ]
        )
    }

    static func mobaPreset() -> GameLayoutProfile {
        var p = defaultHonorStyle()
        p.id = "preset-moba-4slot"
        p.name = "MOBA 键鼠（QWER）"
        p.centerMain = CustomKeySlot(id: "center-main", label: "走位/右键", action: .mouseButton(3))
        p.dial.pages[0] = DialPage(
            id: "page-1",
            name: "核心技能",
            accentHex: "#4AF2A1",
            slots: [
                CustomKeySlot(id: "p1-s1", label: "Q", action: .key(vk: 0x51, modifiers: 0)),
                CustomKeySlot(id: "p1-s2", label: "W", action: .key(vk: 0x57, modifiers: 0)),
                CustomKeySlot(id: "p1-s3", label: "E", action: .key(vk: 0x45, modifiers: 0)),
                CustomKeySlot(id: "p1-s4", label: "R", action: .key(vk: 0x52, modifiers: 0)),
            ]
        )
        p.bottomSubKeys = [
            CustomKeySlot(id: "sub-1", label: "D技能", action: .key(vk: 0x44, modifiers: 0)),
            CustomKeySlot(id: "sub-2", label: "F技能", action: .key(vk: 0x46, modifiers: 0)),
        ]
        return p
    }
}

// MARK: - Persistence Store

final class GameLayoutStore {
    static let shared = GameLayoutStore()

    private struct StorageEnvelope: Codable {
        var activeProfileId: String
        var overlayEnabled: Bool
        var profiles: [GameLayoutProfile]
    }

    private let fileURL: URL
    private(set) var profiles: [GameLayoutProfile] = []
    private(set) var activeProfileId: String = "default-honor-4slot"
    var overlayEnabled: Bool = true {
        didSet { save() }
    }

    var activeProfile: GameLayoutProfile {
        profiles.first(where: { $0.id == activeProfileId }) ?? GameLayoutProfile.defaultHonorStyle()
    }

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = dir.appendingPathComponent("RePad", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.fileURL = folder.appendingPathComponent("game_layouts_v1.json")
        load()
    }

    func selectProfile(id: String) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeProfileId = id
        save()
    }

    func updateActiveProfile(_ profile: GameLayoutProfile) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        activeProfileId = profile.id
        save()
    }

    func resetActiveProfileToDefault() {
        let replacement: GameLayoutProfile = (activeProfileId == "preset-moba-4slot")
            ? .mobaPreset()
            : .defaultHonorStyle()
        updateActiveProfile(replacement)
    }

    func createNewProfile(named name: String) -> GameLayoutProfile {
        var copy = activeProfile
        copy.id = "custom-\(UUID().uuidString.prefix(8))"
        copy.name = name
        profiles.append(copy)
        activeProfileId = copy.id
        save()
        return copy
    }

    private func load() {
        if let data = try? Data(contentsOf: fileURL),
           let env = try? JSONDecoder().decode(StorageEnvelope.self, from: data),
           !env.profiles.isEmpty {
            self.profiles = env.profiles
            self.activeProfileId = env.activeProfileId
            self.overlayEnabled = env.overlayEnabled
            return
        }
        self.profiles = [.defaultHonorStyle(), .mobaPreset()]
        self.activeProfileId = profiles[0].id
        self.overlayEnabled = true
        save()
    }

    private func save() {
        let env = StorageEnvelope(
            activeProfileId: activeProfileId,
            overlayEnabled: overlayEnabled,
            profiles: profiles
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(env) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

// MARK: - Key Catalog (Win32 VK codes matching Sunshine & ch9329_backend.cpp)

enum KeyCatalog {
    struct Entry: Hashable {
        let title: String
        let action: KeyAction
    }

    struct Group {
        let name: String
        let items: [Entry]
    }

    static let groups: [Group] = [
        Group(name: "鼠标", items: [
            Entry(title: "鼠标左键", action: .mouseButton(1)),
            Entry(title: "鼠标右键", action: .mouseButton(3)),
            Entry(title: "鼠标中键", action: .mouseButton(2)),
            Entry(title: "滚轮上", action: .mouseScroll(120)),
            Entry(title: "滚轮下", action: .mouseScroll(-120)),
        ]),
        Group(name: "常用功能键", items: [
            Entry(title: "Space", action: .key(vk: 0x20, modifiers: 0)),
            Entry(title: "Shift", action: .key(vk: 0xA0, modifiers: 0)),
            Entry(title: "Ctrl", action: .key(vk: 0xA2, modifiers: 0)),
            Entry(title: "Alt", action: .key(vk: 0xA4, modifiers: 0)),
            Entry(title: "Tab", action: .key(vk: 0x09, modifiers: 0)),
            Entry(title: "Esc", action: .key(vk: 0x1B, modifiers: 0)),
            Entry(title: "Enter", action: .key(vk: 0x0D, modifiers: 0)),
            Entry(title: "Back", action: .key(vk: 0x08, modifiers: 0)),
            Entry(title: "↑", action: .key(vk: 0x26, modifiers: 0)),
            Entry(title: "↓", action: .key(vk: 0x28, modifiers: 0)),
            Entry(title: "←", action: .key(vk: 0x25, modifiers: 0)),
            Entry(title: "→", action: .key(vk: 0x27, modifiers: 0)),
        ]),
        Group(name: "字母键", items: (0..<26).map { i in
            let ch = String(UnicodeScalar(65 + i)!)
            return Entry(title: ch, action: .key(vk: UInt16(0x41 + i), modifiers: 0))
        }),
        Group(name: "数字键", items: (1...9).map { n in
            Entry(title: "\(n)", action: .key(vk: UInt16(0x30 + n), modifiers: 0))
        } + [Entry(title: "0", action: .key(vk: 0x30, modifiers: 0))]),
        Group(name: "F1 – F12", items: (1...12).map { n in
            Entry(title: "F\(n)", action: .key(vk: UInt16(0x6F + n), modifiers: 0))
        }),
    ]

    static func displayName(forVK vk: UInt16) -> String {
        switch vk {
        case 0x41...0x5A: return String(UnicodeScalar(Int(vk))!)
        case 0x30...0x39: return String(UnicodeScalar(Int(vk))!)
        case 0x70...0x7B: return "F\(vk - 0x6F)"
        case 0x20: return "Space"
        case 0xA0, 0xA1, 0x10: return "Shift"
        case 0xA2, 0xA3, 0x11: return "Ctrl"
        case 0xA4, 0xA5, 0x12: return "Alt"
        case 0x5B, 0x5C: return "Win"
        case 0x09: return "Tab"
        case 0x1B: return "Esc"
        case 0x0D: return "Enter"
        case 0x08: return "Back"
        case 0x26: return "↑"
        case 0x28: return "↓"
        case 0x25: return "←"
        case 0x27: return "→"
        default: return String(format: "0x%02X", vk)
        }
    }
}

extension UIColor {
    convenience init(hex: String, alpha: CGFloat = 1.0) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var rgb: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&rgb)
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }
}
