import AppKit
import SwiftUI

/// Handles a single window's input without capturing its SwiftUI view.
/// WindowCommands resolves a fresh value for each delivery.
@MainActor
struct WindowKeys {
    let browser: Browser
    let mount: WindowMount
    private var window: NSWindow? { mount.window }

    /// A web view takes first responder and keeps most of the keyboard, so the
    /// shortcuts are caught before the event ever reaches it. The menu carries
    /// the same commands for anyone looking for them, and never sees these
    /// keystrokes because this runs first.
    func shortcut(_ event: NSEvent) -> NSEvent? {
        keyed(event)
        return take(event) ? nil : event
    }

    func receive(_ event: NSEvent) -> NSEvent? {
        if event.type != .keyDown, event.type != .flagsChanged {
            // A click in this window means a close is no longer the last
            // thing done (TabUndo). On the way down, so the
            // close a click on a tab's cross makes, on the way up, is.
            guard let window = ownWindow, event.window === window else { return event }
            browser.windows.undo.clear()
            // Where a download a click starts sets off from (DownloadFlight).
            if event.type != .otherMouseDown, let height = window.contentView?.bounds.height {
                let at = event.locationInWindow
                browser.transfers.lastPress = (CGPoint(x: at.x, y: height - at.y), CACurrentMediaTime())
            }
            // A click on the tab switcher, in this window only (see
            // Browser.clickTabSwitcher), turned into the top-left
            // coordinates SwiftUI's frames are in.
            guard event.type == .leftMouseDown, let height = window.contentView?.bounds.height
            else { return event }
            let at = event.locationInWindow
            return browser.clickTabSwitcher(at: CGPoint(x: at.x, y: height - at.y)) ? nil : event
        }
        guard event.type == .keyDown else {
            // ⌃ with the tab numbers on it (Settings › Spaces & Pins) is
            // also the switcher's: its cards are up, not the numbers.
            let held = browser.prefs.showsTabShortcuts && browser.windowTools.shortcuts.rules.holdsTabNumbers(event.modifierFlags)
                && !(browser.windowTools.shortcuts.rules.spacesOnCommand && browser.tabSwitcher.active)
            if browser.commandHeld != held { browser.commandHeld = held }
            // The spaces' key, for their buttons' numbers (idea 1451):
            // not while ⌃Tab's cards are up.
            let spacesHeld = browser.prefs.showsTabShortcuts && browser.showsSpaces
                && browser.windowTools.shortcuts.rules.holdsSpaceNumbers(event.modifierFlags) && !browser.tabSwitcher.active
            if browser.spaceKeysHeld != spacesHeld { browser.spaceKeysHeld = spacesHeld }
            // ⌃ let go of switches to the tab the switcher is on — or
            // whichever its key is held with (Settings › Shortcuts).
            if browser.tabSwitcher.active, !browser.windowTools.shortcuts.recentHeld(event.modifierFlags) {
                browser.commitTabSwitch()
            }
            // ⌘ let go of ends a ⌘K walk, wherever it stopped.
            if !event.modifierFlags.contains(.command) { browser.landSummon() }
            return event
        }
        keyed(event)
        // Escape while a page holds the pointer (a game, see PointerLock)
        // is the page's, which lets the pointer go on it, ahead of the
        // find bar, the field, or a full screen's Esc twice.
        if browser.pageServices.input.pointer.escape(event) { return event }
        if browser.pageServices.loading.packages.keyDown(event, in: browser) { return nil }
        // Escape on a page filling the screen is WebKit's, which leaves
        // on the first one, as Safari does. Its window isn't a browser's,
        // so the key came here first and put away what was left up in
        // the window behind the video, a find bar or the address field,
        // and only the second press reached the page.
        // A ⌃Tab switcher up behind it goes too, or letting ⌃ go would
        // switch tabs as the page comes back. With Esc twice asked for
        // (Settings › General), as in Arc, the first press only puts a
        // reminder up (see FullScreenEscape).
        if event.keyCode == 53, let page = pageFillingScreen(event) {
            if browser.tabSwitcher.active { browser.tabSwitcher.cancel() }
            if browser.prefs.escapeTwice, !browser.pageServices.input.escape.passes(event, to: page) { return nil }
            if page.usesInWindowFullScreen {
                // The accounts under a box of that page are drawn over it.
                if let taken = WindowKeys.accountKeys(event, in: browser) { return taken ? nil : event }
                if !event.isARepeat { InWindowFullScreen.leave(page) }
                return nil
            }
            return event
        }
        // ⌃Tab, ⌘T and ⌘1–⌘9 on a page filling the screen act on the
        // window behind it, as they did, and also end the page's full
        // screen as its own button does: the key says the video is being
        // left, and the tab they went to was there only after Esc (#1042).
        if let page = pageFillingScreen(event), movesTab(event) {
            if page.usesInWindowFullScreen { InWindowFullScreen.leave(page) }
            else { page.evaluateInSearch("if (document.fullscreenElement) document.exitFullscreen(); void 0") }
        }
        // A key typed while the field is on its way is the field's (holdKey),
        // Escape in a full-screen window included.
        if browser.holdKey(event) { return nil }
        // Escape in this window while it is itself in macOS full screen
        // (the green button, ⌃⌘F). Nothing in Search wanting it, it went
        // on through the page to AppKit, which takes the window out of
        // full screen on it: one press, whatever it was meant for. With
        // Esc twice asked for, Search's own Escape jobs still go first and
        // at one press — the find bar, the address field, a peek, a panel,
        // a rename, a new tab never sent anywhere, the ⌃Tab switcher —
        // and a press none of them wants is kept from the page and from
        // AppKit and counted instead (see FullScreenEscape): the first
        // puts the reminder up, a second within two seconds leaves. Held
        // down, its repeats are kept and count for nothing.
        // Without it, as in Safari: the press is the page's, to close
        // its own pop-up, and the window stays in full screen even when
        // the page has no use for it (idea 582). WebKit hands a key it
        // didn't use back through the app; that copy goes no further,
        // where AppKit would have taken the window out on it.
        if event.keyCode == 53, !browser.prefs.escapeTwice, let window, event.window === window,
           window.styleMask.contains(.fullScreen) {
            if browser.pageServices.input.escape.cameBack(event) { return nil }
            if take(event) { return nil }
            if let page = (window.firstResponder as? NSView).flatMap(FullScreenEscape.page(holding:)) {
                browser.pageServices.input.escape.handOver(event)
                page.keyDown(with: event)
                return nil
            }
            return event
        }
        if event.keyCode == 53, browser.prefs.escapeTwice, let window, event.window === window,
           window.styleMask.contains(.fullScreen) {
            if event.isARepeat { return nil }
            if take(event) { return nil }
            browser.pageServices.input.escape.press(event, leaving: window)
            return nil
        }
        return take(event) ? nil : event
    }

