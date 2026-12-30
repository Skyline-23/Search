import Combine
import JavaScriptCore
import MediaKeyRouting
import XCTest
@testable import Search

@MainActor
final class MediaKeysKeeperTests: XCTestCase {
    final class FakeTab: HandsKeysBack {
        var handed = 0
        func handBack() { handed += 1 }
    }

    func testTurningOffBackgroundKeysOnlyReleasesTheOwningApplicationsTab() {
        TestWorld.enter()
        let a = isolatedWindows(), b = isolatedWindows()
        let first = FakeTab(), second = FakeTab()
        a.preferences.keepsMediaKeys = true
        b.preferences.keepsMediaKeys = true
        let one = a.pageServices.handlers.mediaKeys
        let other = b.pageServices.handlers.mediaKeys
        _ = one.paused(first)
        _ = other.paused(second)
        XCTAssertFalse(one.handsBack(first))
        XCTAssertFalse(other.handsBack(second))
        a.preferences.keepsMediaKeys = false
        XCTAssertEqual(first.handed, 1)
        XCTAssertEqual(second.handed, 0)
        XCTAssertTrue(other.keeping)
        b.preferences.keepsMediaKeys = false
        XCTAssertEqual(second.handed, 1)
    }

    func testKeepMediaKeysSettingIsOffByDefaultAndFindable() {
        TestWorld.enter()
        let prefs = isolatedPreferences()
        XCTAssertFalse(prefs.keepsMediaKeys)
        XCTAssertTrue(SettingsIndex.find("media keys").contains { $0.id == "media.keepKeys" && $0.advanced && $0.within == "mouse.habits" })
        XCTAssertTrue(SettingsIndex.find("apple music").contains { $0.id == "media.keepKeys" })
        XCTAssertTrue(SettingsIndex.apply("media.keepKeys", true, to: prefs))
        XCTAssertTrue(prefs.keepsMediaKeys)
        XCTAssertEqual(SettingsIndex.values(prefs)["media.keepKeys"] as? Bool, true)
        XCTAssertTrue(SettingsIndex.apply("media.keepKeys", false, to: prefs))
        XCTAssertFalse(prefs.keepsMediaKeys)
    }

    func testHeldElementUnmutesOnNewTrackLoadstartAndEmptied() throws {
        let context = try XCTUnwrap(JSContext())
        var jsError: String?
        context.exceptionHandler = { _, e in jsError = e?.toString() }
        context.evaluateScript("""
        var window = this; window.top = window;
        var docListeners = {};
        function makeEl(id) {
          var listeners = {};
          return {
            id: id, paused: false, ended: false, muted: false, webkitPresentationMode: 'inline',
            addEventListener: function (t, f) { (listeners[t] = listeners[t] || []).push(f); },
            fire: function (t, trusted) {
              var e = { type: t, target: this, isTrusted: trusted !== false };
              (docListeners[t] || []).forEach(function (f) { f(e); });
              (listeners[t] || []).forEach(function (f) { f(e); });
            }
          };
        }
        var v1 = makeEl('v1'), v2 = makeEl('v2'), selfMuted = makeEl('selfMuted');
        selfMuted.muted = true;
        var document = {
          visibilityState: 'hidden',
          addEventListener: function (t, f) { (docListeners[t] = docListeners[t] || []).push(f); },
          querySelectorAll: function () { return [v1, v2, selfMuted]; },
          getElementsByTagName: function () { return [v1, v2, selfMuted]; }
        };
        window.addEventListener = function () {};
        """)
        context.evaluateScript(MediaKeys.watch)
        // Both v1 and v2 played, then paused, then Search hushed them.
        context.evaluateScript("""
        v1.fire('play'); v2.fire('play'); selfMuted.fire('play');
        v1.paused = true; v2.paused = true; selfMuted.paused = true;
        window.__officeMedia();
        """)
        XCTAssertTrue(context.evaluateScript("v1.muted && v2.muted && selfMuted.muted").toBool())
        // Synthetic events never unmute.
        context.evaluateScript("v1.fire('emptied', false); v2.fire('loadstart', false);")
        XCTAssertTrue(context.evaluateScript("v1.muted && v2.muted").toBool())
        // Trusted emptied/loadstart (playlist moving to next track) restores sound before play().
        context.evaluateScript("v1.fire('emptied', true); v2.fire('loadstart', true); selfMuted.fire('emptied', true);")
        XCTAssertFalse(context.evaluateScript("v1.muted").toBool(), "held element unmutes on emptied")
        XCTAssertFalse(context.evaluateScript("v2.muted").toBool(), "held element unmutes on loadstart")
        XCTAssertTrue(context.evaluateScript("selfMuted.muted").toBool(), "page-muted element stays muted")
        XCTAssertNil(jsError)
    }
}
