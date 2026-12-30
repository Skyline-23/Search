import JavaScriptCore
import WebKit
import XCTest
@testable import Search

@available(macOS 15.4, *)
final class ExtensionWorkerFetchTests: XCTestCase {
    /// Exercise both WebKit behaviors, regardless of which one is installed.
    /// Tests/extension_worker_fetch.py also hands an actual worker a port.
    func testOnlyMissingLocalScriptsFallBackWithEitherKindOfController() throws {
        let fixture = RepositoryFiles.tests.appendingPathComponent("ExtensionWorkerRecovery/shim-harness.js")
        let harness = try String(contentsOf: fixture, encoding: .utf8)
        for native in [false, true] {
            let js = try XCTUnwrap(JSContext())
            js.evaluateScript("const console = { log() {}, error() {} };\n" + harness)
            js.evaluateScript("""
            const fixture = recoveryFixture(false);
            Object.assign(globalThis, fixture.root);
            window = top = globalThis;
            globalThis.BroadcastChannel = class { postMessage() {} };
            globalThis.URL = class {
              constructor(href, base) {
                this.href = base ? base + href : href;
                this.origin = this.href.split('/').slice(0, 3).join('/');
                this.pathname = this.href.slice(this.origin.length).split('?')[0];
              }
            };
            globalThis.HTMLScriptElement = class { constructor(src) { this.src = src; } };
            const errors = [];
            document.addEventListener = (type, fn, capture) => { if (type === "error" && capture) errors.push(fn); };
            document.removeEventListener = (_, fn) => { const i = errors.indexOf(fn); if (i >= 0) errors.splice(i, 1); };
            const miss = (src) => errors.slice().forEach(fn => fn({ target: new HTMLScriptElement(src) }));
            const existing = \(native) ? { native: true } : null;
            const original = Promise.resolve({ active: existing });
            const service = navigator.serviceWorker = Object.create({
              get controller() { return existing; }, get ready() { return original; },
            });
            __SEARCH_SCRIPTS__ = ["/main.js", "-/empty.js"];
            """)
            XCTAssertNil(js.exception?.toString())
            js.evaluateScript(ExtensionShims.script.replacingOccurrences(of: "__SEARCH_WORKER_GENERATION__", with: "0"))
            XCTAssertNil(js.exception?.toString())
            js.evaluateScript("""
            const before = service.controller;
            miss('https://other.test/data');
            miss(location.origin + '/main.js?variant');
            miss(location.origin + '/empty.js');
            miss(location.origin + '/%');
            """)
            XCTAssertNil(js.exception?.toString())
            XCTAssertEqual(js.evaluateScript("!!before && before === service.controller")?.toBool(), true)
            if native {
                XCTAssertEqual(js.evaluateScript("before === existing && service.ready === original")?.toBool(), true)
            }
            js.evaluateScript("""
            miss(location.origin + '/data?theme=light');
            const fallback = service.ready;
            miss(location.origin + '/another');
            fallback.then(r => globalThis.reached = r.active === before);
            """)
            XCTAssertNil(js.exception?.toString())
            XCTAssertEqual(js.evaluateScript("service.controller === null")?.toBool(), true, "native: \(native)")
            XCTAssertEqual(js.evaluateScript("service.ready === fallback")?.toBool(), true)
            XCTAssertEqual(js.evaluateScript("reached")?.toBool(), true)
            if native {
                XCTAssertEqual(js.evaluateScript("fallback === original")?.toBool(), true)
            }
        }
    }
}
