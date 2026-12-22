import SwiftUI

/// The library in the open notch: a search field, the wheel of everything
/// there is, what the card in the middle does, and an index to roll to a part
/// of it.
struct NotchLibraryView: View {
    var model: AppModel
    let library: NotchLibrary
    var horizontalPadding: CGFloat = 16

    /// The room it takes under the tab bar.
    static let height: CGFloat = 264
    static let cardSize = CGSize(width: 172, height: 118)

    @FocusState private var isSearching: Bool
    /// This view's claim on the sampler, for the live Vitals cards.
    @State private var samplerOwner = UUID()

    private var lang: LanguageManager { model.lang }

    var body: some View {
        VStack(spacing: 10) {
            searchField
                .padding(.horizontal, horizontalPadding)
            DrumWheel(
                wheel: library.wheel, ids: library.items, cardSize: Self.cardSize,
                onPick: { _ in library.addCentered() }
            ) { item in
                NotchLibraryCard(
                    model: model, item: item, title: item.title(lang),
                    isOn: library.isOn(item), isMatch: library.matches(item),
                    pops: library.added?.item == item ? library.added?.count ?? 0 : 0
                )
                .equatable()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Library")
            .accessibilityValue(library.centered.map { "\($0.title(lang)), \(library.isOn($0) ? "added" : "not added")" } ?? "")
            .accessibilityAdjustableAction { library.wheel.step(by: $0 == .increment ? 1 : -1) }
            details
                .padding(.horizontal, horizontalPadding)
            index
                .padding(.horizontal, horizontalPadding)
        }
        .padding(.top, 2)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height, alignment: .top)
        .background { WheelInput(wheel: library.wheel) }
        .onAppear { isSearching = true }
        .task(id: showsVitals) {
            guard showsVitals, model.notchStatus == .opened else { return }
            model.systemMetrics.demand = .all
            model.systemMetrics.start(owner: samplerOwner)
        }
        .onChange(of: showsVitals) { _, shows in
            if !shows { model.systemMetrics.stop(owner: samplerOwner) }
        }
        .onDisappear {
            model.systemMetrics.stop(owner: samplerOwner)
            NotchLibraryPictures.unload()
        }
    }

    /// The live cards are read only while they're near the middle.
    private var showsVitals: Bool {
        let count = library.items.count
        guard count > 0 else { return false }
        return (-2...2).contains { away in
            if case .widget = library.items[(library.wheel.centered + away + count) % count] { true } else { false }
        }
    }

    // MARK: Search

