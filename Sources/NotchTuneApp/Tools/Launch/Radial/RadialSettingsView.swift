import SwiftUI

struct RadialSettingsView: View {
    let module: RadialMenuModule
    let options: RadialOptions
    @State private var editingID: UUID?

    init(module: RadialMenuModule, options: RadialOptions) {
        self.module = module
        self.options = options
        options.load()
    }

    private var ring: RadialRing? { options.rings.first { $0.id == editingID } ?? options.rings.first }

    var body: some View {
        SettingsPickerRow(
            "Open with", subtitle: activationDetail,
            selection: Binding(get: { options.activation }, set: options.setActivation), style: .segmented,
            segments: RadialActivation.allCases.map { SettingsSegment($0, $0.title) }
        )
        SettingsRowDivider()
        SettingsToggleRow(
            "Around the pointer", subtitle: "Off opens rings in the middle of the screen.",
            isOn: Binding(get: { options.isAtPointer }, set: options.setAtPointer)
        )
        SettingsRowDivider()
        if let ring {
            rings(ring)
            SettingsRowDivider()
            RadialRingEditor(module: module, options: options, ring: ring).id(ring.id)
        }
    }

    private var activationDetail: String {
        switch options.activation {
        case .pressOrHold: "Hold and release over a slice, or tap and then click one."
        case .press: "Press once and the ring stays until you choose."
        case .hold: "The ring is there only while you hold. Let go over a slice to run it."
        }
    }

    private func rings(_ ring: RadialRing) -> some View {
        SettingsRow("Ring", subtitle: "Each ring has its own shortcut or mouse button.") {
            HStack(spacing: 8) {
                if options.rings.count > 1 {
                    SettingsMenuPicker(
                        "Ring", selection: Binding(get: { ring.id }, set: { editingID = $0 }),
                        segments: options.rings.map { SettingsSegment($0.id, Self.title($0)) }
                    )
                }
                Button("New Ring") {
                    let new = RadialRing(name: "Ring \(options.rings.count + 1)")
                    options.setRings(options.rings + [new])
                    editingID = new.id
                }
                .disabled(options.rings.count >= RadialSupport.maxRings)
                if options.rings.count > 1 {
                    SettingsIconButton(systemName: "trash", help: "Delete \(Self.title(ring))") {
                        options.setRings(options.rings.filter { $0.id != ring.id })
                        editingID = nil
                    }
                }
            }
        }
    }

    static func title(_ ring: RadialRing) -> String { ring.name.isEmpty ? "Ring" : ring.name }
}

private struct RadialRingEditor: View {
    let module: RadialMenuModule
    let options: RadialOptions
    let ring: RadialRing
    @State private var name: String

    init(module: RadialMenuModule, options: RadialOptions, ring: RadialRing) {
        self.module = module
        self.options = options
        self.ring = ring
        _name = State(initialValue: ring.name)
    }

    private func change(_ edit: (inout RadialRing) -> Void) {
        guard var changed = options.rings.first(where: { $0.id == ring.id }) else { return }
        edit(&changed)
        options.update(changed)
    }

    var body: some View {
        HStack {
            Spacer()
            let slices = module.slices(for: ring)
            RadialWheel(slices: slices, tint: ring.tint, highlighted: slices.isEmpty ? nil : 0, title: name, isStill: true)
                .scaleEffect(0.7)
                .frame(width: 250, height: 236)
                .accessibilityHidden(true)
            Spacer()
        }
        .padding(.vertical, 8)
        SettingsRow("Name and color") {
            HStack(spacing: 10) {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 110)
                    .accessibilityLabel("Ring name")
                    .onChange(of: name) { change { $0.name = name } }
                ForEach(RadialTint.allCases, id: \.self) { tint in
                    Button { change { $0.tint = tint } } label: {
                        Circle()
                            .fill(tint.color)
                            .frame(width: 16, height: 16)
                            .padding(3)
                            .overlay { Circle().strokeBorder(SettingsTheme.paper.opacity(ring.tint == tint ? 0.9 : 0), lineWidth: 1.5) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tint.title)
                    .accessibilityAddTraits(ring.tint == tint ? .isSelected : [])
                }
            }
        }
        SettingsRowDivider()
        ToolShortcutRow(
            title: "Shortcut", subtitle: ring.shortcut == nil && ring.mouseButton == nil && options.rings.first?.id != ring.id
                ? "Without a shortcut or button, only another ring can open this one." : nil,
            name: RadialMenuModule.shortcutName(ring), shortcut: ring.shortcut
        ) { shortcut in change { $0.shortcut = shortcut } }
        SettingsRowDivider()
        SettingsPickerRow(
            "Mouse button", subtitle: buttonDetail,
            selection: Binding(get: { ring.mouseButton ?? -1 }, set: { button in
                change { $0.mouseButton = button < 0 ? nil : button }
                if button >= 0 { module.askForPermission() }
            }),
            segments: [SettingsSegment(-1, RadialSupport.buttonTitle(nil))]
                + RadialSupport.buttons.map { SettingsSegment($0, RadialSupport.buttonTitle($0)) }
        )
        SettingsRowDivider()
        items
    }

