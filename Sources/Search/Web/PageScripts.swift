import WebKit

/// Application-local scripts, reused across its windows and tab moves.
/// The scripts `Tab.arm` puts in a page, made once for each source and kept:
/// a page's next document usually gets exactly the ones its last one did,
/// and the same objects are what let `arm` see that and leave them be. Kept
/// by the line that asks for them, with the source alongside: hashing every
/// source to look it up cost as much as making the scripts again.
@MainActor
final class PageScriptCache {
    private struct Place: Hashable {
        let file: UInt
        let line: UInt
        let start: Bool
        let mainFrameOnly: Bool
        let world: ObjectIdentifier
    }
    private var made: [Place: (source: String, script: WKUserScript)] = [:]

    func script(_ source: String, _ time: WKUserScriptInjectionTime, mainFrameOnly: Bool, in world: WKContentWorld,
                file: StaticString = #fileID, line: UInt = #line) -> WKUserScript {
        let place = Place(file: UInt(bitPattern: file.utf8Start), line: line, start: time == .atDocumentStart,
                          mainFrameOnly: mainFrameOnly, world: ObjectIdentifier(world))
        if let kept = made[place], kept.source == source { return kept.script }
        let script = WKUserScript(source: source, injectionTime: time, forMainFrameOnly: mainFrameOnly, in: world)
        made[place] = (source, script)
        return script
    }
}