    private var searchField: some View {
        @Bindable var library = library
        return HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
            TextField("Search what you can add", text: $library.query)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(.white)
                .focused($isSearching)
                .accessibilityIdentifier("notch-library-search")
            if let count = library.matchCount {
                Text(count == 0 ? "No matches" : count == 1 ? "1 match" : "\(count) matches")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
                    .contentTransition(.numericText())
                Button { library.query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.4))
                        .contentShape(Circle())
                }
                .buttonStyle(NotchPlainButtonStyle())
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 30)
        .background(Color.white.opacity(0.07), in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(isSearching ? 0.16 : 0.08), lineWidth: 0.75) }
        .animation(.smooth(duration: 0.2), value: library.matchCount)
    }

    // MARK: The card in the middle

    @ViewBuilder
    private var details: some View {
        if let item = library.centered {
            let isOn = library.isOn(item)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title(lang))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(place(item))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Text(note(item))
                        .font(.system(size: 11))
                        .foregroundStyle(library.missingPermission(item) == nil
                            ? .white.opacity(0.6) : IslandDesignPalette.Status.waitingAggregate)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                actions(item, isOn: isOn)
            }
            .frame(height: 46)
            .id(item)
            .transition(.opacity)
        } else {
            Text("Nothing matches. Try another word, or roll through everything below.")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity)
                .frame(height: 46)
        }
    }

    private func note(_ item: NotchLibraryItem) -> String {
        if let reason = library.unavailableReason(item) ?? library.missingPermission(item) { return reason }
        if let made = library.takeover(item) {
            return [TakeoverNote.title(made) + ".", made.note].compactMap(\.self).joined(separator: " ")
        }
        if let app = library.similarApp(item) {
            if library.isOn(item), app.clashes { return "\(app.name) is open too, and the two get in each other's way." }
            return "Does what you have \(app.name) for" + (app.beyond.map { ", all but \($0)." } ?? ".")
        }
        return item.summary(lang)
    }

    private func place(_ item: NotchLibraryItem) -> String {
        guard let tab = item.tab else { return "Works in the background" }
        return library.isOn(item) ? "In \(tab.title)" : "Goes in \(tab.title)"
    }

    @ViewBuilder
    private func actions(_ item: NotchLibraryItem, isOn: Bool) -> some View {
        HStack(spacing: 6) {
            if case let .feature(id) = item, library.missingPermission(item) != nil {
                LibraryPill("Set Up…", isProminent: true) { model.showSettings(at: "features#\(id.rawValue)") }
            } else if case let .widget(widget) = item, isOn {
                LibraryPill("Options", isProminent: false) {
                    withAnimation(.smooth(duration: 0.3)) {
                        model.islandActiveTab = .system
                        model.overlay.editorPage = .tune(widget)
                    }
                }
            }
            if let app = library.similarApp(item), library.missingPermission(item) == nil {
                LibraryPill("Switch from \(app.name)", isProminent: true) { Task { await library.switchOver(item) } }
            } else if library.takeover(item) != nil {
                LibraryPill("Go Back", isProminent: false) {
                    withAnimation(.smooth(duration: 0.25)) { library.goBack(item) }
                }
            }
            if isOn {
                if library.canRemove(item) {
                    LibraryPill(item.tab == nil ? "Turn Off" : "Remove", isProminent: false) {
                        withAnimation(.smooth(duration: 0.25)) { library.remove(item) }
                    }
                }
            } else if library.unavailableReason(item) == nil {
                LibraryPill(item.tab == nil ? "Turn On" : "Add", isProminent: library.similarApp(item) == nil) {
                    withAnimation(.smooth(duration: 0.25)) { library.add(item) }
                }
            }
        }
        .fixedSize()
    }

    // MARK: Index

    /// Every part of the wheel as a glyph; the one it's on opens to its name.
    private var index: some View {
        HStack(spacing: 4) {
            ForEach(library.sections) { section in
                let isCurrent = library.currentPage == section.page
                Button { library.roll(to: section.page) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: section.page.icon)
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 16)
                        if isCurrent {
                            Text(section.page.label(lang))
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                                .transition(.opacity)
                        }
                    }
                    .foregroundStyle(.white.opacity(isCurrent ? 0.95 : 0.42))
                    .padding(.horizontal, isCurrent ? 10 : 7)
                    .frame(height: 24)
                    .background(Color.white.opacity(isCurrent ? 0.13 : 0), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(NotchPlainButtonStyle(haptic: .tabs))
                .help(section.page.label(lang))
                .accessibilityLabel(section.page.label(lang))
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.smooth(duration: 0.22), value: library.currentPage)
    }
}

/// The library's buttons: a solid one for the thing to do, a quiet one beside
/// it.
struct LibraryPill: View {
    let title: String
    let isProminent: Bool
    let action: () -> Void

    init(_ title: String, isProminent: Bool, action: @escaping () -> Void) {
        self.title = title
        self.isProminent = isProminent
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isProminent ? Color.black : .white.opacity(0.85))
                .padding(.horizontal, 14)
                .frame(height: 26)
                .background(Color.white.opacity(isProminent ? 0.94 : 0.13), in: Capsule())
                .contentShape(Capsule())
        }
        // The library plays its own, once it's done.
        .buttonStyle(.plain)
    }
}

