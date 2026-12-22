import Foundation
import Testing
@testable import NotchTuneApp

struct CommandBarSearchTests {
    private func entry(_ title: String, _ source: CommandBarSource = .apps, keywords: String = "", alias: String = "") -> CommandBarEntry {
        CommandBarEntry(CommandBarItem(
            id: title, source: source, title: title, icon: .symbol("star"), keywords: keywords, action: .copy(title)
        ), alias: alias)
    }

    private func titles(_ entries: [CommandBarEntry], _ query: String, usage: [String: CommandBarUse] = [:]) -> [String] {
        CommandBarRanker.rank([entries], query: query, usage: usage, now: 100, limit: 8).map(\.item.title)
    }

    @Test
    func aTitleBeatsItsStartAndTheStartBeatsTheMiddle() {
        let apps = [entry("Live Notes"), entry("Notes Plus"), entry("Notes"), entry("Mail")]
        #expect(titles(apps, "notes") == ["Notes", "Notes Plus", "Live Notes"])
        #expect(titles(apps, "NÓTES").first == "Notes")
    }

    @Test
    func initialsTyposAndMissingLettersStillFind() {
        let apps = [entry("Visual Studio Code"), entry("Safari"), entry("Calendar")]
        #expect(titles(apps, "vsc").first == "Visual Studio Code")
        #expect(titles(apps, "sfri").first == "Safari")
        #expect(titles(apps, "safrai").first == "Safari")
        #expect(titles(apps, "code studio").first == "Visual Studio Code")
        #expect(titles(apps, "zzz").isEmpty)
    }

    @Test
    func keywordsFindAndAliasesWin() {
        let apps = [entry("Displays", .macSettings, keywords: "resolution refresh rate"), entry("PS Remote"), entry("Photoshop", alias: "ps")]
        #expect(titles(apps, "resolution") == ["Displays"])
        #expect(titles(apps, "ps").first == "Photoshop")
    }

    @Test
    func habitsOrderEqualMatchesOnly() {
        let apps = [entry("Slack"), entry("Slides"), entry("S")]
        let usage = ["Slides": CommandBarUse(count: 30, lastUsed: 90)]
        #expect(titles(apps, "sl", usage: usage) == ["Slides", "Slack"])
        #expect(titles(apps, "s", usage: usage).first == "S")
    }

    @Test
    func useIsCountedAndTheOldestForgotten() {
        var usage: [String: CommandBarUse] = [:]
        for index in 0..<(CommandBarUsage.storedLimit + 20) {
            usage = CommandBarUsage.recording(usage, id: "\(index)", now: Double(index))
        }
        #expect(usage.count == CommandBarUsage.storedLimit && usage["0"] == nil && usage["219"] != nil)
        let once = CommandBarUse(count: 1, lastUsed: 0)
        #expect(CommandBarUsage.boost(for: once, now: 60) > CommandBarUsage.boost(for: once, now: 90 * 86400))
        #expect(CommandBarUsage.decode(Data("junk".utf8)).isEmpty)
    }

    /// The bar ranks on each keystroke. A debug build on a busy machine is
    /// many times slower than what ships, and this still has to be brisk.
    @Test
    func rankingFiveThousandRowsIsQuick() {
        let words = ["Photo", "Studio", "Code", "Music", "Terminal", "Notes", "Preview", "Safari", "Draft", "Mail"]
        let entries = (0..<5000).map { index in
            entry("\(words[index % 10]) \(words[index / 10 % 10]) \(index)", keywords: "\(words[index / 100 % 10]) tool")
        }
        var best = Duration.seconds(60)
        for query in ["s", "studio", "photo code", "termnial", "zqx", "mus"] {
            for _ in 0..<3 {
                best = min(best, ContinuousClock().measure {
                    _ = CommandBarRanker.rank([entries], query: query, limit: 8)
                })
            }
        }
        var slowest = Duration.zero
        for query in ["s", "studio", "photo code", "termnial", "zqx", "mus"] {
            let time = (0..<5).map { _ in
                ContinuousClock().measure { _ = CommandBarRanker.rank([entries], query: query, limit: 8) }
            }.min()!
            slowest = max(slowest, time)
        }
        print("commandBar.rank 5000: best \(best), slowest query \(slowest)")
        #expect(slowest < .milliseconds(400))
    }

