import Testing
@testable import NotchTuneApp

struct LiquidGlassSettingsTests {
    @Test
    func defaultsUseClearGlassForOpenAndExternalClosedSurfaces() {
        let settings = LiquidGlassSettings()

        #expect(settings.isEnabled)
        #expect(settings.style == .clear)
        #expect(settings.tintStrength == 0.22)
        #expect(settings.openGlass?.style == .clear)
        #expect(settings.closedGlass(layout: .external)?.style == .clear)
        #expect(settings.closedGlass(layout: .macbook) == nil)
    }

    @Test
    func disablingGlassFallsBackToSolidInkEverywhere() {
        var settings = LiquidGlassSettings()
        settings.isEnabled = false

        #expect(settings.openGlass == nil)
        #expect(settings.closedGlass(layout: .external) == nil)
        #expect(settings.closedGlass(layout: .macbook) == nil)
    }

    @Test
    func theBuiltInNotchIsGlassOnlyWhenAsked() {
        var settings = LiquidGlassSettings()
        settings.style = .regular
        settings.openView = false
        #expect(settings.closedGlass(layout: .macbook) == nil)
        settings.closedNotch = true
        #expect(settings.closedGlass(layout: .macbook) == settings.closedGlass(layout: .external))
        settings.isEnabled = false
        #expect(settings.closedGlass(layout: .macbook) == nil)
    }
}
