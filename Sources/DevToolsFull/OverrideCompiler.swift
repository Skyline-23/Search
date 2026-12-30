import Foundation
import UniformTypeIdentifiers

/// Values captured together on the inspector actor, with no live session references.
struct OverrideInput: Sendable {
    let folder: URL
    let files: [DeveloperLocalOverrides.File]
    let text: [String: String]
    let disabled: Set<String>
    let headers: [DeveloperHeaderOverrides.File]
}

/// WebKit accepts dictionaries containing property-list values. Keep the values
/// checked across the actor boundary and only erase to Any at the SDK call.
struct OverridePayload: Sendable {
    typealias Item = [String: any Sendable]
    let items: [Item]
    let rules: [Item]
    let headerCount: Int
}

actor OverrideCompiler {
    /// Prepare binary bodies and match header rules once per update, even
    /// when multiple sessions use the same overrides folder.
    func prepare(_ input: OverrideInput?) -> OverridePayload? {
        guard !Task.isCancelled else { return nil }
        guard let input else { return OverridePayload(items: [], rules: [], headerCount: 0) }
        let rules = DeveloperHeaderOverrides.compiled(input.headers)
        let matchers = rules.compactMap { rule -> (NSRegularExpression, [DeveloperHeaderOverrides.Header])? in
            guard let expression = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
            return (expression, rule.headers)
        }
        var types: [String: String] = [:]
        var items: [OverridePayload.Item] = []
        for file in input.files where !file.isHeaders && !input.disabled.contains(file.path) {
            guard !Task.isCancelled else { return nil }
            let ext = (file.path as NSString).pathExtension.components(separatedBy: "%").first ?? ""
            let mime = types[ext] ?? UTType(filenameExtension: ext)?.preferredMIMEType ?? "text/plain"
            types[ext] = mime
            var added: [DeveloperHeaderOverrides.Header] = []
            if !matchers.isEmpty {
                let target = DeveloperLocalOverrides.target(forRelativePath: file.path)
                for (expression, values) in matchers where DeveloperHeaderOverrides.matches(target, expression: expression) {
                    added = DeveloperHeaderOverrides.merge(added, values)
                }
            }
            let headers = DeveloperHeaderOverrides.merge([.init(name: "Content-Type", value: mime)], added)
            var item: OverridePayload.Item = [
                "pattern": DeveloperLocalOverrides.urlPattern(forRelativePath: file.path),
                "mimeType": mime, "headers": DeveloperHeaderOverrides.object(headers)
            ]
            if let text = input.text[file.path] {
                item["content"] = text
                item["base64"] = false
            } else if let data = try? Data(contentsOf: input.folder.appendingPathComponent(file.path)) {
                guard !Task.isCancelled else { return nil }
                item["content"] = data.base64EncodedString()
                item["base64"] = true
            } else {
                continue
            }
            items.append(item)
        }
        let bridge: [OverridePayload.Item] = rules.map { rule in
            ["pattern": rule.pattern, "headers": rule.headers.map { ["name": $0.name, "value": $0.value] }]
        }
        return OverridePayload(items: items, rules: bridge, headerCount: input.headers.count)
    }
}