    @Test
    func theCalculatorAnswers() throws {
        let us = Locale(identifier: "en_US")
        func answer(_ text: String) -> String? { CommandBarCalculator.evaluate(text, locale: us)?.formatted }
        #expect(answer("12*4") == "48")
        #expect(answer("(2+3)^2") == "25")
        #expect(answer("20% of 50") == "10")
        #expect(answer("5 km in m")?.hasPrefix("5,000") == true)
        #expect(answer("100 c in f")?.hasPrefix("212") == true)
        #expect(answer("safari") == nil)
        #expect(answer("2024") == nil)
        #expect(answer("1/0") == nil)
    }

    /// Three numbers in a row are a sum unless they can be a day.
    @Test
    func sumsAreToldFromDates() {
        let us = Locale(identifier: "en_US")
        func answer(_ text: String) -> String? { CommandBarCalculator.evaluate(text, locale: us)?.formatted }
        #expect(answer("100-20-30") == "50")
        #expect(answer("1000-200-50") == "750")
        #expect(answer("8-3-2") == "3")
        #expect(answer("10/2/5") == "1")
        #expect(answer("100/5/20") == "1")
        for date in ["2026-07-27", "2026-7-27", "27/07/2026", "7/27/2026", "27-7-2026", "12/25/26", "27/7/26", "05-06-07", "1/2", "10:30"] {
            #expect(CommandBarCalculator.looksLikeDateOrTime(date) == (date != "1/2"), "\(date)")
        }
    }

    @Test
    func wholeNumbersAreExact() {
        let us = Locale(identifier: "en_US")
        func answer(_ text: String) -> String? { CommandBarCalculator.evaluate(text, locale: us)?.formatted }
        #expect(answer("2^40") == "1,099,511,627,776")
        #expect(answer("12345678*12345678") == "152,415,765,279,684")
        #expect(answer("10^15-1") == "999,999,999,999,999")
        #expect(answer("0-10^14") == "-100,000,000,000,000")
        // Past that a number isn't exact any more, and says so.
        #expect(answer("10^15+1") == "1e15")
        #expect(answer("2^60") == "1.1529215e18")
    }

    /// Beijing, Geneva and Munich have no time zone of their own.
    @Test
    func everyPlaceTheTimeIsKnownForAnswers() {
        for place in CommandBarDates.placeAliases.keys {
            #expect(CommandBarDates.evaluate("time in \(place)") != nil, "\(place)")
        }
    }

