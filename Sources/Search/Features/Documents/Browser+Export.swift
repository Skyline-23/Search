import AppKit
import Combine
import WebKit
import UniformTypeIdentifiers

extension Browser {
    /// File › Export as PDF…. Unlike Print, this keeps the page's screen
    /// layout and takes its whole current length. WebKit splits only a page
    /// taller than a PDF page can be (200 inches).
    func exportPDF(_ tab: Tab? = nil) {
        if tab == nil, toLittle("file.exportPDF") { return }
        askWhereToSave(tab ?? active, as: .pdf)
    }

    /// File › Save Page As…: the page with its pictures and styles in one
    /// web archive, as Safari's Save As makes it. It opens again in Search
    /// or Safari, offline too.
    func savePage(_ tab: Tab? = nil) {
        if tab == nil, toLittle("file.savePage") { return }
        askWhereToSave(tab ?? active, as: .webArchive)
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
        pageReads.observe(PageFilePanel.open(panel, for: window)) { selection in
            selection.sink { [weak self] urls in
                for url in urls { self?.open(url, foreground: true) }
            }
        }
    }

    /// What Open File… offers.
    static let openableFiles: [UTType] =
        [.html, .webArchive, .pdf, .png, .jpeg, .gif, .webP, .heic, .tiff, .bmp, .plainText]
        + [UTType("public.xhtml")].compactMap { $0 }

    private func askWhereToSave(_ tab: Tab?, as format: PageExport.Format) {
        guard let tab, let request = PageExport(tab, as: format),
              let host = tab.web.window ?? window else { return }
        let file = PageFilePanel.save(request.name, type: format.type, in: downloadsFolder, for: host)
        pageReads.observe(file) { choice in
            choice.sink { [weak self] url in self?.save(request, to: url) }
        }
    }

    @discardableResult
    func exportPDF(_ tab: Tab, to file: URL) -> Future<Bool, Never> {
        save(PageExport(tab, as: .pdf), to: file)
    }

    @discardableResult
    func savePage(_ tab: Tab, to file: URL) -> Future<Bool, Never> {
        save(PageExport(tab, as: .webArchive), to: file)
    }

    /// One confirmed save, even when the bench disconnects or the user
    /// switches tabs. The request checks the originating document itself.
    @discardableResult
    private func save(_ request: PageExport?, to file: URL) -> Future<Bool, Never> {
        Future { [weak self] resolve in
            guard let request else { return resolve(.success(false)) }
            Task {
                let wrote = await request.write(to: file)
                if wrote {
                    self?.announce("Saved \(file.lastPathComponent)", file: file)
                } else {
                    self?.announce(request.failure)
                }
                resolve(.success(wrote))
            }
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
