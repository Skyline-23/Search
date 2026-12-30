import AppKit

/// The single-key page shortcuts listed in Settings when Single-key navigation is on.
@MainActor
enum ModernKeys {
    struct Binding: Sendable {
        let keys: [String]
        let title: String
        let action: ShortcutAction

        init(_ keys: [String], _ title: String, _ action: ShortcutAction) {
            self.keys = keys
            self.title = title
            self.action = action
        }

        @MainActor func run(_ browser: Browser) { action.run(browser) }
    }

    static let bindings: [Binding] = [
        Binding(["J"], "Next tab", .nextTab),
        Binding(["K"], "Previous tab", .previousTab),
        Binding(["D"], "Close tab", .closeTab),
        Binding(["V"], "Enter or leave Split View", .splitView),
        Binding(["/", "Space"], "Open search in a new tab", .newTab),
    ]

    private static let byKey = Dictionary(uniqueKeysWithValues: bindings.flatMap { binding in
        binding.keys.map { ($0.lowercased(), binding) }
    })

    static func binding(for event: NSEvent, in browser: Browser) -> Binding? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.isEmpty, let character = event.characters else { return nil }
        let key = character == " " ? "space" : character
        return binding(for: key, in: browser)
    }

    enum Mode: Equatable {
        case off, browsing(split: Bool)

        @MainActor init(_ browser: Browser) {
            self = .browsing(split: browser.prefs.splitView && browser.active?.bench != true)
        }

        func allows(_ key: String) -> Bool {
            switch self {
            case .off: return false
            case let .browsing(split):
                return key == "v" ? split : true
            }
        }

        @MainActor var keys: [String] { ModernKeys.byKey.keys.filter(allows) }
    }

    static func binding(for key: String, in browser: Browser) -> Binding? {
        guard let binding = byKey[key], Mode(browser).allows(key) else { return nil }
        return binding
    }

    static func availableKeys(in browser: Browser) -> Set<String> {
        Set(Mode(browser).keys)
    }

    static func browser(for page: PageView) -> Browser? {
        guard let window = page.window, NSApp.keyWindow == nil || NSApp.keyWindow === window,
              window.firstResponder === page, window.sheetParent == nil,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              let browser = page.browser, !browser.shortcuts.recording,
              !browser.isPopup, browser.prefs.singleKeyNavigation,
              browser.allowsTabSwitcher, !browser.tabSwitcher.active, !browser.fieldShowing,
              !browser.finding, !browser.snapping, !browser.newsShowing, !browser.iphoneAsking,
              browser.assisting == nil, let tab = browser.active, tab.built === page, !tab.immersed,
              page.surface.input.pointer.page !== page, page.fullscreenState == .notInFullscreen else { return nil }
        return browser
    }

    // Registered on window in the bubble phase at document end so the page's own
    // key handlers run first; anything a page calls preventDefault() or
    // stopPropagation() on belongs to the page. Frame events stay inside their
    // own document. A closed shadow tree retargets to its host; :focus-within
    // also covers a closed shadow rooted on the body itself.
    static let pageScript = """
    window.addEventListener('keydown', e => {
      const state = globalThis.__searchModernKeys;
      if (!state?.keys.size || !e.isTrusted || e.isComposing || e.defaultPrevented || e.metaKey ||
          e.ctrlKey || e.shiftKey || e.altKey || e.getModifierState('CapsLock')) return;
      const key = e.key === ' ' ? 'space' : e.key;
      if (!state.keys.has(key)) return;
      const body = document.body, root = document.documentElement;
      const background = node => node === body || node === root;
      if (!body || !background(e.composedPath()[0]) || !background(document.activeElement) ||
          document.designMode === 'on' || body.isContentEditable || root.matches(':focus-within') ||
          body.hasAttribute('aria-activedescendant') || body.getAttribute('role') === 'textbox') return;
      if (key === 'space') {
        e.preventDefault();
        if (!e.repeat) window.webkit.messageHandlers.officeForms.postMessage({kind: 'navigationKey', key, revision: state.revision});
        return;
      }
      setTimeout(() => {
        if (e.defaultPrevented || e.repeat || globalThis.__searchModernKeys?.revision !== state.revision) return;
        window.webkit.messageHandlers.officeForms.postMessage({kind: 'navigationKey', key, revision: state.revision});
      }, 0);
    }, false);
    """
}
