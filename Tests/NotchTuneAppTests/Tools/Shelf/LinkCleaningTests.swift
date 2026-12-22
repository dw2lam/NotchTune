import AppKit
import Testing
@testable import NotchTuneApp

struct LinkCleaningTests {
    @Test(arguments: [
        ("https://example.com/path?utm_source=news&id=42&fbclid=abc", "https://example.com/path?id=42"),
        (" https://example.com/?GCLID=one&utm_campaign=x#section ", "https://example.com/#section"),
        ("https://example.com/?id=42", "https://example.com/?id=42"),
        ("https://www.bilibili.com/video/BV1/?spm_id_from=333.1&vd_source=3b", "https://www.bilibili.com/video/BV1/"),
        ("https://www.bilibili.com/video/BV1/?p=3&t=90&vd_source=abc", "https://www.bilibili.com/video/BV1/?p=3&t=90"),
        ("https://search.bilibili.com/all?keyword=swift&from_source=web", "https://search.bilibili.com/all?keyword=swift"),
        ("https://youtu.be/TImS?si=Xq1&t=42", "https://youtu.be/TImS?t=42"),
        ("https://www.youtube.com/watch?v=TImS", "https://www.youtube.com/watch?v=TImS"),
        ("https://x.com/user/status/1?s=20&t=abc", "https://x.com/user/status/1"),
        ("https://example.com/?si=keep&t=keep&s=keep", "https://example.com/?si=keep&t=keep&s=keep"),
        ("https://open.spotify.com/track/abc?si=xyz", "https://open.spotify.com/track/abc"),
        ("https://www.reddit.com/r/a/?%24deep_link=true&%243p=x&share_id=y&sort=new", "https://www.reddit.com/r/a/?sort=new"),
        ("https://www.xiaohongshu.com/?shareRedId=a&exSource=b&id=1", "https://www.xiaohongshu.com/?id=1"),
        ("https://www.amazon.ca/dp/B01?ref_=abc&pf_rd_r=1&th=1", "https://www.amazon.ca/dp/B01?th=1"),
        ("https://www.google.com/search?q=swift&ei=a&ved=b", "https://www.google.com/search?q=swift"),
        ("https://www.linkedin.com/jobs/view/1/?trackingId=a&refId=b", "https://www.linkedin.com/jobs/view/1/"),
        ("https://notyoutube.com/?si=1", "https://notyoutube.com/?si=1"),
        ("https://example.com/?flag&utm_medium&utm_source=news&id=1", "https://example.com/?flag&id=1"),
        ("https://example.com/?%75tm_source=news&id=1", "https://example.com/?id=1"),
        // A wrapped link's own trackers belong to the wrapped link.
        ("https://example.com/?redirect=https%3A%2F%2Fexample.org%2F%3Futm_source%3Dkeepme%26z%3D9&gclid=1",
         "https://example.com/?redirect=https%3A%2F%2Fexample.org%2F%3Futm_source%3Dkeepme%26z%3D9"),
    ])
    func trackersGoAndTheRestStays(input: String, expected: String) {
        #expect(LinkCleaning.clean(input)?.url == expected)
    }

    @Test(arguments: [
        "https://example.com/", "https://example.com/?", "https://example.com/path?a=1&a=2",
        "https://example.com/?q=a+b&r=%5B%5D&s=%20x", "https://user:pw@example.com:8443/p?id=1", "https://[::1]:8443/p?id=1",
        "https://example.com/url?q=https%3A%2F%2Fexample.com%2F%3Fa%3D1%26utm_source%3Dnews&sa=U",
        "https://éxample.com/cafe\u{0301}?x=%2f&q=é#re\u{0301}sume\u{0301}",
    ])
    func aCleanLinkComesBackByteForByte(link: String) throws {
        let result = try #require(LinkCleaning.clean(link))
        #expect(result.url.utf8.elementsEqual(link.utf8))
        #expect(result.removed.isEmpty)
    }

    @Test(arguments: [
        ("https://example.com/p?x=%2f&q=é&utm_source=x", "https://example.com/p?x=%2f&q=é"),
        ("https://example.com/p?utm_source=x&\u{0301}id=1", "https://example.com/p?\u{0301}id=1"),
        ("https://example.com/p?fbclid=\u{0301}x&id=1", "https://example.com/p?id=1"),
        ("https://example.com/p?utm_source=x#\u{0301}keep?utm_medium=y", "https://example.com/p#\u{0301}keep?utm_medium=y"),
        ("https://example.com/p?utm_source=x#", "https://example.com/p#"),
        ("https://example.com/p?utm_source=x&", "https://example.com/p?"),
        ("https://example.com/p?&utm_source=x&&id=%26%3D%3F%23", "https://example.com/p?&&id=%26%3D%3F%23"),
        ("https://example.com/p#fragment?utm_source=x", "https://example.com/p#fragment?utm_source=x"),
    ])
    func everySurvivingByteIsKept(input: String, expected: String) {
        #expect(LinkCleaning.clean(input)?.url.utf8.elementsEqual(expected.utf8) == true)
    }

    @Test(arguments: [
        "not a url", "", "ftp://example.com/?utm_source=x", "mailto:a@b.c?utm_source=x", "example.com?utm_source=x",
        "https://a.example/x?utm_source=x\nhttps://b.example/y", "https://a.example/x?utm_source=x https://b.example/y",
        "https://?utm_source=x",
    ])
    func onlyOneWebLinkCounts(text: String) {
        #expect(LinkCleaning.clean(text) == nil)
    }

