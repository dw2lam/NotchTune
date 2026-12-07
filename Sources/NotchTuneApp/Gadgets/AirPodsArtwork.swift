import AppKit
import SwiftUI

/// The picture on the AirPods card: the 3D model when one ships for that
/// model (`AirPodsModelAsset`), otherwise Apple's own glyphs for it.
struct AirPodsArtwork: View {
    let airPods: AirPodsStatus
    let holder: AirPodsSceneHolder
    var isLive: Bool
    var followsHead: Bool
    var snapshot: NSImage?

    var body: some View {
        ZStack {
            if holder.scene(for: airPods.productID) != nil {
                model.transition(.opacity)
            } else {
                glyphs.transition(.opacity)
            }
        }
    }

    private var model: some View {
            AirPodsModelView(
                holder: holder,
                leftInEar: airPods.leftInEar,
                rightInEar: airPods.rightInEar,
                caseCharging: airPods.caseBattery?.isCharging == true,
                isLive: isLive,
                followsHead: followsHead,
                snapshot: snapshot
            )
    }

    private var glyphs: some View {
            AirPodsGlyphArt(
                family: .forProduct(airPods.productID),
                leftInEar: airPods.leftInEar,
                rightInEar: airPods.rightInEar
            )
    }
}

/// A 3D model of an AirPods model: added by the user under Application
/// Support/NotchTune/AirPods, or bundled as Resources/AirPods/<name>.usdz
/// (or .scn, .usdc, .usda, .dae, .obj). Without one the card draws glyphs.
enum AirPodsModelAsset {
    static let fileExtensions = ["usdz", "scn", "usdc", "usda", "dae", "obj"]

    /// The model's file names to look for, most specific first.
    static func names(for productID: UInt32?) -> [String] {
        switch productID {
        // Every AirPods Pro (1st gen, 2nd Lightning and USB-C, 3rd) shares one model.
        case 0x200E, 0x2014, 0x2024, 0x2027: ["AirPodsPro", "AirPodsPro3"]
        default: []
        }
    }

    /// Where a model can be added without shipping it in the app:
    /// ~/Library/Application Support/NotchTune/AirPods/<name>.usdz.
    static var userDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("NotchTune/AirPods", isDirectory: true)
    }

    /// A model the user added comes first, then one in the app.
    static func url(for productID: UInt32?, in bundle: Bundle = .appResources, userDirectory: URL? = userDirectory) -> URL? {
        for name in names(for: productID) {
            if let userDirectory {
                for ext in fileExtensions {
                    let url = userDirectory.appendingPathComponent(name).appendingPathExtension(ext)
                    if FileManager.default.fileExists(atPath: url.path) { return url }
                }
            }
            for ext in fileExtensions {
                if let url = bundle.url(forResource: name, withExtension: ext, subdirectory: "AirPods")
                    ?? bundle.url(forResource: name, withExtension: ext) {
                    return url
                }
            }
        }
        return nil
    }
}

/// Which SF Symbols draw an AirPods model: the pair, each bud where the
/// model has its own (Pro, AirPods 4), and the case.
struct AirPodsGlyphFamily: Equatable {
    var pair: String
    var left: String?
    var right: String?
    var chargingCase: String?

    static func forProduct(_ productID: UInt32?) -> AirPodsGlyphFamily {
        switch productID {
        // AirPods 4, with and without noise cancellation.
        case 0x2019, 0x201B:
            return resolve(pair: ["airpods.gen4", "airpods"], left: ["airpods.gen4.left"], right: ["airpods.gen4.right"],
                           chargingCase: ["airpods.gen4.chargingcase.wireless.fill", "airpods.chargingcase.wireless.fill"])
        // AirPods (3rd generation).
        case 0x2013:
            return resolve(pair: ["airpods.gen3", "airpods"], left: [], right: [],
                           chargingCase: ["airpods.gen3.chargingcase.wireless.fill", "airpods.chargingcase.wireless.fill"])
        // AirPods (1st and 2nd generation).
        case 0x2002, 0x200F:
            return resolve(pair: ["airpods"], left: [], right: [],
                           chargingCase: ["airpods.chargingcase.wireless.fill", "airpods.chargingcase.fill"])
        // AirPods Max (Lightning, USB-C): no case to show.
        case 0x200A, 0x201F:
            return resolve(pair: ["airpods.max", "airpodsmax"], left: [], right: [], chargingCase: [])
        // AirPods Pro (all generations), and anything not known yet.
        default:
            return resolve(pair: ["airpods.pro", "airpodspro"], left: ["airpods.pro.left"], right: ["airpods.pro.right"],
                           chargingCase: ["airpods.pro.chargingcase.wireless.fill", "airpodspro.chargingcase.wireless.fill"])
        }
    }

    /// The first name in each list this macOS has (older systems lack some).
    private static func resolve(pair: [String], left: [String], right: [String], chargingCase: [String]) -> AirPodsGlyphFamily {
        func first(_ names: [String]) -> String? {
            names.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
        }
        let l = first(left)
        let r = first(right)
        return AirPodsGlyphFamily(
            pair: first(pair) ?? "airpodspro",
            // Both or neither: one bud alone beside the pair glyph would mismatch.
            left: l != nil && r != nil ? l : nil,
            right: l != nil && r != nil ? r : nil,
            chargingCase: first(chargingCase)
        )
    }
}

/// Glyph art for the AirPods card: left and right bud side by side over the
/// case, the way Control Center draws them. A bud out of the ear dims and
/// drops a little toward the case.
struct AirPodsGlyphArt: View {
    let family: AirPodsGlyphFamily
    var leftInEar: Bool?
    var rightInEar: Bool?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 12) {
            if let left = family.left, let right = family.right {
                HStack(spacing: 4) {
                    bud(left, inEar: leftInEar ?? true)
                    bud(right, inEar: rightInEar ?? true)
                }
            } else {
                bud(family.pair, inEar: (leftInEar ?? true) || (rightInEar ?? true))
            }
            if let chargingCase = family.chargingCase {
                Image(systemName: chargingCase)
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .symbolRenderingMode(.hierarchical)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }

    private func bud(_ name: String, inEar: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 60, weight: .light))
            .foregroundStyle(.white.opacity(inEar ? 0.95 : 0.3))
            .offset(y: inEar ? 0 : 10)
            .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? true : inEar)
            .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.78), value: inEar)
    }
}
