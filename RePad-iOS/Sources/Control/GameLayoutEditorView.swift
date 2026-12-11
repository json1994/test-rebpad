import SwiftUI

// MARK: - Single Slot Key-Mapping Editor Sheet

struct SlotEditorSheet: View {
    let slotTitleContext: String
    @State var slot: CustomKeySlot
    let onSave: (CustomKeySlot) -> Void
    let onCancel: () -> Void

    @State private var modShift: Bool = false
    @State private var modCtrl: Bool = false
    @State private var modAlt: Bool = false

    init(slotTitleContext: String, slot: CustomKeySlot, onSave: @escaping (CustomKeySlot) -> Void, onCancel: @escaping () -> Void) {
        self.slotTitleContext = slotTitleContext
        self._slot = State(initialValue: slot)
        self.onSave = onSave
        self.onCancel = onCancel
        if case .key(_, let mods) = slot.action {
            self._modShift = State(initialValue: (mods & 0x01) != 0)
            self._modCtrl = State(initialValue: (mods & 0x02) != 0)
            self._modAlt = State(initialValue: (mods & 0x04) != 0)
        }
    }

    private var currentModifierMask: UInt8 {
        (modShift ? 0x01 : 0) | (modCtrl ? 0x02 : 0) | (modAlt ? 0x04 : 0)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("槽位设置（\(slotTitleContext)）") {
                    TextField("按钮显示名称（如：技能1、闪避、地图）", text: $slot.label)
                    LabeledContent("当前映射", value: slot.action.shortKeyBadge)
                    Picker("触发方式", selection: $slot.behavior) {
                        ForEach(KeyBehavior.allCases, id: \.self) { b in
                            Text(b.displayName).tag(b)
                        }
                    }
                    if slot.action.isAssigned {
                        Button("清空映射（游玩时隐藏此槽位）", role: .destructive) {
                            slot.action = .none
                        }
                    }
                }

                Section("组合修饰键（可选，仅对键盘按键生效）") {
                    HStack(spacing: 12) {
                        Toggle("Ctrl", isOn: $modCtrl).toggleStyle(.button)
                        Toggle("Alt", isOn: $modAlt).toggleStyle(.button)
                        Toggle("Shift", isOn: $modShift).toggleStyle(.button)
                    }
                    .onChange(of: currentModifierMask) { newMask in
                        if case .key(let vk, _) = slot.action {
                            slot.action = .key(vk: vk, modifiers: newMask)
                        }
                    }
                }

                ForEach(KeyCatalog.groups, id: \.name) { group in
                    Section(group.name) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 8)], spacing: 8) {
                            ForEach(group.items, id: \.self) { item in
                                let targetAction = applyModifiersIfNeeded(item.action)
                                let isSelected = (slot.action == targetAction)
                                Button {
                                    slot.action = targetAction
                                    if slot.label.isEmpty || slot.label.hasPrefix("左槽") || slot.label.hasPrefix("空") {
                                        slot.label = item.title
                                    }
                                } label: {
                                    Text(item.title)
                                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                        .frame(maxWidth: .infinity, minHeight: 34)
                                        .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.18))
                                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("配置按键映射")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(slot) }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func applyModifiersIfNeeded(_ action: KeyAction) -> KeyAction {
        if case .key(let vk, _) = action {
            // Avoid stacking modifier onto itself
            let isPureMod = (vk == 0xA0 || vk == 0xA2 || vk == 0xA4)
            return .key(vk: vk, modifiers: isPureMod ? 0 : currentModifierMask)
        }
        return action
    }
}

// MARK: - Global Layout, Dial & Joystick Settings Sheet

struct LayoutSettingsSheet: View {
    @State var profile: GameLayoutProfile
    let allProfiles: [GameLayoutProfile]
    let onSelectProfile: (String) -> Void
    let onCreateProfile: (String) -> GameLayoutProfile
    let onResetDefault: () -> GameLayoutProfile
    let onSave: (GameLayoutProfile) -> Void
    let onClose: () -> Void

    @State private var newProfileName: String = ""

    private let pageAccents = ["#4AF2A1", "#38BDF8", "#A78BFA", "#FBBF24", "#FB7185"]

