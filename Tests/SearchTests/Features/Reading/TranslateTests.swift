import Combine
import EventDelivery
import TranslationRules
import XCTest
@testable import Search

/// A translation run against a real page, with the stand-in translator.
@MainActor
final class TranslateRunTests: WindowTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private static let french = """
        <html><body><p>Bonjour à tous, voici la page d'accueil du musée du Louvre à Paris.</p>
        <p>Le musée est ouvert tous les jours sauf le mardi, de neuf heures à dix-huit heures.</p>
        <script>window.fixtureReady = true</script></body></html>
        """

    private func frenchTab() async throws -> Tab {
        _ = NSApplication.shared
        let tab = Tab(services: testWindows.pageServices, bench: true)
        tab.web.loadHTMLString(Self.french, baseURL: URL(string: "https://translate-run.invalid/"))
        for _ in 0..<200 {
            if (try? await tab.web.evaluateJavaScript("window.fixtureReady")) as? Bool == true { return tab }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out loading the French page")
        throw CancellationError()
    }

    func testExistingRulesSurviveAnExplicitPause() {
        let store = testWindows.preferences.store
        let keys = ["translate.automatic", PageTranslator.alwaysKey]
        let saved = keys.map { store.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { store.set(value, forKey: key) } }
        keys.forEach(store.removeObject(forKey:))
        XCTAssertFalse(reloadedPreferences().automaticTranslation)
        store.set(["ja"], forKey: PageTranslator.alwaysKey)
        let migrated = reloadedPreferences()
        XCTAssertTrue(migrated.automaticTranslation)
        migrated.automaticTranslation = false
        let restored = reloadedPreferences()
        XCTAssertFalse(restored.automaticTranslation)
        XCTAssertEqual(restored.translateAlways, ["ja"])
    }

    /// Reconstruct preferences from the saved values, without retaining
    /// either the originating tab or its defaults object in the new graph.
    func testTranslationRulesRoundTripThroughAnIndependentStore() throws {
        let original = testWindows.preferences
        original.translateTarget = "ja"
        let tab = Tab(services: testWindows.pageServices, bench: true)
        tab.setAlwaysTranslates("fr", true)
        let privateTab = Tab(services: testWindows.pageServices, shy: true)
        privateTab.setAlwaysTranslates("de", true)

        let file = testFolder.appendingPathComponent("translation.plist")
        try FileManager.default.createDirectory(at: testFolder, withIntermediateDirectories: true)
        let saved = original.store.dictionaryRepresentation().filter { $0.key.hasPrefix("translate.") }
        try PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0)
            .write(to: file, options: .atomic)
        tab.setAlwaysTranslates("fr", false)
        original.translateTarget = "en"

        let fresh = isolatedSettings()
        let decoded = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
        for (key, value) in try XCTUnwrap(decoded as? [String: Any]) { fresh.set(value, forKey: key) }
        let restored = isolatedPreferences(store: fresh)
        XCTAssertTrue(restored.automaticTranslation)
        XCTAssertEqual(restored.translateAlways, ["fr"])
        XCTAssertEqual(restored.translateTarget, "ja")
        XCTAssertFalse(original.translateAlways.contains("fr"))
        XCTAssertEqual(original.translateTarget, "en")
    }

    func testTranslationRulesAndCompletionStayWithTheRequestingApplication() async throws {
        guard PageTranslator.enabled else { throw XCTSkip("Translate Page needs macOS 15 or later") }
        let other = isolatedWindows()
        let tab = try await frenchTab()
        tab.didCommit()
        testWindows.preferences.translateTarget = "en"
        other.preferences.translateTarget = "de"
        let second = Tab(services: other.pageServices, bench: true)
        tab.setAlwaysTranslates("fr", true)
        XCTAssertFalse(second.alwaysTranslates("fr"))
        XCTAssertTrue(tab.alwaysTranslates("fr"))
        var reports = [[String: Any]]()
        let reply = PageReply<[String: Any]>(dismissed: ["error": "dropped"]) { publisher in
            publisher.sink { reports.append($0) }
        }
        let run = try XCTUnwrap(PageTranslator.start(tab, reply: reply))
        XCTAssertEqual(TranslationLanguage.code(run.target), "en")
        XCTAssertEqual(other.preferences.translateTarget, "de")
        run.end(restore: false)
        run.end(restore: false)
        await Task.yield()
        XCTAssertEqual(reports.count, 1)
        XCTAssertNil(reports.first?["error"])
    }

    func testAutomaticTranslationHonorsRulesAndPause() async throws {
        let tab = try await frenchTab()
        tab.didCommit()
        let prefs = testWindows.preferences
        let saved = (prefs.automaticTranslation, prefs.translateAlways, prefs.translateTarget)
        defer {
            tab.translationGone(sleeping: false)
            (prefs.automaticTranslation, prefs.translateAlways, prefs.translateTarget) = saved
        }
        prefs.translateTarget = "en"
        prefs.translateAlways = ["fr"]
        prefs.automaticTranslation = false
        tab.translateIfWanted()
        XCTAssertNil(tab.translator)
        let privateTab = Tab(services: testWindows.pageServices, shy: true, bench: true)
        privateTab.setAlwaysTranslates("ja", true)
        XCTAssertTrue(privateTab.alwaysTranslates("ja"))
        XCTAssertFalse(prefs.automaticTranslation)
        XCTAssertEqual(prefs.translateAlways, ["fr"])

        prefs.automaticTranslation = true
        tab.translateIfWanted()
        // Pause before the asynchronous language sample comes back.
        prefs.automaticTranslation = false
        _ = try await tab.web.evaluateJavaScript("document.body.innerText")
        XCTAssertNil(tab.translator)
        tab.setAlwaysTranslates("fr", true)
        XCTAssertTrue(prefs.automaticTranslation)
        tab.translateIfWanted()
        for _ in 0..<200 where tab.translation?.phase != .done {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(tab.translation, TranslationMark(from: "fr", to: "en", phase: .done))
    }

    func testRevealingExistingMenuTextAndRestoringIt() async throws {
        let tab = try await frenchTab()
        let web = tab.web
        defer { tab.translationGone(sleeping: false) }
        _ = try await web.evaluateJavaScript("""
            document.body.insertAdjacentHTML('beforeend', `
              <section role="tabpanel" id="panel" aria-hidden="true">
                <a id="games">Jeux</a><div id="nested" hidden>Cartes</div>
                <span translate="no" id="skip">Marque</span>
                <p hidden id="shown" style="display: block">Livres</p>
              </section>`); true
            """)
        XCTAssertNotNil(PageTranslator.start(tab, to: Locale.Language(identifier: "en")))
        for _ in 0..<200 where tab.translation?.phase != .done {
            try await Task.sleep(for: .milliseconds(25))
        }
        func check(_ expression: String) async throws {
            for _ in 0..<150 {
                if try await web.evaluateJavaScript(expression) as? Bool == true { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTFail(expression)
        }
        try await check("games.textContent === 'Jeux'")
        _ = try await web.evaluateJavaScript("panel.setAttribute('aria-hidden', 'false'); true")
        try await check("games.textContent === '[fr→en] Jeux' && nested.textContent === 'Cartes'")
        try await check("shown.textContent === '[fr→en] Livres'")
        _ = try await web.evaluateJavaScript("nested.hidden = false; true")
        try await check("nested.textContent === '[fr→en] Cartes' && skip.textContent === 'Marque'")
        _ = try await web.evaluateJavaScript("panel.setAttribute('aria-hidden','true'); panel.removeAttribute('aria-hidden'); true")
        try await Task.sleep(for: .milliseconds(500))
        try await check("games.textContent === '[fr→en] Jeux'")
        tab.translator?.end(restore: true)
        try await check("games.textContent === 'Jeux' && nested.textContent === 'Cartes'")
    }

    func testARunLeftByANewPageMarksNothing() async throws {
        let shown = try await frenchTab()
        XCTAssertNotNil(PageTranslator.start(shown, to: Locale.Language(identifier: "en")))
        for _ in 0..<200 where shown.translation?.phase != .done {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(shown.translation, TranslationMark(from: "fr", to: "en", phase: .done))
        shown.translationGone(sleeping: false)

        // The page goes while the first collect is still out in the page.
        let left = try await frenchTab()
        XCTAssertNotNil(PageTranslator.start(left, to: Locale.Language(identifier: "en")))
        left.translationGone(sleeping: false)
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(left.translator)
        XCTAssertNil(left.translation)
    }
}
