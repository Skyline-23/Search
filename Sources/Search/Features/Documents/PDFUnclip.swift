import WebKit

// Export as PDF on a page whose content scrolls inside a box (idea 1762).
//
// createPDF takes the document's own length. A web app, a bank's statement
// or a mail reader keeps the document one window tall and scrolls a box
// inside it instead, so the PDF held what was on screen and stopped there.
// When the document doesn't scroll and a box in it does, that box and the
// boxes around it are let out to their full height for the moment WebKit
// draws the PDF, and put back as they were, scroll position included. A
// page that scrolls itself is exported as before, untouched.
//
// Run in Search's own world (Web.world): the page sees the styles change for
// that moment, never the script or what it keeps to put them back.

@MainActor
enum PDFUnclip {
    /// Lets the page's scrolling box out; true if there was one. What it
    /// changed is kept in the script's world for `restore`.
    static let unclip = """
    const root = document.scrollingElement || document.documentElement;
    if (!document.body || root.scrollHeight > innerHeight + 2) return false;
    let box = null, extra = 0;
    for (const el of document.body.querySelectorAll('*')) {
        if (el.clientHeight < innerHeight * 0.25) continue;
        const over = el.scrollHeight - el.clientHeight;
        if (over <= extra || over <= 2) continue;
        const y = getComputedStyle(el).overflowY;
        if (y !== 'auto' && y !== 'scroll' && y !== 'overlay') continue;
        box = el; extra = over;
    }
    if (!box) return false;
    const kept = [];
    for (let el = box; el; el = el.parentElement) {
        kept.push([el, el.getAttribute('style'), el.scrollTop]);
        const s = el.style;
        s.setProperty('overflow', 'visible', 'important');
        s.setProperty('height', 'auto', 'important');
        s.setProperty('max-height', 'none', 'important');
        const position = getComputedStyle(el).position;
        if (position === 'fixed' || position === 'absolute') s.setProperty('bottom', 'auto', 'important');
    }
    window.__searchPDFKept = kept;
    return true;
    """

    /// Puts back every style `unclip` changed, and the scroll positions.
    static let restore = """
    const kept = window.__searchPDFKept || [];
    delete window.__searchPDFKept;
    for (const [el, style] of kept) {
        if (style === null) el.removeAttribute('style'); else el.setAttribute('style', style);
    }
    for (const [el, , top] of kept) el.scrollTop = top;
    return kept.length;
    """

    static func expand(_ web: WKWebView) async -> Bool {
        let result = try? await web.callAsyncJavaScript(unclip, in: nil, contentWorld: Web.world)
        return result as? Bool ?? false
    }

    static func restore(_ web: WKWebView) async {
        _ = try? await web.callAsyncJavaScript(restore, in: nil, contentWorld: Web.world)
    }
}