    @Test
    func removedNamesAreListedOnce() {
        #expect(LinkCleaning.clean("https://example.com/?utm_source=a&fbclid=b&utm_source=c")?.removed == ["utm_source", "fbclid"])
    }

    @Test
    func rulesAreADifferenceFromTheTables() {
        var rules = LinkCleaning.Rules()
        rules.setEnabled(LinkCleaning.anyUTM, on: LinkCleaning.allSites, false)
        #expect(LinkCleaning.clean("https://example.com/?utm_source=n&fbclid=a&id=1", rules: rules)?.url
            == "https://example.com/?utm_source=n&id=1")

        rules = .init()
        rules.setEnabled("si", on: "youtube.com", false)
        #expect(LinkCleaning.clean("https://www.youtube.com/watch?v=1&si=x&feature=share", rules: rules)?.url
            == "https://www.youtube.com/watch?v=1&si=x")
        rules.setEnabled("si", on: "youtube.com", true)
        #expect(rules == LinkCleaning.Rules())

        rules.add("sudaref", to: "weibo.com")
        #expect(LinkCleaning.clean("https://weibo.com/a?sudaref=x&id=1", rules: rules)?.url == "https://weibo.com/a?id=1")
        #expect(LinkCleaning.clean("https://example.com/?sudaref=x", rules: rules)?.removed == [])
        // Off, deleted and added again: on.
        rules.setEnabled("sudaref", on: "weibo.com", false)
        #expect(LinkCleaning.clean("https://weibo.com/a?sudaref=x", rules: rules)?.removed == [])
        rules.remove("sudaref", from: "weibo.com")
        rules.add("sudaref", to: "weibo.com")
        #expect(LinkCleaning.clean("https://weibo.com/a?sudaref=x", rules: rules)?.removed == ["sudaref"])

        rules.add("ref", to: LinkCleaning.allSites)
        #expect(LinkCleaning.clean("https://example.com/?REF=1&reference=2", rules: rules)?.url == "https://example.com/?reference=2")
        #expect(LinkCleaning.Rules(added: LinkCleaning.stored(rules.added), disabled: LinkCleaning.stored(rules.disabled)) == rules)
    }

    @Test
    func groupsListEverySiteWithTheUsersNames() throws {
        var rules = LinkCleaning.Rules()
        rules.add("ref", to: LinkCleaning.allSites)
        rules.add("sudaref", to: "weibo.com")
        rules.setEnabled("fbclid", on: LinkCleaning.allSites, false)
        let groups = LinkCleaning.groups(rules)
        let everywhere = try #require(groups.first)
        #expect(everywhere.site == LinkCleaning.allSites)
        #expect(everywhere.names.first?.name == LinkCleaning.anyUTM)
        #expect(everywhere.names.contains { $0.name == "fbclid" && !$0.isEnabled })
        #expect(everywhere.names.contains { $0.name == "ref" && !$0.isBuiltIn })
        #expect(groups.contains { $0.site == "weibo.com" } && groups.contains { $0.site == "youtube.com" })
        #expect(groups.flatMap(\.names).allSatisfy { $0.name == $0.name.lowercased() })
    }

    @Test(arguments: [
        (" https://WWW.Weibo.com/path?x=1 ", "weibo.com"), ("https://user@Shop.Example.com:8080/x", "shop.example.com"),
        ("shop.example.com:8080", "shop.example.com"), ("https://192.0.2.1:8080/x", "192.0.2.1"),
        ("https://user:pass@[2001:db8::192.0.2.1]:8080/x", "[2001:db8::192.0.2.1]"),
    ])
    func aSiteIsReadFromWhateverIsTyped(text: String, site: String) {
        #expect(LinkCleaning.siteKey(from: text) == site)
    }

    @Test
    func nonsenseIsNotASiteOrAName() {
        for text in ["not a host", ".example.com", "https://user@:8080/x", "example.com|ref", "localhost"] {
            #expect(LinkCleaning.siteKey(from: text) == nil)
        }
        #expect(LinkCleaning.parameterName(from: " Ref ") == "ref")
        for text in ["", "a=b", "a b", "a&b", "a|b"] { #expect(LinkCleaning.parameterName(from: text) == nil) }
    }

    @Test
    func onlyALinkOnItsOwnIsRewritten() {
        let text = "public.utf8-plain-text"
        #expect(LinkCleaning.canRewrite(types: [text, "public.url", "public.url-name"]))
        #expect(LinkCleaning.canRewrite(types: [text, "public.html", "public.rtf", "org.chromium.source-url"]))
        #expect(LinkCleaning.canRewrite(types: [text, "com.apple.linkpresentation.metadata"]))
        for other in [
            "public.tiff", "public.file-url", "NSFilenamesPboardType", "com.apple.pasteboard.promised-file-url",
            "com.adobe.pdf", "com.apple.webarchive", PasteboardMark.concealed, PasteboardMark.transient,
        ] {
            #expect(!LinkCleaning.canRewrite(types: [text, other]), "\(other)")
        }
        #expect(!LinkCleaning.canRewrite(types: []))
    }

    @Test
    func aLinksTitleSurvives() {
        let link = "https://a.com/?id=1&utm_source=x"
        #expect(LinkCleaning.replacing(link, with: "https://a.com/?id=1", inHTML: "<a href=\"https://a.com/?id=1&amp;utm_source=x\">A page</a>")
            == "<a href=\"https://a.com/?id=1\">A page</a>")
        #expect(LinkCleaning.replacing(link, with: "https://a.com/", inHTML: "<b>Something else</b>") == nil)
    }
}
