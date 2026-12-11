import Foundation

/// Reference-counted HID input dispatcher for simultaneous multi-touch gaming controls.
/// Prevents stuck keys when multiple controls share a VK (e.g., joystick + custom button)
/// and guarantees clean release on background, disconnect, or mode switch.
final class InputStateDispatcher {
    weak var bridge: MoonlightBridge?

    private var activeSourcesByVK: [UInt16: Set<String>] = [:]
    private var activeSourcesByMouseButton: [Int: Set<String>] = [:]
    private var activeActionsBySource: [String: Set<KeyAction>] = [:]
    private var toggledSources: Set<String> = []

    /// Current Moonlight modifier bitmask derived from all held modifier VKs.
    /// Limelight: MODIFIER_SHIFT=0x01, MODIFIER_CTRL=0x02, MODIFIER_ALT=0x04, MODIFIER_META=0x08
    private var currentModifierMask: UInt8 {
        var mask: UInt8 = 0
        if !(activeSourcesByVK[0xA0]?.isEmpty ?? true) || !(activeSourcesByVK[0xA1]?.isEmpty ?? true) || !(activeSourcesByVK[0x10]?.isEmpty ?? true) {
            mask |= 0x01
        }
        if !(activeSourcesByVK[0xA2]?.isEmpty ?? true) || !(activeSourcesByVK[0xA3]?.isEmpty ?? true) || !(activeSourcesByVK[0x11]?.isEmpty ?? true) {
            mask |= 0x02
        }
        if !(activeSourcesByVK[0xA4]?.isEmpty ?? true) || !(activeSourcesByVK[0xA5]?.isEmpty ?? true) || !(activeSourcesByVK[0x12]?.isEmpty ?? true) {
            mask |= 0x04
        }
        if !(activeSourcesByVK[0x5B]?.isEmpty ?? true) || !(activeSourcesByVK[0x5C]?.isEmpty ?? true) {
            mask |= 0x08
        }
        return mask
    }

    func isToggled(sourceId: String) -> Bool {
        toggledSources.contains(sourceId)
    }

    func press(action: KeyAction, sourceId: String) {
        switch action {
        case .none:
            return
        case .mouseScroll(let dist):
            bridge?.sendScrollHighRes(dist)
        case .mouseButton(let btn):
            activeActionsBySource[sourceId, default: []].insert(action)
            var holders = activeSourcesByMouseButton[btn] ?? []
            let wasEmpty = holders.isEmpty
            holders.insert(sourceId)
            activeSourcesByMouseButton[btn] = holders
            if wasEmpty {
                bridge?.sendMouseButton(Int32(btn), pressed: true)
            }
        case .key(let vk, let mods):
            activeActionsBySource[sourceId, default: []].insert(action)
            // Press explicit modifier keys first (for combos like Shift+Q, Ctrl+1)
            for modVK in modifierVKs(fromMask: mods) where modVK != vk {
                pressVK(modVK, sourceId: "\(sourceId)#mod")
            }
            pressVK(vk, sourceId: sourceId)
        }
    }

    func release(action: KeyAction, sourceId: String) {
        activeActionsBySource[sourceId]?.remove(action)
        if activeActionsBySource[sourceId]?.isEmpty == true {
            activeActionsBySource.removeValue(forKey: sourceId)
        }

        switch action {
        case .none, .mouseScroll:
            return
        case .mouseButton(let btn):
            guard var holders = activeSourcesByMouseButton[btn] else { return }
            holders.remove(sourceId)
            if holders.isEmpty {
                activeSourcesByMouseButton.removeValue(forKey: btn)
                bridge?.sendMouseButton(Int32(btn), pressed: false)
            } else {
                activeSourcesByMouseButton[btn] = holders
            }
        case .key(let vk, let mods):
            releaseVK(vk, sourceId: sourceId)
            for modVK in modifierVKs(fromMask: mods).reversed() where modVK != vk {
                releaseVK(modVK, sourceId: "\(sourceId)#mod")
            }
        }
    }