// MARK: - Card

/// A card on the wheel: what it looks like, over its name.
struct NotchLibraryCard: View, @MainActor Equatable {
    let model: AppModel
    let item: NotchLibraryItem
    let title: String
    let isOn: Bool
    let isMatch: Bool
    /// Counts up each time it's added, for the pop.
    let pops: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (a: Self, b: Self) -> Bool {
        a.item == b.item && a.isOn == b.isOn && a.isMatch == b.isMatch && a.pops == b.pops && a.title == b.title
    }

    private static let captionHeight: CGFloat = 28

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(spacing: 0) {
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            HStack(spacing: 5) {
                Image(systemName: item.symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isOn {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, IslandDesignPalette.Status.completed)
                        .transition(.scale(scale: 0.2).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.captionHeight)
            .background(Color(white: 0.13))
        }
        .background(Color(white: 0.075))
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.13), lineWidth: 0.75) }
        .saturation(isMatch ? 1 : 0)
        .opacity(isMatch ? 1 : 0.35)
        .contentShape(shape)
        .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? 0 : pops) { card, scale in
            card.scaleEffect(scale)
        } keyframes: { _ in
            SpringKeyframe(1.09, duration: 0.14, spring: .snappy)
            SpringKeyframe(1.0, duration: 0.32, spring: .bouncy)
        }
    }

    @ViewBuilder
    private var picture: some View {
        switch item {
        case let .widget(widget):
            VitalsWidgetPreview(model: model, widget: widget)
        case let .feature(id):
            if let image = NotchLibraryPictures.image(id) {
                Color.clear.overlay(alignment: NotchLibraryPictures.isStrip(image.size) ? .center : .topLeading) {
                    let scale = NotchLibraryPictures.scale(image.size, to: NotchLibraryView.cardSize.width)
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                }
            } else {
                Image(systemName: item.symbol)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(id.settingsPage.tint.gradient)
            }
        }
    }
}

/// A Vitals widget as it is right now, small.
private struct VitalsWidgetPreview: View {
    let model: AppModel
    let widget: VitalsWidget

    var body: some View {
        let width: CGFloat = widget.isFullWidth ? 520 : 250
        let scale = (NotchLibraryView.cardSize.width - 16) / width
        SystemPanelView(
            sampler: model.systemMetrics, layoutStore: model.vitalsLayout,
            isLive: false, lang: model.lang, preview: widget
        )
        .environment(model.fans)
        .frame(width: width)
        .fixedSize()
        .scaleEffect(scale)
        .frame(width: width * scale)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The features' pictures, drawn with made-up content
/// (`Resources/FeaturePictures`). Ones that only have options, nothing to
/// see, have none and show their symbol.
@MainActor
enum NotchLibraryPictures {
    private static var loaded: [ToolFeatureID: NSImage?] = [:]

    static func image(_ id: ToolFeatureID) -> NSImage? {
        if let known = loaded[id] { return known }
        let image = Bundle.appResources.url(forResource: "feature-\(id.rawValue)", withExtension: "webp")
            .flatMap(NSImage.init(contentsOf:))
        // Drawn at two pixels a point.
        if let rep = image?.representations.first {
            image?.size = NSSize(width: Double(rep.pixelsWide) / 2, height: Double(rep.pixelsHigh) / 2)
        }
        loaded[id] = image
        return image
    }

    /// A row or two: there's nothing to crop.
    static func isStrip(_ size: CGSize) -> Bool { size.height < 45 }

    /// Strips fit the card; the rest fill it with their top left corner,
    /// where the title and the first rows are.
    static func scale(_ size: CGSize, to width: CGFloat) -> CGFloat {
        isStrip(size) ? min((width - 16) / size.width, 1) : max(width / size.width, 0.8)
    }

    /// Let go of them with the library.
    static func unload() { loaded = [:] }
}
