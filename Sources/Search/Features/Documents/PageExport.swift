import Combine
import EventDelivery
import UniformTypeIdentifiers
import WebKit

/// A save panel is for one document in one view. Selecting another tab
/// doesn't change it. Replacing that document or view invalidates it.
@MainActor
struct PageExport {
    enum Format {
        case pdf, webArchive

        var type: UTType { self == .pdf ? .pdf : .webArchive }
        var suffix: String { self == .pdf ? ".pdf" : ".webarchive" }
    }

    private weak var tab: Tab?
    private weak var web: PageView?
    private let generation: UInt64
    private let format: Format
    let name: String

    init?(_ tab: Tab, as format: Format) {
        guard tab.isWeb else { return nil }
        self.tab = tab
        web = tab.web
        generation = tab.documentGeneration
        self.format = format
        let title = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = (title.isEmpty ? tab.pageAddress?.host() ?? "Page" : title)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        name = stem.lowercased().hasSuffix(format.suffix) ? stem : stem + format.suffix
    }

    var failure: String { format == .pdf ? "Couldn't export page" : "Couldn't save page" }

    private var current: Bool {
        guard let tab, let web else { return false }
        return tab.built === web && tab.documentGeneration == generation && tab.isWeb
    }

    func write(to file: URL) async -> Bool {
        guard current, let web else { return false }
        let bytes: Data?
        switch format {
        case .pdf:
            bytes = await pdf(in: web)
        case .webArchive:
            bytes = await Future<Data?, Never> { finish in
                web.createWebArchiveData { finish(.success(try? $0.get())) }
            }.presentedValue
        }
        guard current, let bytes else { return false }
        return await Self.write(bytes, to: file, downloaded: format == .webArchive)
    }

    /// A page scrolling in a box needs its full height only during the
    /// capture (#1762). Restore styles and position even on a failed draw.
    private func pdf(in web: WKWebView) async -> Data? {
        if tab?.showsPDF == true {
            if let original = await Self.displayedPDF(in: web).presentedValue { return original }
            guard current else { return nil }
        }
        let expanded = await PDFUnclip.expand(web)
        let data = current ? try? await web.pdf() : nil
        if expanded { await PDFUnclip.restore(web) }
        return data
    }

    /// WebKit's viewer draws only the visible part of an existing PDF.
    /// Prefer every byte of the original (#1865) where available.
    static func displayedPDF(in web: WKWebView) -> Future<Data?, Never> {
        Future { resolve in
            let ask = NSSelectorFromString("_getMainResourceDataWithCompletionHandler:")
            guard web.responds(to: ask) else { return resolve(.success(nil)) }
            typealias Ask = @convention(c) (AnyObject, Selector, @escaping @convention(block) (NSData?, NSError?) -> Void) -> Void
            let call = unsafeBitCast(web.method(for: ask), to: Ask.self)
            call(web, ask) { data, _ in
                let bytes = data.map { $0 as Data }
                let pdf = bytes.flatMap { $0.prefix(1024).range(of: Data("%PDF".utf8)) != nil ? $0 : nil }
                resolve(.success(pdf))
            }
        }
    }

    /// A long page can be tens of megabytes. Writing and
    /// quarantine metadata stay away from the main actor.
    private nonisolated static func write(_ bytes: Data, to file: URL, downloaded: Bool) async -> Bool {
        do {
            try bytes.write(to: file, options: .atomic)
            if downloaded { DownloadProvenance.mark(file) }
            return true
        } catch {
            return false
        }
    }
}
