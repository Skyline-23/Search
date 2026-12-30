import AppKit
import WebKit
import UniformTypeIdentifiers

extension Browser {
    /// File › Export as PDF…. Unlike Print, this keeps the page's screen
    /// layout and takes its whole current length. WebKit splits only a page
    /// taller than a PDF page can be (200 inches).
    func exportPDF(_ tab: Tab? = nil) {
        if tab == nil, toLittle("file.exportPDF") { return }
        askWhereToSave(tab ?? active, as: .pdf, ending: "pdf") { [weak self] tab, file in
            self?.exportPDF(tab, to: file)
        }
    }

    /// File › Save Page As…: the page with its pictures and styles in one
    /// web archive, as Safari's Save As makes it. It opens again in Search
    /// or Safari, offline too.
    func savePage(_ tab: Tab? = nil) {
        if tab == nil, toLittle("file.savePage") { return }
        askWhereToSave(tab ?? active, as: .webArchive, ending: "webarchive") { [weak self] tab, file in
            self?.savePage(tab, to: file)
        }
    }

    /// File › Open File…, as Safari's: a page, a PDF, a picture or a text
    /// file on this Mac, each in a tab of its own, as if its file:// address
    /// had been typed (idea 755). No SVG: a file: page is not given one
    /// (see Open With).
    func openFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = Browser.openableFiles
        let take: (NSApplication.ModalResponse) -> Void = { [weak self] answer in
            guard answer == .OK, let self else { return }
            for url in panel.urls { open(url, foreground: true) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: take) } else { take(panel.runModal()) }
    }

    /// What Open File… offers.
    static let openableFiles: [UTType] =
        [.html, .webArchive, .pdf, .png, .jpeg, .gif, .webP, .heic, .tiff, .bmp, .plainText]
        + [UTType("public.xhtml")].compactMap { $0 }

    /// The save panel for a page, named after its title (or its site), in
    /// Downloads.
    private func askWhereToSave(_ tab: Tab?, as type: UTType, ending: String, then save: @escaping (Tab, URL) -> Void) {
        guard let tab, tab.isWeb, let window = tab.web.window ?? self.window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        let title = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = (title.isEmpty ? tab.pageAddress?.host() ?? "Page" : title)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = stem.lowercased().hasSuffix(".\(ending)") ? stem : stem + ".\(ending)"
        panel.directoryURL = downloadsFolder
        panel.beginSheetModal(for: window) { answer in
            guard answer == .OK, let file = panel.url else { return }
            save(tab, file)
        }
    }

    /// Keep the tab the save panel was opened for, even if another is active
    /// when it finishes. The bench passes the current tab without a panel.
    func exportPDF(_ tab: Tab, to file: URL, finished: ((Bool) -> Void)? = nil) {
        guard tab.isWeb else {
            finished?(false)
            return
        }
        // A PDF open in the tab is saved as itself, every page of it: drawn
        // again, WebKit's viewer gave only the part on screen.
        if tab.showsPDF {
            Browser.displayedPDF(in: tab) { [weak self] data in
                guard let self else { finished?(false); return }
                if let data {
                    keep(.success(data), at: file, failed: "Couldn't export page", finished: finished)
                } else {
                    drawPDF(tab, to: file, finished: finished)
                }
            }
            return
        }
        drawPDF(tab, to: file, finished: finished)
    }

    /// The page as WebKit draws it, for Export as PDF….
    private func drawPDF(_ tab: Tab, to file: URL, finished: ((Bool) -> Void)?) {
        // A page that scrolls inside a box gives the whole box, not what
        // was on screen of it (PDFUnclip, idea 1762).
        let web = tab.web
        PDFUnclip.unclip(web) { [weak self] unclipped in
            web.createPDF(configuration: WKPDFConfiguration()) { result in
                let done = {
                    guard let self else { finished?(false); return }
                    self.keep(result, at: file, failed: "Couldn't export page", finished: finished)
                }
                if unclipped { PDFUnclip.restore(web, then: done) } else { done() }
            }
        }
    }

    /// The bytes of the PDF a tab shows in WebKit's own viewer, as they
    /// came. WebKit hands them over outside its public framework, so it is
    /// asked first; nil for a web page or a WebKit without it.
    static func displayedPDF(in tab: Tab, then give: @escaping (Data?) -> Void) {
        let web = tab.web
        let ask = NSSelectorFromString("_getMainResourceDataWithCompletionHandler:")
        guard tab.showsPDF, web.responds(to: ask) else { return give(nil) }
        typealias Ask = @convention(c) (AnyObject, Selector, @escaping @convention(block) (NSData?, NSError?) -> Void) -> Void
        let call = unsafeBitCast(web.method(for: ask), to: Ask.self)
        call(web, ask) { data, _ in
            let bytes = data.map { $0 as Data }
            // Only what really is a PDF: its first bytes say so.
            let pdf = bytes.flatMap { $0.prefix(1024).range(of: Data("%PDF".utf8)) != nil ? $0 : nil }
            DispatchQueue.main.async { give(pdf) }
        }
    }

    /// What WebKit made of a page, written where it was asked for. Off the
    /// main thread: a long page's PDF runs to tens of megabytes, and a folder
    /// on a network or in iCloud can take its time.
    private func keep(_ result: Result<Data, Error>, at file: URL, failed: String, marked: Bool = false,
                      finished: ((Bool) -> Void)?) {
        guard case .success(let data) = result else {
            announce(failed)
            finished?(false)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let wrote = (try? data.write(to: file, options: .atomic)) != nil
            if wrote, marked { DownloadProvenance.mark(file) }
            DispatchQueue.main.async {
                if wrote { self?.announce("Saved \(file.lastPathComponent)", file: file) } else { self?.announce(failed) }
                finished?(wrote)
            }
        }
    }

    /// As exportPDF(_:to:finished:), for Save Page As….
    func savePage(_ tab: Tab, to file: URL, finished: ((Bool) -> Void)? = nil) {
        guard tab.isWeb else {
            finished?(false)
            return
        }
        tab.web.createWebArchiveData { [weak self] result in
            guard let self else { finished?(false); return }
            keep(result, at: file, failed: "Couldn't save page", marked: true, finished: finished)
        }
    }

    /// ⌘P. The system's print sheet, where a paginated PDF can also be saved.
    func printPage() {
        if toLittle("file.print") { return }
        guard let tab = active, tab.isWeb, let window = NSApp.keyWindow else { return }
        Browser.printing(tab.web).runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// The print job for a page, or for one frame of it when WebKit names
    /// one: a page's own print() in a frame prints that frame, as in Safari.
    /// The frame's printing is outside the public framework, so it is asked
    /// for first, and a WebKit without it prints the whole page.
    ///
    /// The job is left to WebKit as WebKit's own browser leaves it: a copy of
    /// the shared settings, nothing forced on it. WebKit lays the pages out,
    /// sizes its printing view and places each page itself; the fit-to-width
    /// pagination, left alignment and window-sized view this used to force
    /// on top of that were in reports of the left side cut off and Scale
    /// doing nothing (idea 1670), and the shared settings stay untouched.
    static func printing(_ web: WKWebView, frame: AnyObject? = nil) -> NSPrintOperation {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        let forFrame = NSSelectorFromString("_printOperationWithPrintInfo:forFrame:")
        let job: NSPrintOperation
        if let frame, web.responds(to: forFrame) {
            typealias Make = @convention(c) (AnyObject, Selector, NSPrintInfo, AnyObject) -> NSPrintOperation
            job = unsafeBitCast(web.method(for: forFrame), to: Make.self)(web, forFrame, info, frame)
        } else {
            job = web.printOperation(with: info)
        }
        return job
    }
}