    /// Any key but ⌘Z itself means a close is no longer the last thing
    /// done, and ⌘Z no longer undoes it (TabUndo). Before anything
    /// acts on the key: ⌘W's own close is then the last.
    private func keyed(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags != .command || event.shortcutCharacters != "z" { browser.windows.undo.clear() }
    }

    /// This view's window while it is still its browser's: not one a trade
    /// (Browsers.rehost) gave the other browser before setUp has heard.
    var ownWindow: NSWindow? {
        guard let window, browser.window === window else { return nil }
        return window
    }

    /// The page a key goes to, if it fills the screen: one WebKit has in its
    /// own window, where the page's view takes the keys, or one whose page
    /// said it is going (Tab.immersed, which is how the bench fakes it).
    private func pageFillingScreen(_ event: NSEvent) -> PageView? {
        guard let page = event.window?.firstResponder as? PageView else { return nil }
        let fills = page.fullscreenState != .notInFullscreen
            || browser.windows.all.contains { $0.tabs.contains { $0.immersed && $0.built === page } }
        return fills ? page : nil
    }

    /// A key that goes to another tab or a new one: the switcher's, ⌘T,
    /// ⌘1 through ⌘9 (⌃1–⌃9 while ⌘1–⌘9 switch spaces).
    private func movesTab(_ event: NSEvent) -> Bool {
        if browser.windowTools.shortcuts.recentSwitch(event) != nil { return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if let number = Self.digits[event.keyCode], number != 0, flags == browser.windowTools.shortcuts.rules.tabNumberModifier { return true }
        return flags == .command && event.shortcutCharacters == "t"
    }

    /// Whether the keyboard is in WebKit's Web Inspector: its own web view,
    /// or a view inside it. WebKit names its classes WKInspector…, as
    /// Stage.isInspector reads them.
    static func inInspector(_ responder: NSResponder?) -> Bool {
        var view = responder as? NSView
        while let current = view {
            if String(describing: type(of: current)).hasPrefix("WKInspector") { return true }
            if current is PageView { return false }
            view = current.superview
        }
        return false
    }

    /// A key a page may want for itself — ⌘K in Slack, ⌘F in a Google Doc,
    /// ⌘S in an editor — goes to the page first, as it does in Chrome, and is
    /// Search's only if the page leaves it unused: WebKit then sends the same
    /// event back through the app, and it comes here a second time. Only
    /// while the page has the keyboard; in the address field or a panel,
    /// Search's keys are Search's. The keys that make and close tabs and step
    /// to the next or previous one stay Search's first, as Chrome keeps them
    /// its own; ⌘1–⌘9 and ⌘0 are the page's first, as in Chrome.
    /// ⌘R also stays Search's first so a sheet can't edit cells in place of
    /// reloading (#1667).
    ///
    /// ⌘K is always Search's, on every page: the way to any open page is
    /// the one key that must never be taken (Drice; #238). Slack, X, GitHub
    /// and ChatGPT use it themselves, and given it first they kept it.
    ///
    /// ⌘← and ⌘→ are Search's too while nothing is being typed: WebKit takes
    /// them to scroll the page sideways and never hands them back, so
    /// passing them on left them dead for going back and forward (#324).
    ///
    /// The Web Inspector, docked or in its own window, is a page of WebKit's
    /// and gets the same first turn while it has the keyboard: ⌘F there
    /// searches the DOM tree, as in Safari, not the page under it (#2519).
    private func pageFirst(_ event: NSEvent, key: String, shifted: Bool) -> Bool {
        let reserved = (key == "t") || (key == "w") || (key == "n" && shifted)
            || ((key == "[" || key == "]" || key == "{" || key == "}") && shifted)
            || (key == "z" && browser.veiling)
            || (key == "k" && !shifted)
            || (key == "r" && !shifted && !event.modifierFlags.contains(.option))
            || (!shifted && (event.keyCode == 123 || event.keyCode == 124) && !caretIn(event))
        guard !reserved, event.window?.firstResponder is PageView || WindowKeys.inInspector(event.window?.firstResponder)
        else { return false }
        return browser.windows.commands.offerToPage(event)
    }

    /// Whether the caret is in something editable: the address field or a
    /// panel's, or a text box on the page, the peek's while it is in front.
    /// The page's own word on typing misses a click straight into a frame
    /// and never reaches into another site's, such as an embedded comment
    /// box; the web view has an input context while the caret is in
    /// something editable, in any frame. Asked of the tab under the peek,
    /// ⌘← in the peek's text box took that tab back.
    private func caretIn(_ event: NSEvent) -> Bool {
        let page = (browser.peekInFront ? browser.peekTab : nil) ?? browser.active
        return event.window?.firstResponder is NSTextView || page?.typing == true
            || page?.built?.inputContext != nil
    }

    /// Sends a caret-moving arrow key straight to the focused text editor or
    /// web view so AppKit's menu bar never runs a command rebound to it.
    /// SwiftUI's menuNeedsUpdate restores a CommandMenu item's keyEquivalent
    /// right before performKeyEquivalent matches it, so merely clearing the
    /// menu item and letting the event pass through still triggered Back and
    /// Forward behind the floating New Tab field (#1734).
    static func deliverCaretKey(_ event: NSEvent) -> Bool {
        if let editor = event.window?.firstResponder as? NSTextView {
            editor.keyDown(with: event)
            return true
        }
        if let page = event.window?.firstResponder as? PageView {
            page.keyDown(with: event)
            return true
        }
        return false
    }

    /// Menu items wearing a caret key — ⌘ or ⌥ with an arrow — set aside for
    /// one press so the field can have it. Put back on the next turn, after
    /// this event has been delivered: restoring before then would let the
    /// menu run the command in the same breath.
    static func silenceCaretEquivalents() -> [(NSMenuItem, String, NSEvent.ModifierFlags)] {
        guard let main = NSApp.mainMenu else { return [] }
        let arrows = Set([
            NSLeftArrowFunctionKey, NSRightArrowFunctionKey, NSUpArrowFunctionKey, NSDownArrowFunctionKey,
        ].map { String(UnicodeScalar($0)!) })
        var stolen: [(NSMenuItem, String, NSEvent.ModifierFlags)] = []
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { walk(submenu) }
                let mask = item.keyEquivalentModifierMask
                let commandOnly = mask.contains(.command) && !mask.contains(.option) && !mask.contains(.control)
                let optionOnly = mask.contains(.option) && !mask.contains(.command) && !mask.contains(.control)
                guard arrows.contains(item.keyEquivalent), commandOnly || optionOnly else { continue }
                stolen.append((item, item.keyEquivalent, mask))
                item.keyEquivalent = ""
            }
        }
        walk(main)
        return stolen
    }

    static func restoreCaretEquivalents(_ stolen: [(NSMenuItem, String, NSEvent.ModifierFlags)]) {
        for (item, key, mask) in stolen {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = mask
        }
    }

    /// Whether the caret is in the window's address field: its field editor
    /// answers to the field, and the field to AddressField (Omnibox.swift).
    private static func inAddressField(_ window: NSWindow) -> Bool {
        guard let editor = window.firstResponder as? NSTextView else { return false }
        return (editor.delegate as? NSTextField)?.delegate is AddressField.Coordinator
    }

    private static func inTabAddressField(_ window: NSWindow) -> Bool {
        guard let editor = window.firstResponder as? NSTextView else { return false }
        return (editor.delegate as? NSTextField)?.delegate is TabAddressField.Coordinator
    }

    /// Whether the tab switcher can come up: in this window, with nothing
    /// over the page it would have to cover. The find bar isn't one: it sits
    /// in a corner, stays open, and looks again on the tab picked (#553).
    private func canSwitchTabs(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        // Settings, History and the rest are tabs, and ⌃Tab goes to and
        // from them like any other.
        return browser.allowsTabSwitcher
    }

    /// The keys of the top row, by where they sit rather than what they type.
    nonisolated static let digits: [UInt16: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 29: 0,
    ]

    /// Whether an input method has a word under way in the page.
    static func composes(_ page: PageView) -> Bool {
        (page as AnyObject as? NSTextInputClient)?.hasMarkedText() ?? false
    }

    /// The accounts hanging from the sign-in box the caret is in: ↓ and ↑
    /// move through them, as in Safari and Chrome, and Return takes the
    /// one lit, as a click would (⇧Return: one of your card's rows into
    /// the box alone). Until an arrow lights one, Return is the page's and
    /// sends its form, and ↑ moves the caret as it always did. Escape puts
    /// the list away and does nothing else, before anything else Escape is
    /// for; ↓ brings it back.
    /// A word still being composed (Japanese, Chinese, Korean input) keeps
    /// ↓, ↑, Return and Escape for its own candidates.
    /// True: the list took the key. False: the input method's, for the page
    /// as it is. Nil: not the list's.
    static func accountKeys(_ event: NSEvent, in browser: Browser,
                            composes: @MainActor (PageView) -> Bool = WindowKeys.composes) -> Bool? {
        guard event.type == .keyDown, let page = event.window?.firstResponder as? PageView else { return nil }
        if event.keyCode == 53 {
            // Held down, it is still the press that put the list away.
            if event.isARepeat, page.escapeKept { return true }
            page.escapeKept = false
        }
        // The page the list is on: not a peek over it, with its own keys.
        guard let list = browser.suggesting, browser.tabs.first(where: { $0.id == list.tab })?.built === page,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        else { return nil }
        let composing = composes(page)
        if event.keyCode == 53 {
            guard browser.suggestionShown != nil else { return nil }
            if composing { return false }
            browser.dropChoice()
            page.escapeKept = true
            return true
        }
        guard !composing else { return nil }
        let shifted = event.modifierFlags.contains(.shift)
        return switch event.keyCode {
        case 125 where !shifted: browser.moveChoice(by: 1) ? true : nil
        case 126 where !shifted: browser.moveChoice(by: -1) ? true : nil
        case 36, 76: browser.takeLitChoice(alone: shifted) ? true : nil
        default: nil
        }
    }

    private func take(_ event: NSEvent) -> Bool {
        // A question hanging from the window (Ask) answers its own keys. Esc
        // there is its Cancel: taken here, it closed the panel under it and
        // left the question up, with Return still on its first button.
        if event.window?.sheetParent != nil || NSApp.modalWindow != nil { return false }
        // A small window's keys are its own monitor's (LittleWindow.watchKeys),
        // there with or without a browser window. Taken here too, ⌘[ was
        // gone before the page had it.
        if LittleWindow.owning(event.window) != nil { return false }
        // Nor the address field raised from another app's (Launcher.swift),
        // or the panel asking which space a link opens in.
        if event.window is LauncherPanel { return false }
        // A popup window: ⌘W closes it, not a tab of the
        // window menus act on. New tabs return to its browser; Escape
        // dismisses its permission question.
        if let popup = browser.windows.browser(for: event.window), popup.isPopup {
            if popup.websitePopup, let combo = KeyCombo(event: event) {
                if combo == browser.windowTools.shortcuts.key(for: "file.newTab") { popup.newTabByHand(); return true }
                if combo == browser.windowTools.shortcuts.key(for: "file.newPrivateTab") { popup.newShyTab(); return true }
            }
            if let taken = WindowKeys.accountKeys(event, in: popup) { return taken }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53, flags.isEmpty, popup.asking != nil {
                popup.cancelCapture()  // the screen's question too
                return true
            }
            guard event.shortcutCharacters == "w", flags == .command else { return false }
            popup.window?.performClose(nil)
            return true
        }
        // A key being typed into Settings › Shortcuts is for the box.
        guard !browser.windowTools.shortcuts.recording else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.shortcutCharacters
        // The Mission Control over the peeks is in front: Escape puts it away
        // and leaves the peek where it was, and a key typed with nothing held
        // doesn't reach the page behind it.
        if browser.peekMission {
            if event.keyCode == 53 {
                browser.closePeekMission()
                return true
            }
            if flags.intersection([.command, .option, .control]).isEmpty { return true }
        }
        if let tab = browser.active, tab.markdown != nil, !browser.peekInFront,
           key == "s", flags == .command || flags == [.command, .shift] {
            if !event.isARepeat { tab.saveMarkdown(as: flags.contains(.shift)) }
            return true
        }
        if key == "z", let source = browser.active?.markdownEditor?.scroll.documentView,
           source === event.window?.firstResponder { return false }
        // ⌃Tab, or the key Settings › Shortcuts gave the switcher instead,
        // and whether ⇧ sends it back.
        let recent = browser.windowTools.shortcuts.recentSwitch(event)

        // While the tab switcher is up, ⌃ and the arrows move through it and
        // ⌃Tab goes on below; any other key puts it away, and Escape does
        // nothing else. ⌃ is whatever the switcher's key is held with.
        if browser.tabSwitcher.active, recent == nil {
            if browser.windowTools.shortcuts.recentOnly(flags) {
                let direction: TabSwitcher.Direction? = switch event.keyCode {
                case 123: .left
                case 124: .right
                case 125: .down
                case 126: .up
                default: nil
                }
                if let direction {
                    browser.tabSwitcher.move(direction)
                    return true
                }
            }
            // ⌃W, ⌃R, ⌃M, ⌃O, when Settings › Tabs has them on: the card
            // picked, closed, reloaded, muted or kept, and the switcher stays up.
            if browser.prefs.switcherKeys, let action = TabSwitcher.Action(event), let id = browser.tabSwitcher.selectedID {
                if !event.isARepeat { browser.act(action, onCard: id, in: browser.tabSwitcher) }
                return true
            }
            browser.tabSwitcher.cancel()
            if event.keyCode == 53 { return true }
        }

        if let taken = WindowKeys.accountKeys(event, in: browser) { return taken }

        // Escape puts the page back. On a blank tab there is no page to put
        // back, so it belongs to whatever else wants it.
        if event.keyCode == 53 {
            if browser.editingTab != nil {
                browser.cancelTabEdit()
                return true
            }
            if browser.peekInFront {
                // The field raised over the peek is above it: Escape puts
                // the list's pick away first, then the field, and only then
                // the peek, one step at a time.
                if browser.fieldOverPeek {
                    if browser.picked != nil {
                        browser.picked = nil
                        return true
                    }
                    browser.dismiss()
                    return true
                }
                // So is the find bar, over the page it looks in.
                if browser.finding, !browser.peekMission {
                    browser.closeFind()
                    return true
                }
                browser.dismissPeek()
                return true
            }
            if browser.makingSpace {
                browser.cancelSpaceCreation()
                withAnimation(browser.prefs.motion.glide) { browser.makingSpace = false }
                return true
            }
            // The same panels in the same order as ⌘W (Browser.closeFront).
            if browser.closePanel() { return true }
            if let page = event.window?.firstResponder as? PageView,
               page.handleMessageCodeEscape(event) {
                browser.dropChoice()
                return true
            }
            if browser.suggestionShown != nil {
                browser.dropChoice()
                return true
            }
            if browser.assisting != nil {
                browser.closeAssistant()
                return true
            }
            if browser.veiling {
                browser.toggleHiding()
                return true
            }
            if browser.snapping {
                browser.stopSnapping()
                return true
            }
            if browser.reviewing {
                browser.reviewing = false
                return true
            }
            if browser.styling != nil {
                browser.styling = nil
                return true
            }
            if browser.finding {
                browser.closeFind()
                return true
            }
            // The empty menu's default blank row shouldn't cost an extra Escape.
            if browser.picked != nil, !browser.blankTabPickedByDefault {
                browser.picked = nil
                return true
            }
            if browser.dismissFloatingSidebar() { return true }
            // Something typed into a new tab: Escape clears it first, the
            // tab staying where it is, as in Arc and Safari; the next Escape
            // finds the tab unused and takes it away (below). Before, a typed
            // word left Escape with nothing to do on a new tab.
            if let blank = browser.active, blank.isBlank, browser.editingTab == nil,
               !browser.typed.isEmpty || browser.siteChip != nil {
                browser.siteChip = nil
                browser.picked = nil
                browser.typed = ""
                blank.draft = ""
                return true
            }
            // A site chip or its inline editor holds focus: let SwiftUI
            // handle Escape first (closing the editor or returning focus to
            // the field) before closing a blank tab or dismissing ⌘T's field.
            if browser.tilesHaveFocus { return false }
            // A new tab never sent anywhere is itself what is open: Escape
            // takes it away, back to the tab you were on, which is the one
            // touched last. Chosen before closing, so close() doesn't wake a
            // neighbour on the way. Anything typed keeps it; so does being
            // the last tab open, where closing it would close the window or
            // open a pin you put down (#2141).
            if let blank = browser.active, blank.isBlank, browser.typed.isEmpty,
               let back = Browser.escapeBack(from: blank, among: browser.tabs) {
                browser.select(back)
                browser.close(blank)
                return true
            }
            guard browser.editing, browser.active?.isBlank == false else { return browser.escapeStops() }
            browser.dismiss()
            return true
        }

        // Keep split focus ahead of WebKit's arrow-key handling. Its panes
        // remain native first responders, so the menu shortcut alone would
        // never see ⌃⌘→ on a page.
        if browser.prefs.splitView, browser.activeSplit != nil, let combo = KeyCombo(event: event),
           !(combo.movesCaret && caretIn(event)) {
            let store = browser.windowTools.shortcuts
            if combo == store.key(for: "tabs.focusLeftPane") { browser.focusPane(onLeft: true); return true }
            if combo == store.key(for: "tabs.focusRightPane") { browser.focusPane(onLeft: false); return true }
            if combo == store.key(for: "tabs.focusOtherPane") { browser.focusOtherPane(); return true }
        }

        // ⌘Return keeps a peek, as its other button does: Return or the
        // keypad's Enter, by the key rather than what it types, whatever Caps
        // Lock says. Not while typing in the peeked page — a comment box or
        // a mail there sends with the same keys — by the page's word or by
        // the caret being in something editable, in any frame.
        // ⌥⌘Return, with Split View on, keeps it beside the page instead.
        if event.keyCode == 36 || event.keyCode == 76,
           flags.intersection([.command, .shift, .option, .control]) == .command
            || (browser.prefs.splitView && flags.intersection([.command, .shift, .option, .control]) == [.command, .option]),
           browser.peekInFront, !browser.peekMission, let peek = browser.peekTab, !peek.typing, peek.built?.inputContext == nil {
            browser.keepPeek(beside: flags.contains(.option))
            return true
        }
        if key == "o", flags.intersection([.command, .shift, .option, .control]) == .command,
           browser.peekInFront, !browser.peekMission {
            browser.keepPeek()
            return true
        }

        // Tab is the page's: it moves between a form's fields and a page's
        // links, as in every browser. It used to walk the row of tabs, which
        // took it from anyone filling in a form. ⌃Tab walks the row and comes
        // round to the first again, ⌃⇧Tab the other way — the keys every
        // other browser uses for that.
        //
        // ⌃Tab brings up the switcher instead, most recently used first —
        // whenever there is nothing over the page it would have to cover;
        // otherwise it walks the row as before.
        //
        // While an address is being typed, the list under the field is what
        // there is to move through, and Return takes whatever the walk landed on.
        //
        // The switcher's key can be another (Settings › Shortcuts, as in
        // Arc); ⌃Tab is then whatever command has it, or the page's.
        if let backwards = recent {
            if canSwitchTabs(event) {
                // A key held down doesn't race through them.
                if !event.isARepeat { browser.switchTabs(backwards: backwards) }
                return true
            }
            browser.step(backwards ? -1 : 1)
            return true
        }
        if event.keyCode == 48, !flags.contains(.command), !flags.contains(.option), !flags.contains(.control) {
            if browser.editingTab != nil { return true }
            // A site chip or its inline editor holds focus: let SwiftUI/AppKit
            // move focus within it rather than walking the suggestions list.
            if browser.tilesHaveFocus { return false }
            // "red" then Tab: Reddit, in the field (SiteSearch.swift).
            if browser.fieldShowing, !flags.contains(.shift), browser.lockSiteOffer() { return true }
            // Tab/⇧Tab walk recent places and continue seamlessly into the
            // site chips at the bottom (and wrap from the empty field on ⇧Tab).
            if browser.fieldShowing, HomeTiles.showing(browser), HomeTiles.count(browser) > 0 {
                let shift = flags.contains(.shift)
                if !shift, browser.offers.isEmpty || browser.picked == browser.offers.count - 1 {
                    return false
                }
                if shift, browser.picked == nil || browser.blankTabPickedByDefault {
                    return false
                }
            }
            if browser.fieldShowing, !browser.offers.isEmpty {
                browser.walk(flags.contains(.shift) ? -1 : 1)
                return true
            }
            return false
        }

        // Shift-Return in the address field, with an engine chosen for it in
        // Settings › Browsing: the words go there instead of to the default
        // engine. With none chosen it isn't taken, and Return has it as
        // before. Only this window's own address field, as ⌘Return below.
        if event.keyCode == 36 || event.keyCode == 76,
           flags.intersection([.command, .shift, .option, .control]) == .shift,
           browser.prefs.shiftEngine != nil, browser.fieldShowing, browser.editingTab == nil,
           let window, event.window === window, WindowKeys.inAddressField(window) {
            return browser.submitToShiftEngine()
        }

        // ⌃1–⌃9 pick a tab while ⌘1–⌘9 switch spaces (Settings › Spaces &
        // Pins), as in Arc: by the key, as ⌘1–⌘9 below, and before any
        // command a ⌃ digit was given while it was free.
        if browser.windowTools.shortcuts.rules.spacesOnCommand, flags.intersection([.command, .shift, .option, .control]) == .control,
           let number = WindowKeys.digits[event.keyCode], number != 0 {
            browser.select(index: number == 9 ? browser.tabShortcutTargets.count - 1 : number - 1)
            return true
        }

        // Space keys have no menu; other commands arrive here when rebound.
        // A key taken off a command goes back to the page.
        if browser.windowTools.shortcuts.anyChanged || browser.prefs.usesSpaces, let combo = KeyCombo(event: event) {
            if let command = browser.windowTools.shortcuts.customCommand(on: combo) {
                if command.section == .spaces, !browser.showsSpaces { return false }
                if command.section == .profiles, !browser.profileStores.profiles.several { return false }
                if Command.split.contains(command.id), !browser.prefs.splitView { return false }
                if Command.ai.contains(command.id), !browser.prefs.ai { return false }
                if Command.dusk.contains(command.id), !browser.prefs.darkensPages { return false }
                if Command.archive.contains(command.id), browser.prefs.tabLife == .never { return false }
                if Command.capture.contains(command.id), !browser.prefs.capturesPages { return false }
                if Command.styles.contains(command.id), !browser.prefs.sitesStyles { return false }
                if command.id == Command.floatingSidebar, !browser.canToggleFloatingSidebar { return false }
                // An arrow the text system uses moves the caret, whichever
                // command wears it — Back on ⌘←, or anything else on ⌘↑ or
                // ⌥→. Handed straight to the focused editor or page here so
                // the menu bar never sees it (#1734); only fall back to
                // silencing menu items for other responders. A letter shortcut
                // is not one of these and still runs.
                if combo.movesCaret, caretIn(event) {
                    if WindowKeys.deliverCaretKey(event) { return true }
                    let stolen = WindowKeys.silenceCaretEquivalents()
                    if !stolen.isEmpty {
                        DispatchQueue.main.async { [stolen] in WindowKeys.restoreCaretEquivalents(stolen) }
                    }
                    return false
                }
                if event.isARepeat, [Command.downloadsPanel, Command.floatingSidebar, Command.extensions].contains(command.id) { return true }
                if event.isARepeat, command.id == SiteDataReload.command { return true }
                if event.isARepeat, command.id == "tabs.backHistory" || command.id == "tabs.forwardHistory" { return true }
                command.run(browser)
                return true
            }
            if browser.windowTools.shortcuts.isFreed(combo) { return false }
        }

        // A shortcut an extension registered — ⌥⇧D, ⌃⇧Y — before ours, since
        // none of ours use those. Never one of ours, nor one of the Mac's:
        // those an extension doesn't get (see ShortcutStore.adopt).
        if #available(macOS 15.4, *), !flags.intersection([.command, .option, .control]).isEmpty,
           KeyCombo(event: event).map({ !browser.windowTools.shortcuts.keepsFromExtensions($0) }) ?? true,
           browser.extensionOwner.take(event) {
            return true
        }

        guard flags.contains(.command) else { return false }
        let shifted = flags.contains(.shift)

        if flags.contains(.option), !shifted, !flags.contains(.control),
           event.shortcutKey == "r" {
            if pageFirst(event, key: "r", shifted: false) { return false }
            browser.reload(fromOrigin: true)
            return true
        }

        // ⌥⇧⌘D, dark pages paused (see Dusk.swift), here rather than left to
        // the View menu: its line only exists while dark pages are on, and a
        // menu line that appears after launch doesn't take its key.
        if flags.contains(.option), shifted, !flags.contains(.control), browser.prefs.darkensPages,
           event.characters(byApplyingModifiers: [])?.lowercased() == "d" {
            browser.pauseDusk()
            return true
        }

        // Other shortcuts with ⌥ or ⌃ on top are somebody else's.
        guard !flags.contains(.option), !flags.contains(.control) else { return false }

        // ⌘Return in the address field: what is typed there in a new tab,
        // the one you are on left as it was, as in Safari; ⇧⌘Return goes to
        // it. Here rather than in the field's delegate, which ⌘Return doesn't
        // reliably reach. Only this window's own address field: ⌘Return in a
        // page, the peek, or another box (Settings, History's search) is
        // theirs as before.
        if event.keyCode == 36 || event.keyCode == 76, browser.fieldShowing,
           browser.editingTab == nil, let window, event.window === window,
           WindowKeys.inAddressField(window) {
            browser.submit(aside: true, front: shifted)
            return true
        }
        // The same in a tab's own address, typed into in the column or across
        // the top (#2142): not while renaming it.
        if event.keyCode == 36 || event.keyCode == 76, browser.editingTab != nil, !browser.renamingTab,
           let window, event.window === window, WindowKeys.inTabAddressField(window) {
            browser.commitTabEdit(aside: true, front: shifted)
            return true
        }

        // ⌘1 through ⌘9, and ⌘0, by the key rather than the character it
        // types. On AZERTY and many other layouts the top row types &, é, "…
        // unless shift is held, so matching the character left these
        // shortcuts dead there; the shortcut belongs to the key, as it does
        // in every other browser. The ninth is the last tab or folded group;
        // a folded group counts once, under its heading.
        //
        // The page has them first, as in Safari and Chrome: a drawing app
        // zooms to 100% on ⌘1 and fits the artwork on ⌘0 (Photoshop and
        // Adobe Express on the web), and given them after Search they did
        // nothing. A page that leaves the key unused hands it back, and the
        // tab or the zoom changes as before (pageFirst).
        if !shifted, let number = WindowKeys.digits[event.keyCode] {
            if pageFirst(event, key: String(number), shifted: false) { return false }
            if number == 0 {
                browser.resetZoom()
            } else if browser.windowTools.shortcuts.rules.spacesOnCommand {
                // The spaces' (above), unless one was taken off: the page's then.
                return false
            } else {
                browser.select(index: number == 9 ? browser.tabShortcutTargets.count - 1 : number - 1)
            }
            return true
        }

        // Keep the clearing controls reachable from a focused page editor.
        if shifted, event.keyCode == 51 {
            browser.clearBrowsingData()
            return true
        }

        // The page's turn first, for the keys it may want (Refs #147).
        if pageFirst(event, key: key, shifted: shifted) { return false }

        switch key {
        case "t" where !shifted:
            // Held down, the field stays as the press left it: its repeats
            // would put it away and raise it again, over and over.
            if !event.isARepeat { browser.launch() }
        case "t" where shifted:
            browser.reopen()
        case "c" where shifted:
            browser.copyAddress()
        case "d" where !shifted:
            browser.duplicate()
        // Dark pages, the site you're on (see Dusk.swift). Off, the key is
        // the page's.
        case "d" where shifted:
            guard browser.prefs.darkensPages else { return false }
            browser.toggleDusk()
        case "n" where shifted:
            browser.newShyTab()
        // Shown, or brought forward if open: never a second one, and never
        // closed by the key that opened it — ⌘W does that, as for any tab.
        case "y" where !shifted:
            browser.recalling = true
        case "j" where shifted:
            browser.showDownloads()
        case "v" where !shifted:
            // Edit's Paste asks AppKit for an action target. The event's
            // window already knows which field editor has the keyboard.
            guard let editor = event.window?.firstResponder as? NSTextView,
                  editor.isFieldEditor, editor.isEditable else { return false }
            return editor.tryToPerform(#selector(NSText.paste(_:)), with: nil)
        case "v" where shifted && flags.contains(.option):
            // ⌥⇧⌘V, Paste and Match Style as in Safari: never Paste and Go.
            Browser.pasteMatchingStyle()
        case "v" where shifted:
            // In a text field this key is paste without formatting — a Google
            // Doc, a form, the address field. It only means Paste and Go when
            // nothing is being typed. Passing the key on is not enough: WebKit
            // has no use for ⌘⇧V, hands it back, and the menu's Paste and Go
            // takes it. So the plain paste is done here, as Chrome does.
            // A web view has an input context only while the caret is in
            // something editable, in any frame — including frames the page's
            // own script can't look into, like the one a Google Doc types in.
            if browser.active?.typing == true || browser.active?.built?.inputContext != nil
                || browser.editing || event.window?.firstResponder is NSTextView {
                _ = event.window?.firstResponder?.tryToPerform(#selector(NSTextView.pasteAsPlainText(_:)), with: nil)
            } else {
                browser.pasteAndGo()
            }
        case "p" where !shifted:
            browser.printPage()
        case "f" where !shifted:
            browser.openFind()
        case "g":
            browser.look(forward: !shifted)
        case "m" where shifted:
            browser.pauseMedia()
        case "p" where shifted:
            browser.toggleFloat()
        case "k" where !shifted:
            // Held down, ⌘K walks the list a step at a time; letting go of ⌘
            // takes wherever it stopped. Pressed afresh, it puts it away.
            browser.searchTabsKey()
        case "s" where shifted:
            browser.toggleSidebar()
        case "s" where !shifted:
            // The column or the strip, folded away (see Fold.swift).
            browser.toggleFold()
        case "b" where shifted:
            browser.bookmarkCurrent()
        case "," where !shifted:
            browser.tuning = true
        case "h" where shifted:
            browser.toggleHiding()
        case "u" where shifted:
            browser.reviewing.toggle()
        case "z" where !shifted:
            // While pointing, the last thing hidden comes back.
            if browser.veiling {
                browser.undoHiding()
                return true
            }
            // With Settings › Tabs › ⌘Z reopens a closed tab on, the tab
            // just closed, as ⇧⌘T would bring it back, while closing it is
            // still the last thing done (TabUndo): anything typed
            // or clicked since, and ⌘Z is the page's as before. A caret in a
            // text box the tab landed on doesn't keep it: nothing has been
            // typed there to undo. Only once the page has left the key
            // unused (pageFirst): a document or a drawing keeps its own
            // undo. Not in a panel or another window.
            // The same for a move of tabs into a folder or a group, or out
            // of one, and for a split made from two tabs (TabUndo):
            // all of them back in one step.
            guard browser.prefs.undoReopensTab, let window, event.window === window else { return false }
            if browser.canUndoMove {
                browser.undoMove()
            } else if browser.canUndoClose {
                browser.undoClose()
            } else {
                return false
            }
        // ⌘+ arrives as "=" or "+" depending on the keyboard; both mean bigger.
        case "=", "+":
            browser.zoom(by: 1.1)
        case "-":
            browser.zoom(by: 1 / 1.1)
        case "0":
            browser.resetZoom()
        case "w" where !shifted:
            browser.closeFront()
        case "w" where shifted:
            browser.closeWindow()
        case "l" where !shifted:
            // Held down, the field stays up: its repeats would put it away
            // and raise it again, over and over.
            if !event.isARepeat { browser.edit() }
        case "r" where !shifted:
            browser.reload()
        case "r" where shifted:
            browser.toggleReader()
        case "[":
            shifted ? browser.step(-1) : browser.back()
        case "]":
            shifted ? browser.step(1) : browser.forward()
        default:
            // Moving or selecting text belongs to the editor, not the page's
            // history — in web forms and in the browser's own fields alike.
            guard !shifted, !caretIn(event) else { return false }
            // ⌘← and ⌘→, for hands that never learned the brackets.
            if event.keyCode == 123 { browser.back(); return true }
            if event.keyCode == 124 { browser.forward(); return true }
            return false
        }
        return true
    }
}
