import WebKit

@MainActor
enum PagePrinting {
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
    static func job(for web: WKWebView, frame: AnyObject? = nil) -> NSPrintOperation {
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
