import XCTest
@testable import DevToolsFull

@MainActor
final class OverrideCompilerTests: XCTestCase {
    func testPreparingContentPreservesRuleOrderAndBinaryBodies() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let address = "https://example.test/dev/app.js?size=3"
        let path = try XCTUnwrap(DeveloperLocalOverrides.relativePath(for: address))
        let blob = "example.test/image.png"
        let bytes = Data([0xff, 0x00, 0xf1])
        try FileManager.default.createDirectory(at: base.appendingPathComponent("example.test"), withIntermediateDirectories: true)
        try bytes.write(to: base.appendingPathComponent(blob))
        let headers: [DeveloperHeaderOverrides.File] = [
            .init(directory: "example.test/dev", rules: [
                .init(applyTo: "app.js?size=3", headers: [.init(name: "X-Test", value: "local")])
            ]),
            .init(directory: "", rules: [
                .init(applyTo: "*", headers: [.init(name: "x-test", value: "global")])
            ])
        ]
        let files = [path, ".headers", "example.test/skip.js", "example.test/missing.js", blob]
        let input = OverrideInput(folder: base, files: files.map { .init(path: $0) },
                                  text: [path: "const answer = 42", files[2]: "skip"],
                                  disabled: [files[2]], headers: headers)
        let compiler = OverrideCompiler()
        let value = await compiler.prepare(input)
        let payload = try XCTUnwrap(value)
        XCTAssertEqual(payload.items.count, 2)
        XCTAssertEqual(payload.headerCount, 2)
        XCTAssertEqual(payload.rules.compactMap { $0["pattern"] as? String },
                       DeveloperHeaderOverrides.compiled(headers).map(\.pattern))
        XCTAssertTrue(JSONSerialization.isValidJSONObject(["items": payload.items, "rules": payload.rules]))
        let first = try XCTUnwrap(payload.items.first)
        XCTAssertEqual(first["content"] as? String, input.text[path])
        XCTAssertEqual(first["base64"] as? Bool, false)
        let mime = try XCTUnwrap(first["mimeType"] as? String)
        let expected = DeveloperHeaderOverrides.apply(to: [.init(name: "Content-Type", value: mime)], url: address, in: headers)
        XCTAssertEqual(first["headers"] as? [String: String], DeveloperHeaderOverrides.object(expected))
        let binary = try XCTUnwrap(payload.items.last)
        XCTAssertEqual(binary["content"] as? String, bytes.base64EncodedString())
        XCTAssertEqual(binary["base64"] as? Bool, true)
        XCTAssertEqual(binary["mimeType"] as? String, "image/png")
        let cleared = await compiler.prepare(nil)
        XCTAssertEqual(cleared?.items.count, 0)
        XCTAssertEqual(cleared?.rules.count, 0)
    }

    func testCancelledPreparationCannotPublishAReplacement() async {
        let compiler = OverrideCompiler()
        let work = Task { await compiler.prepare(nil) }
        work.cancel()
        let payload = await work.value
        XCTAssertNil(payload)
    }
}