    /// Emits a clean Down -> holdMs -> Up tap (used for quick tap on rotary dial slots).
    func tap(action: KeyAction, sourceId: String, holdMs: Int = 35) {
        switch action {
        case .none:
            return
        case .mouseScroll(let dist):
            bridge?.sendScrollHighRes(dist)
            return
        default:
            break
        }
        let tapSource = "\(sourceId)#tap#\(UUID().uuidString.prefix(6))"
        press(action: action, sourceId: tapSource)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(holdMs)) { [weak self] in
            self?.release(action: action, sourceId: tapSource)
        }
    }

    /// Toggles an action on/off for Toggle-mode buttons. Returns new active state.
    @discardableResult
    func toggle(action: KeyAction, sourceId: String) -> Bool {
        if toggledSources.contains(sourceId) {
            toggledSources.remove(sourceId)
            release(action: action, sourceId: sourceId)
            return false
        } else {
            toggledSources.insert(sourceId)
            press(action: action, sourceId: sourceId)
            return true
        }
    }

    /// Updates a joystick's held VK set seamlessly: presses new directions BEFORE releasing old ones
    /// so diagonal / direction switches never drop continuous movement.
    func updateHeldVKs(_ nextVKs: Set<UInt16>, sourceId: String) {
        let current = Set(activeActionsBySource[sourceId]?.compactMap { act -> UInt16? in
            if case .key(let vk, _) = act { return vk }
            return nil
        } ?? [])

        let toPress = nextVKs.subtracting(current)
        let toRelease = current.subtracting(nextVKs)

        for vk in toPress {
            press(action: .key(vk: vk, modifiers: 0), sourceId: sourceId)
        }
        for vk in toRelease {
            release(action: .key(vk: vk, modifiers: 0), sourceId: sourceId)
        }
    }

    func releaseSource(_ sourceId: String) {
        toggledSources.remove(sourceId)
        guard let actions = activeActionsBySource[sourceId] else { return }
        for action in actions {
            release(action: action, sourceId: sourceId)
        }
    }

    func releaseAll() {
        toggledSources.removeAll()
        let vks = Array(activeSourcesByVK.keys)
        let btns = Array(activeSourcesByMouseButton.keys)
        activeSourcesByVK.removeAll()
        activeSourcesByMouseButton.removeAll()
        activeActionsBySource.removeAll()

        for vk in vks {
            bridge?.sendKeyCode(vk, pressed: false, modifiers: 0)
        }
        for btn in btns {
            bridge?.sendMouseButton(Int32(btn), pressed: false)
        }
    }

    // MARK: - Private VK Helpers

    private func pressVK(_ vk: UInt16, sourceId: String) {
        var holders = activeSourcesByVK[vk] ?? []
        let wasEmpty = holders.isEmpty
        holders.insert(sourceId)
        activeSourcesByVK[vk] = holders
        if wasEmpty {
            bridge?.sendKeyCode(vk, pressed: true, modifiers: currentModifierMask)
        }
    }

    private func releaseVK(_ vk: UInt16, sourceId: String) {
        guard var holders = activeSourcesByVK[vk] else { return }
        holders.remove(sourceId)
        if holders.isEmpty {
            activeSourcesByVK.removeValue(forKey: vk)
            bridge?.sendKeyCode(vk, pressed: false, modifiers: currentModifierMask)
        } else {
            activeSourcesByVK[vk] = holders
        }
    }

    private func modifierVKs(fromMask mask: UInt8) -> [UInt16] {
        var vks: [UInt16] = []
        if (mask & 0x02) != 0 { vks.append(0xA2) } // LControl
        if (mask & 0x04) != 0 { vks.append(0xA4) } // LAlt
        if (mask & 0x01) != 0 { vks.append(0xA0) } // LShift
        if (mask & 0x08) != 0 { vks.append(0x5B) } // LWin
        return vks
    }
}
