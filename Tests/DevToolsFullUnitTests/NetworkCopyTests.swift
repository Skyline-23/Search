import XCTest
@testable import DevToolsFull

final class NetworkCopyTests: XCTestCase {
    @MainActor
    func testFormatsPreserveTheRequestResponseAndShellSeparators() async {
        let request = DeveloperRequestDetails([
            "url": "https://example.test/", "method": "POST", "postData": "text",
            "requestHeaders": [["Content-Type", "text/plain"]],
            "response": ["status": 200, "headers": [["X-Example", "one"]]], "body": "sample"
        ])
        let cases: [(DeveloperRequestCopy.Format, String)] = [
            (.curl, DeveloperRequestCopy.curl(request)), (.powerShell, DeveloperRequestCopy.powerShell(request)),
            (.fetch, DeveloperRequestCopy.fetch(request)), (.node, DeveloperRequestCopy.fetch(request, node: true)),
            (.requestHeaders, DeveloperRequestCopy.requestHeaders(request)),
            (.responseHeaders, DeveloperRequestCopy.responseHeaders(request)), (.response, "sample"), (.stack, "")
        ]
        for (format, expected) in cases {
            let text = await format.text(for: request)
            XCTAssertEqual(text, expected)
            let all = await format.join(["a", "b"])
            XCTAssertEqual(all, format == .powerShell ? "a;\r\nb" : "a ;\nb")
        }
    }
}
