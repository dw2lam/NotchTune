import SwiftUI

/// Settings › Vitals: how the tab lays its widgets out.
struct VitalsLookSettingsCard: View {
    let store: VitalsLayoutStore

    var body: some View {
        SettingsCard(title: "Layout") {
            SettingsTileRow(title: "The tab looks like", detail: "Your widgets, their order and their options are the same in each.") {
                ForEach(VitalsLook.allCases, id: \.self) { look in
                    SettingsTile(title: look.title, isSelected: store.layout.look == look, thumbnailHeight: 78) {
                        store.update { $0.look = look }
                    } thumbnail: {
                        VitalsLookSketch(look: look).padding(10)
                    }
                }
            }
        }
    }
}

/// The layout in outline: where its cards go.
private struct VitalsLookSketch: View {
    let look: VitalsLook

    var body: some View {
        switch look {
        case .detailed:
            VStack(spacing: 4) {
                HStack(spacing: 4) { box(0.2); box(0.2) }
                HStack(spacing: 4) { box(0.2); box(0.2) }
                box(0.2)
            }
        case .overview:
            VStack(spacing: 4) {
                box(0.2).overlay(alignment: .leading) { words }
                HStack(spacing: 3) { ForEach(0..<5, id: \.self) { _ in box(0.2) } }.frame(height: 15)
                HStack(spacing: 3) { box(0.2); box(0.2) }.frame(height: 8)
            }
        case .list:
            HStack(spacing: 5) {
                VStack(spacing: 5) {
                    ForEach(0..<6, id: \.self) { box($0 == 0 ? 0.5 : 0.2) }
                }
                .frame(maxWidth: 44)
                box(0.2)
            }
        case .summary:
            VStack(alignment: .leading, spacing: 4) {
                words.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                HStack(spacing: 3) { ForEach(0..<4, id: \.self) { _ in box(0.2) } }.frame(height: 13)
                HStack(spacing: 3) { ForEach(0..<3, id: \.self) { _ in box(0.2) } }.frame(height: 13)
            }
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 3) {
            Capsule().fill(.white.opacity(0.75)).frame(width: 38, height: 4)
            Capsule().fill(.white.opacity(0.35)).frame(width: 54, height: 3)
        }
        .padding(.leading, 6)
    }

    private func box(_ opacity: Double) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(.white.opacity(opacity))
    }
}