    var body: some View {
        NavigationStack {
            Form {
                Section("方案切换与管理") {
                    Picker("当前方案", selection: Binding(
                        get: { profile.id },
                        set: { newId in
                            onSelectProfile(newId)
                            if let found = allProfiles.first(where: { $0.id == newId }) {
                                profile = found
                            }
                        }
                    )) {
                        ForEach(allProfiles) { p in
                            Text(p.name).tag(p.id)
                        }
                    }

                    HStack {
                        TextField("新建方案名（如：魔兽/刷图）", text: $newProfileName)
                        Button("新建") {
                            let trimmed = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            profile = onCreateProfile(trimmed)
                            newProfileName = ""
                        }
                        .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    Button("恢复当前方案默认键位", role: .destructive) {
                        profile = onResetDefault()
                    }
                }

                Section("半圆弧拨号技能盘") {
                    Picker("滑动切换模式", selection: $profile.dial.rotationMode) {
                        ForEach(DialRotationMode.allCases, id: \.self) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    Picker("每轮可见槽位数", selection: $profile.dial.visibleSlots) {
                        Text("4 槽（推荐默认）").tag(4)
                        Text("5 槽").tag(5)
                    }
                    .onChange(of: profile.dial.visibleSlots) { newCount in
                        syncPageSlotCounts(to: newCount)
                    }

                    VStack(alignment: .leading) {
                        Text("转盘弧度半径：\(Int(profile.dial.radiusScale * 100))%")
                            .font(.subheadline)
                        Slider(value: $profile.dial.radiusScale, in: 0.85...1.20, step: 0.05)
                    }

                    HStack {
                        Text("当前轮次数：\(profile.dial.pages.count) 轮（共 \(profile.dial.pages.reduce(0) { $0 + $1.slots.count }) 槽）")
                        Spacer()
                        Button("+ 新增一轮") {
                            addDialPage()
                        }
                        .disabled(profile.dial.pages.count >= 5)
                    }

                    if profile.dial.pages.count > 1 {
                        Button("删除最后一轮", role: .destructive) {
                            profile.dial.pages.removeLast()
                        }
                    }
                }

                Section("左下虚拟摇杆") {
                    Toggle("启用虚拟摇杆", isOn: $profile.joystick.enabled)
                    Picker("摇杆定位模式", selection: $profile.joystick.mode) {
                        ForEach(JoystickMode.allCases, id: \.self) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    Picker("方向按键映射", selection: $profile.joystick.mapping) {
                        ForEach(JoystickMapping.allCases, id: \.self) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    Toggle("推至最外圈自动按 Shift（冲刺）", isOn: $profile.joystick.sprintOnOuterRing)
                    VStack(alignment: .leading) {
                        Text("摇杆直径：\(Int(profile.joystick.diameter)) pt")
                            .font(.subheadline)
                        Slider(value: $profile.joystick.diameter, in: 96...156, step: 4)
                    }
                }

                Section("全局外观与手感") {
                    VStack(alignment: .leading) {
                        Text("按键透明度：\(Int(profile.opacity * 100))%")
                            .font(.subheadline)
                        Slider(value: $profile.opacity, in: 0.30...1.0, step: 0.05)
                    }
                    Toggle("按键与拨盘震动反馈", isOn: $profile.hapticsEnabled)
                }
            }
            .navigationTitle("键位与转盘设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { onClose() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用并保存") {
                        onSave(profile)
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func syncPageSlotCounts(to target: Int) {
        for i in profile.dial.pages.indices {
            while profile.dial.pages[i].slots.count < target {
                let idx = profile.dial.pages[i].slots.count + 1
                profile.dial.pages[i].slots.append(
                    CustomKeySlot(id: "p\(i + 1)-s\(idx)-\(UUID().uuidString.prefix(4))", label: "槽\(idx)", action: .none)
                )
            }
            if profile.dial.pages[i].slots.count > target {
                profile.dial.pages[i].slots = Array(profile.dial.pages[i].slots.prefix(target))
            }
        }
    }

    private func addDialPage() {
        let nextIdx = profile.dial.pages.count + 1
        let accent = pageAccents[(nextIdx - 1) % pageAccents.count]
        let count = profile.dial.visibleSlots
        let slots = (1...count).map { s in
            CustomKeySlot(id: "p\(nextIdx)-s\(s)-\(UUID().uuidString.prefix(4))", label: "技能\(s)", action: .none)
        }
        profile.dial.pages.append(
            DialPage(id: "page-\(nextIdx)-\(UUID().uuidString.prefix(4))", name: "第\(nextIdx)轮", accentHex: accent, slots: slots)
        )
    }
}