    private var buttonDetail: String {
        guard ring.mouseButton != nil else { return "Opens this ring in every app." }
        return module.isWatchingButtons
            ? "Other apps don't get this button while the ring has it."
            : "Needs \(PermissionKind.accessibility.title)."
    }

    private var items: some View {
        SettingsStackedRow("Slices", subtitle: "Clockwise from the top, up to \(RadialSupport.maxItems).") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(ring.items.enumerated()), id: \.element.id) { index, item in
                    RadialItemRow(
                        item: item, slice: module.slices(for: RadialRing(items: [item])).first,
                        canMoveUp: index > 0, canMoveDown: index < ring.items.count - 1
                    ) { changed in
                        change { $0.items = $0.items.map { $0.id == changed.id ? changed : $0 } }
                    } move: { step in
                        change { ring in
                            guard let at = ring.items.firstIndex(where: { $0.id == item.id }),
                                  ring.items.indices.contains(at + step) else { return }
                            ring.items.swapAt(at, at + step)
                        }
                    } remove: {
                        change { $0.items.removeAll { $0.id == item.id } }
                    }
                }
                LaunchAddMenu(
                    title: "Add Slice", tiles: module.availableTiles,
                    rings: options.rings.filter { $0.id != ring.id }.map { ($0.id, RadialSettingsView.title($0)) },
                    hasKeys: true
                ) { targets in
                    change { $0.items = Array(($0.items + targets.map { RadialItem(target: $0) }).prefix(RadialSupport.maxItems)) }
                }
                .disabled(ring.items.count >= RadialSupport.maxItems)
            }
        }
    }
}

private struct RadialItemRow: View {
    let item: RadialItem
    /// Nil when it can't run now: its feature is off, or its ring is gone.
    let slice: RadialSlice?
    let canMoveUp: Bool
    let canMoveDown: Bool
    let change: (RadialItem) -> Void
    let move: (Int) -> Void
    let remove: () -> Void
    @State private var name: String
    @State private var address: String

    init(
        item: RadialItem, slice: RadialSlice?, canMoveUp: Bool, canMoveDown: Bool,
        change: @escaping (RadialItem) -> Void, move: @escaping (Int) -> Void, remove: @escaping () -> Void
    ) {
        self.item = item
        self.slice = slice
        self.canMoveUp = canMoveUp
        self.canMoveDown = canMoveDown
        self.change = change
        self.move = move
        self.remove = remove
        _name = State(initialValue: item.name)
        _address = State(initialValue: item.target.value)
    }

    private var title: String {
        slice.map { item.name.isEmpty ? $0.title : item.name } ?? (item.target.kind == .url ? "Link" : "Turned off")
    }

    var body: some View {
        HStack(spacing: 8) {
            LaunchIconView(icon: slice?.icon ?? .symbol("questionmark"), size: 22)
                .opacity(slice == nil ? 0.5 : 1)
            TextField(slice?.title ?? title, text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 90)
                .accessibilityLabel("Name of \(title)")
                .onChange(of: name) {
                    var changed = item
                    changed.name = String(name.prefix(40))
                    change(changed)
                }
            switch item.target.kind {
            case .url:
                TextField("https://example.com", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Address of \(title)")
                    .onChange(of: address) {
                        var changed = item
                        changed.target.value = address
                        change(changed)
                    }
            case .keys:
                LaunchKeyRecorder(keys: item.target.keys) { keys in
                    var changed = item
                    changed.target.keys = keys
                    change(changed)
                }
            default: EmptyView()
            }
            SettingsIconButton(systemName: "chevron.up", help: "Move \(title) earlier") { move(-1) }.disabled(!canMoveUp)
            SettingsIconButton(systemName: "chevron.down", help: "Move \(title) later") { move(1) }.disabled(!canMoveDown)
            SettingsIconButton(systemName: "minus", help: "Remove \(title)", action: remove)
        }
        .font(SettingsMetrics.rowSubtitleFont)
    }
}

/// Records the keys a slice presses. Unlike a global shortcut, any key will
/// do: it's sent, not taken.
private struct LaunchKeyRecorder: View {
    let keys: ToolShortcut?
    let onChange: (ToolShortcut) -> Void
    @State private var monitor: Any?

    var body: some View {
        Button(monitor != nil ? "Press keys…" : (keys?.label ?? "Record…")) {
            monitor == nil ? record() : stop()
        }
        .accessibilityLabel("Keys to press")
        .accessibilityValue(keys?.label ?? "None")
        .onDisappear(perform: stop)
    }

    private func record() {
        // Local only: keys pressed while Settings is in front.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            stop()
            onChange(ToolShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags))
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