    @Test
    func datesAndTimesAnswer() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let us = Locale(identifier: "en_US")
        #expect(CommandBarDates.evaluate("in 3 days", now: now, calendar: calendar, locale: us) != nil)
        #expect(CommandBarDates.evaluate("time in tokyo", now: now, calendar: calendar, locale: us) != nil)
        #expect(CommandBarDates.evaluate("notes", now: now, calendar: calendar, locale: us) == nil)
    }

    @Test
    func addressesAreToldFromWords() {
        #expect(LaunchURL.typed("example.com")?.absoluteString == "https://example.com")
        #expect(LaunchURL.typed("report") == nil)
        #expect(LaunchURL.typed("me@example.com") == nil)
        #expect(LaunchURL.normalized("mailto:me@example.com") == "mailto:me@example.com")
        #expect(LaunchURL.normalized("localhost:3000") == "https://localhost:3000")
        #expect(LaunchURL.normalized("two words") == nil)
    }

    @Test
    func savedSearchesTakeWhatFollowsTheirName() {
        #expect(CommandBarSaved.argument(query: "GH Swift & more", name: "gh") == "Swift & more")
        #expect(CommandBarSaved.argument(query: "ghost", name: "gh") == nil)
        let saved = CommandBarSaved(name: "gh", destination: "https://github.com/search?q={query}")
        #expect(saved.item(argument: "a&b c").action == .openURL("https://github.com/search?q=a%26b%20c"))
        #expect(saved.item().action == .complete("gh "))
        let script = CommandBarSaved(name: "go", kind: .script, destination: "/bin/go.sh")
        #expect(script.item(argument: "now").action == .script(path: "/bin/go.sh", argument: "now"))
    }

    @Test
    func emojiAreNamed() {
        let all = CommandBarEmoji.all()
        #expect(all.count > 800)
        #expect(Set(all.map(\.identity)).count == all.count)
        #expect(CommandBarEmoji.applying(.dark, to: "👍") == "👍🏿")
        #expect(CommandBarEmoji.applying(.dark, to: "🔥") == "🔥")
        #expect(CommandBarSearch.emojiQuery(from: ":fire") == "fire")
        #expect(CommandBarSearch.emojiQuery(from: "fire") == nil)
    }

    @Test
    func fileQueriesAreEscapedAndNoiseLeftOut() throws {
        let expression = try #require(CommandBarFileSearchSupport.expression(for: "a\"b re*port"))
        #expect(expression.contains("\\\"") && expression.contains("\\*"))
        #expect(CommandBarFileSearchSupport.expression(for: "a") == nil)
        let paths = ["/u/me/Notes.txt", "/u/me/.git/Notes.txt", "/u/me/build/Notes.txt"]
        #expect(CommandBarFileSearchSupport.offerable(paths: paths, patterns: ["build"], isPackage: { _ in false }) == ["/u/me/Notes.txt"])
        let row = CommandBarFileSearch.item(FoundFile(path: "/u/me/Notes.txt", type: "public.plain-text"), home: "/u/me")
        #expect(row.title == "Notes.txt" && row.subtitle == "~" && row.revealPath == "/u/me/Notes.txt")
    }

    @Test
    func appsAreFoundInFoldersButNotInsideApps() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("launch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["Zed.app/Contents/Helper.app", "Utilities/Alpha.app", ".hidden.app"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let apps = AppCatalog.scan(folders: [root.path], extras: []) { ($0 as NSString).lastPathComponent.replacingOccurrences(of: "Zed", with: "Zett") }
        #expect(apps.map(\.name) == ["Alpha", "Zett"])
        #expect(apps.map(\.otherName) == ["", "Zed"])
        #expect(AppCatalog.affectsList("/Applications/New.app"))
        #expect(!AppCatalog.affectsList("/Applications/New.app/Contents/Info.plist"))
        #expect(AppCatalog.affectsList("/Applications/Utilities"))
    }

    /// Browsers keep web apps in "Chrome Apps.localized", and a version number
    /// looks like a file's extension.
    @Test
    func appsAreFoundInFoldersWithADotInTheirName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("launch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["Chrome Apps.localized/Mail.app", "Python 3.13/IDLE.app", "Tool.bundle/Inside.app"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data().write(to: root.appendingPathComponent("Read me.txt"))
        let apps = AppCatalog.scan(folders: [root.path], extras: []) { ($0 as NSString).lastPathComponent }
        #expect(apps.map(\.name) == ["IDLE", "Mail"])
    }

    @Test
    func scriptsReportWhatTheyPrint() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("launch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func script(_ body: String, executable: Bool = true) throws -> String {
            let url = folder.appendingPathComponent(UUID().uuidString + ".sh")
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
            if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            return url.path
        }
        #expect(await LaunchScript.run(try script("echo \"got $1\""), argument: "a b") == LaunchScriptResult(output: "got a b", succeeded: true))
        #expect(await LaunchScript.run(try script("exit 3"), argument: "").succeeded == false)
        #expect(await LaunchScript.run(try script("echo", executable: false), argument: "").output.contains("chmod"))
        let slow = await LaunchScript.run(try script("exec sleep 30"), argument: "", timeout: 0.3)
        #expect(!slow.succeeded && slow.timedOut && slow.output.contains("too long"))
        let chatty = await LaunchScript.run(try script("yes | head -c 300000"), argument: "")
        #expect(chatty.succeeded && chatty.output.utf8.count <= LaunchScript.maxOutput)
    }
}
