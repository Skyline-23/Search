import Combine
import os
import WebKit
import XCTest
import EventDelivery
@testable import Search

/// Fonts installed by hand, in a site style (SiteFonts.swift).
@MainActor
final class SiteFontsTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private final class Catalog: SiteFontCatalog {
        let requested = OSAllocatedUnfairLock(initialState: [Set<String>]())
        let mainThread = OSAllocatedUnfairLock(initialState: false)
        func faces(_ names: Set<String>) -> [SiteFonts.Face] {
            requested.withLock { $0.append(names) }
            if Thread.isMainThread { mainThread.withLock { $0 = true } }
            return []
        }
    }

    func testConcurrentPagesShareOneOffMainScanOnlyWithinTheirOwner() async {
        let local = Catalog(), other = Catalog()
        let fonts = SiteFonts(catalog: local)
        let css = "p {font-family: Test}"
        async let first = fonts.loaded(for: css)
        async let also = fonts.loaded(for: css)
        _ = await (first, also)
        XCTAssertEqual(local.requested.withLock { $0 }, [["test"]])
        XCTAssertFalse(local.mainThread.withLock { $0 })
        _ = await SiteFonts(catalog: other).loaded(for: css)
        XCTAssertEqual(other.requested.withLock { $0 }, [["test"]])
        _ = await fonts.loaded(for: "p {color: red}")
        XCTAssertEqual(local.requested.withLock { $0.count }, 1)
        _ = await fonts.loaded(for: "p {font-family: Next}")
        _ = await fonts.loaded(for: css)
        XCTAssertEqual(local.requested.withLock { $0 }, [["test"], ["next"], ["test"]])
    }

    func testTheSystemsOwnFontsAreLeftToThePage() {
        XCTAssertEqual(InstalledFonts().faces(["georgia", "menlo", "no such family"]).count, 0)
    }

    /// A site that lets no font in at all still wears the one handed over,
    /// and a page of another site gets nothing.
    func testAFontHandedOverIsWornWhateverTheSitesPolicy() async throws {
        let file = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Courier New.ttf")
        let data = try Data(contentsOf: file).base64EncodedString()
        let server = try LocalPageServer(["/": .init(type: "text/html", body: """
            <meta http-equiv="Content-Security-Policy" content="font-src 'none'">
            <p><span style="font: 40px 'Handed Over', Helvetica">iiiiiiiiii</span></p>
            """)])
        defer { server.stop() }
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 400), configuration: testWindows.pageServices.configuration(shy: true))
        web.load(URLRequest(url: server.url("/")))
        func width() async -> Double? {
            try? await web.evaluateJavaScript("document.querySelector('span')?.getBoundingClientRect().width") as? Double
        }
        for _ in 0..<200 where await width() == nil { try await Task.sleep(for: .milliseconds(25)) }
        let before = try unwrapped(await width())
        let faces = [(face: SiteFonts.Face(family: "Handed Over", file: file, weight: "400", italic: false), data: data)]
        await SiteFonts.put(faces, on: "elsewhere.example", in: web).presentedValue
        try await Task.sleep(for: .milliseconds(200))
        let elsewhere = await width()
        XCTAssertEqual(elsewhere, before)
        let count = "document.fonts.size"
        let none = try await web.evaluateJavaScript(count) as? Int
        XCTAssertEqual(none, 0, "nor can it see that there was one")
        await SiteFonts.put(faces, on: server.url("/").host() ?? "", in: web).presentedValue
        for _ in 0..<80 {
            if let now = await width(), now > before * 1.5 {
                // The page can see it wears a font, never the file's bytes.
                let bytes = try await web.evaluateJavaScript("""
                    [...document.fonts].some((f) => { for (const k in f) { const v = f[k];
                      if (v instanceof ArrayBuffer || ArrayBuffer.isView(v) || /^(data|blob|file):/.test(String(v))) return true; } return false; })
                    """) as? Bool
                XCTAssertEqual(bytes, false)
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let after = await width()
        XCTFail("still \(after ?? -1) wide, \(before) before")
    }

    private func unwrapped(_ value: Double?) throws -> Double { try XCTUnwrap(value) }
}
