import AppKit
import Combine
import SwiftUI
import WebKit

extension Bench.Invocation {
    func homeTiles(in browser: Browser) {
        let answer = channel.send
        // A new tab's site tiles (HomeTiles.swift), through what the
        // tiles themselves call: list, add, edit, move, remove, open,
        // drawn. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "tiles only works on a --test run"]); return }
        let marks = browser.bookmarks
        func list() -> [[String: Any]] {
            marks.tiles.map { ["id": $0.id.uuidString, "name": $0.title, "label": HomeTiles.label($0), "url": $0.url ?? "",
                               "shown": $0.address.map(TileAddress.shown) ?? "",
                               "icon": browser.pageServices.display.icons.cached(for: $0.address) != nil] }
        }
        func tile() -> Bookmark? {
            if let at = request["at"] as? Int, marks.tiles.indices.contains(at) { return marks.tiles[at] }
            return (request["id"] as? String).flatMap(UUID.init).flatMap { id in marks.tiles.first { $0.id == id } }
        }
        var said: [String: Any] = [:]
        switch request["action"] as? String ?? "list" {
        case "add":
            if let tab = Bench.find(request, in: browser), request["page"] as? Bool == true {
                said["problem"] = browser.addTile(from: tab).map { "\($0)" } ?? ""
            } else {
                said["problem"] = browser.addTile(name: request["name"] as? String ?? "", typed: request["url"] as? String ?? "").map { "\($0)" } ?? ""
            }
        case "edit":
            guard let it = tile() else { answer(["error": "no such tile"]); return }
            said["problem"] = browser.editTile(it.id, name: request["name"] as? String ?? it.title,
                                               typed: request["url"] as? String ?? it.url ?? "").map { "\($0)" } ?? ""
        case "move":
            guard let it = tile(), let to = request["to"] as? Int else { answer(["error": "move needs a tile and to"]); return }
            if browser.tilesEditable { marks.moveTile(it.id, to: to) } else { said["problem"] = "notEditable" }
        case "remove":
            guard let it = tile() else { answer(["error": "no such tile"]); return }
            if browser.tilesEditable { marks.removeTile(it.id) } else { said["problem"] = "notEditable" }
        case "open":
            guard let it = tile(), let url = it.address else { answer(["error": "no such tile"]); return }
            browser.openBookmark(url)
        case "on", "off":
            browser.prefs.homeTiles = request["action"] as? String == "on"
        case "newtab":
            browser.newTab()
        case "private":
            browser.newShyTab()
        case "list", "drawn":
            break
        default:
            answer(["error": "tiles: list, add, edit, move, remove, open, on, off, newtab, private"]); return
        }
        said["tiles"] = list()
        said["showing"] = HomeTiles.showing(browser)
        said["editable"] = browser.tilesEditable
        said["count"] = HomeTiles.count(browser)
        said["height"] = Double(HomeGrid.height(browser))
        said["fetches"] = browser.pageServices.display.icons.fetchesForTiles
        said["offered"] = browser.active.map(browser.offersTile) ?? false
        said["blank"] = browser.active?.isBlank ?? false
        said["shy"] = browser.active?.shy ?? false
        said["folder"] = marks.homeFolder?.title ?? ""
        answer(said)
    }

    func openBookmark(in browser: Browser) {
        let answer = channel.send
        // A bookmark opened as the bar opens one. Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "openmark only works on a --test run"]); return }
        guard let text = request["url"] as? String, let url = URL(string: text) else { answer(["error": "openmark needs a url"]); return }
        browser.openBookmark(url)
        answer(["active": browser.active?.id.uuidString ?? ""])
    }

    func pinTab(in browser: Browser) {
        let answer = channel.send
        // Pin a tab, or unpin it with "off". Only on a SEARCH_PROBE run.
        guard Store.testing else { answer(["error": "pin only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        // "listed": pinned as a row, or an existing pin made a row
        // (true) or a square (false).
        // "at": let go there, as the column's drag lets go (PinDrop):
        // among the squares (or the rows, with "listed"), or with "off"
        // among the tabs in no group — or into "group".
        var taken: Bool?
        if let at = request["at"] as? Int {
            if request["off"] as? Bool == true {
                taken = browser.unpinDropped(tab, at: at, group: (request["group"] as? String).flatMap(UUID.init))
            } else {
                taken = browser.pinDropped(tab, listed: request["listed"] as? Bool ?? false, at: at)
            }
        }
        else if request["off"] as? Bool == true { browser.unpin(tab) }
        else if request["home"] as? Bool == true { browser.goHome(tab) }
        // "icon": a click on a pinned row's icon (PinIconHome), as the
        // icon's own tap does; "took" says whether it was armed.
        else if request["icon"] as? Bool == true { taken = PinIconHome.clicked(tab, in: browser) }
        // "rehome": Replace Pinned Page with Current URL, as the pin's
        // menu does.
        else if request["rehome"] as? Bool == true { browser.rehome(tab) }
        // "everywhere": Keep in Every Space (true) or Only in This Space
        // (false), as the pin's menu does.
        else if let everywhere = request["everywhere"] as? Bool, tab.pin != nil {
            if everywhere { browser.shareEverywhere(tab) } else { browser.keepHere(tab) }
        }
        else if let listed = request["listed"] as? Bool, tab.pin != nil { browser.setListed(tab, listed) }
        else { browser.pin(tab, listed: request["listed"] as? Bool ?? false) }
        answer(["pin": tab.pin ?? "", "listed": tab.listed, "everywhere": tab.everywhere, "pinned": browser.pinnedCount, "home": tab.home?.absoluteString ?? "",
                "address": tab.address?.absoluteString ?? "", "editingLetter": browser.editingPin == tab.id,
                "taken": taken.map { $0 as Any } ?? NSNull(),
                // A pinned row's icon while it takes the pin home
                // (PinIconHome): its centre, from the window's top left.
                "icon": browser.columnProbe?.homes.centre(of: tab.id).map { $0 as Any } ?? NSNull()])
    }

    func pinPreview(in browser: Browser) {
        let answer = channel.send
        // A pin's glance (PinPreview.swift) as it stands: why a card
        // would not show now, what it says is waiting, and with "picture"
        // the picture it would show — fetched as the card fetches it,
        // and the pin's sleep after. Test runs only.
        guard Store.testing else { answer(["error": "pinpreview only works on a --test run"]); return }
        guard let tab = Bench.find(request, in: browser) else { answer(Bench.missing(request)); return }
        if request["hover"] as? Bool == true { browser.popovers.pinPreview.hover(true, tab: tab, in: browser) }
        var out: [String: Any] = ["refusal": PinPreview.refusal(tab, in: browser) ?? "", "unread": PinPreview.glance(tab) ?? "",
                                  "title": tab.title, "asleep": tab.asleep, "built": tab.built != nil,
                                  "shown": browser.popovers.pinPreview.isShown, "on": browser.prefs.pinPreviews, "last": browser.popovers.pinPreview.last]
        guard request["picture"] as? Bool == true else { answer(out); return }
        channel.keep(tab.preview(width: PinPreviewCard.width).sink { image in
            out["picture"] = image.map { NSStringFromSize($0.size) } ?? ""
            out["asleepAfter"] = tab.asleep
            out["builtAfter"] = tab.built != nil
            answer(out)
        })
    }

    func place(in browser: Browser) {
        let answer = channel.send
        // A tab put at another place in the row, as a drag would.
        guard let id = request["id"] as? String, let to = request["to"] as? Int,
              let tab = browser.tabs.first(where: { Bench.short($0) == id && (Store.testing || $0.bench) && !$0.agent })
        else { answer(["error": "place needs a tab id and an index"]); return }
        browser.move(tab, to: to)
        answer(["at": browser.tabs.firstIndex { $0.id == tab.id } ?? -1])
    }

    func group(in browser: Browser) {
        let answer = channel.send
        // Tab groups, as their menus make and change them (TabGroups.swift):
        // a tab into a new group or an existing one, or out; a group
        // folded or opened. Test runs only: it rearranges your tabs.
        guard Store.testing else { answer(["error": "group only works on a --test run"]); return }
        let named = request["name"] as? String ?? ""
        let group = browser.tabGroups.first { $0.name == named || $0.id.uuidString.lowercased().hasPrefix(named.lowercased()) && !named.isEmpty }
        if let id = request["id"] as? String {
            guard let tab = browser.tabs.first(where: { Bench.short($0) == id }) else { answer(["error": "no tab “\(id)” — see tabs"]); return }
            if request["new"] as? Bool == true {
                let made = browser.addTabGroup(containing: tab)
                if !named.isEmpty { browser.renameTabGroup(made, to: named) }
                browser.editingGroupID = nil
            } else if request["out"] as? Bool == true {
                // Carried out of its group and let go in the row, as the
                // strip's drop does it: before "before", or at the end.
                let before = (request["before"] as? String).flatMap { id in browser.tabs.first { Bench.short($0) == id }?.id }
                browser.move(tab, outOfGroupBefore: before)
            } else if named == "none" {
                browser.move(tab, toGroup: nil)
            } else if let group {
                browser.move(tab, toGroup: group.id)
            } else {
                answer(["error": "no group “\(named)”"]); return
            }
        } else if let colour = request["colour"] as? Int {
            // Colour… from its menu: 0 is None.
            guard let group else { answer(["error": "no group “\(named)”"]); return }
            browser.setTabGroupColour(group.id, to: colour)
        } else if request["fold"] as? Bool == true {
            guard let group else { answer(["error": "no group “\(named)”"]); return }
            browser.toggleTabGroup(group.id)
        } else if request["newTab"] as? Bool == true {
            // New Tab in Group, from its heading's menu.
            guard let group else { answer(["error": "no group “\(named)”"]); return }
            browser.newTab(inGroup: group.id)
        } else if request["close"] as? Bool == true {
            guard let group else { answer(["error": "no group “\(named)”"]); return }
            browser.closeTabGroup(group.id)
        } else if let all = request["all"] as? String {
            // Fold All Groups / Unfold All Groups, from the View menu's
            // item or the space's menu ("via": "view" or "space"), or
            // straight; nothing is shown.
            let title = all == "fold" ? "Fold All Groups" : "Unfold All Groups"
            switch request["via"] as? String {
            case "view":
                guard let view = NSApp.mainMenu?.items.first(where: { $0.title == "View" })?.submenu else {
                    answer(["error": "no View menu"]); return
                }
                view.delegate?.menuNeedsUpdate?(view)
                view.update()
                guard let at = view.items.firstIndex(where: { $0.title == title }) else { answer(["error": "no “\(title)” in View"]); return }
                view.performActionForItem(at: at)
            case "space":
                let menu = SpaceMenu.menu(for: browser)
                guard let at = menu.items.firstIndex(where: { $0.title == title }) else { answer(["error": "no “\(title)” in the space's menu"]); return }
                menu.performActionForItem(at: at)
            default:
                browser.foldAllGroups(all == "fold")
            }
        }
        func items(_ menu: NSMenu?) -> [[String: Any]] {
            (menu?.items ?? []).filter { $0.title.hasSuffix("All Groups") }.map {
                ["title": $0.title, "enabled": $0.isEnabled, "key": $0.keyEquivalent,
                 "option": $0.keyEquivalentModifierMask.contains(.option),
                 "command": $0.keyEquivalentModifierMask.contains(.command)] as [String: Any]
            }
        }
        let view = NSApp.mainMenu?.items.first(where: { $0.title == "View" })?.submenu
        view?.delegate?.menuNeedsUpdate?(view!)
        view?.update()
        // ⌘[ and ⌘] as this keyboard types them, beside which the two sit.
        let tabsMenu = NSApp.mainMenu?.items.first(where: { $0.title == "Tabs" })?.submenu
        let brackets = ["Back", "Forward"].map { title in tabsMenu?.items.first { $0.title == title }?.keyEquivalent ?? "" }
        answer(["viewItems": items(view), "spaceItems": items(SpaceMenu.menu(for: browser)), "brackets": brackets,
                "launching": browser.launching, "active": browser.active.map(Bench.short) ?? "",
                "on": browser.prefs.usesTabGroups, "groups": browser.tabGroups.map { group in
            ["id": String(group.id.uuidString.prefix(8)).lowercased(), "name": group.name, "collapsed": group.collapsed,
             "colour": group.colour ?? 0, "tabs": browser.tabs(in: group.id).map(Bench.short)] as [String: Any]
        }])
    }

    func spreadGroups(in browser: Browser) {
        let answer = channel.send
        // A space's groups as its panel draws them (Browser.spreadGroups),
        // an empty one too, which no file holds until a tab is in it.
        // "space", the space's place from 1.
        guard let index = request["space"] as? Int, browser.spaces.indices.contains(index - 1) else {
            answer(["error": "spreadGroups needs a space number"]); return
        }
        answer(["groups": browser.spreadGroups(browser.spaces[index - 1].id).map {
            ["id": $0.id.uuidString, "name": $0.name, "collapsed": $0.collapsed] as [String: Any]
        }])
    }

    func moveToSpace(in browser: Browser) {
        let answer = channel.send
        // Move to Space from a tab's menu, to the Nth space. Test runs only.
        guard Store.testing else { answer(["error": "tospace only works on a --test run"]); return }
        // "group": a group by name, as its menu's Move Group to Space.
        // "pinFolder": a pinned-rows folder by name, as its menu's Move
        // Folder to Space.
        if let name = request["pinFolder"] as? String, let index = request["index"] as? Int,
           browser.spaces.indices.contains(index - 1) {
            guard let folder = browser.pinFolders.first(where: { $0.name == name }) else {
                answer(["error": "no folder “\(name)”"]); return
            }
            browser.move(pinFolder: folder.id, toSpace: browser.spaces[index - 1].id)
            answer(["space": browser.spaces[index - 1].name, "tabs": browser.tabs.map(Bench.short),
                    "folders": browser.pinFolders.map(\.name)])
            return
        }
        if let name = request["group"] as? String, let index = request["index"] as? Int,
           browser.spaces.indices.contains(index - 1) {
            guard let group = browser.tabGroups.first(where: { $0.name == name }) else {
                answer(["error": "no group “\(name)”"]); return
            }
            browser.move(group: group.id, toSpace: browser.spaces[index - 1].id)
            answer(["space": browser.spaces[index - 1].name, "tabs": browser.tabs.map(Bench.short),
                    "groups": browser.tabGroups.map(\.name)])
            return
        }
        guard let id = request["id"] as? String, let index = request["index"] as? Int,
              let tab = browser.tabs.first(where: { Bench.short($0) == id }),
              browser.spaces.indices.contains(index - 1)
        else { answer(["error": "tospace needs a tab id and a space number"]); return }
        browser.move(tab, toSpace: browser.spaces[index - 1].id)
        answer(["space": browser.spaces[index - 1].name, "tabs": browser.tabs.map(Bench.short)])
    }

    func strip(in browser: Browser) {
        let answer = channel.send
        // The row of tabs across the top, drawn off screen at a width,
        // with what the browser has now — for what the row looks like
        // without a window on anybody's screen.
        // "appearance": "light" or "dark" rather than the Mac's. With it
        // come where each group's band was drawn, piece by piece
        // (GroupBand): the heading or tab under it and the piece itself,
        // [minX, maxX] in the row, by group. And every title drawn: what
        // it says, how wide it was laid out, and what of it is left once
        // cut as SwiftUI cuts it ("visible"), by tab and line. And where
        // each tab of the run was laid out, [minX, maxX] ("items").
        guard let path = request["path"] as? String else { answer(["error": "strip needs a path"]); return }
        let width = request["width"] as? Double ?? 1100
        let drawing = TabStripDrawing()
        let host = NSHostingView(rootView: TabBar(browser: browser).frame(width: width, height: browser.prefs.stripHeight).background(Palette.ground)
            .environment(\.stripDrawing, drawing))
        host.frame = NSRect(x: 0, y: 0, width: width, height: Double(browser.prefs.stripHeight))
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        switch request["appearance"] as? String {
        case "dark": window.appearance = NSAppearance(named: .darkAqua)
        case "light": window.appearance = NSAppearance(named: .aqua)
        default: window.appearance = NSApp.effectiveAppearance
        }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        channel.keep(Just(()).delay(for: .milliseconds(300), scheduler: DispatchQueue.main).sink {
            defer { window.contentView = nil }
            guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
            host.cacheDisplay(in: host.bounds, to: picture)
            var bands: [String: [[String: Any]]] = [:]
            for (piece, drawn) in drawing.bands.sorted(by: { $0.value.band.minX < $1.value.band.minX }) {
                let id = String(drawn.group.uuidString.prefix(8)).lowercased()
                let name = piece == drawn.group ? "heading" : String(piece.uuidString.prefix(8)).lowercased()
                bands[id, default: []].append(["piece": name,
                                               "item": [Double(drawn.item.minX), Double(drawn.item.maxX)],
                                               "band": [Double(drawn.band.minX), Double(drawn.band.maxX)],
                                               "height": Double(drawn.band.height)])
            }
            let titles: [[String: Any]] = drawing.titles.sorted { $0.key < $1.key }.map { key, drawn in
                let parts = key.split(separator: "/")
                return ["tab": String(parts[0]), "line": String(parts.last ?? ""), "text": drawn.text,
                        "width": Double(drawn.width), "shown": drawn.shown,
                        "visible": Bench.cut(drawn.text, to: drawn.width, size: drawn.size,
                                            medium: drawn.medium, middle: drawn.middle)]
            }
            let items = Dictionary(drawing.items.map { id, rect in
                (String(id.uuidString.prefix(8)).lowercased(), [Double(rect.minX), Double(rect.maxX)])
            }, uniquingKeysWith: { first, _ in first })
            do {
                try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                answer(["saved": path, "bands": bands, "titles": titles, "items": items])
            } catch { answer(["error": error.localizedDescription]) }
        })
    }

    func fold(in browser: Browser) {
        let answer = channel.send
        // The strip or the column as it comes out over the page once
        // folded (see Fold.swift), drawn off screen over red: whatever of
        // the page would show through it shows red. `picture` can't say —
        // it lays the page's own picture over everything drawn above it.
        guard Store.testing else { answer(["error": "fold only works on a --test run"]); return }
        guard let path = request["path"] as? String else { answer(["error": "fold needs a path"]); return }
        guard browser.folded, browser.peeking else { answer(["error": "fold and peek first: ui folded on, ui peek on"]); return }
        let width = request["width"] as? Double ?? 1100
        let size = NSSize(width: width, height: browser.prefs.sidebar ? 500 : 120)
        let host = NSHostingView(rootView: ZStack(alignment: .topLeading) {
            Color.red
            Fold(browser: browser, prefs: browser.prefs)
        }.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSApp.effectiveAppearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
            host.cacheDisplay(in: host.bounds, to: picture)
            do {
                try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                answer(["saved": path])
            } catch { answer(["error": error.localizedDescription]) }
            window.contentView = nil
        }
    }

    func picked(in browser: Browser) {
        let answer = channel.send
        // Tabs picked in the column moved together (MovePicked.swift,
        // idea 1092): into a pin folder or a group by the tab menu
        // ("via": "menu") or by a drag of `id` let go there ("via":
        // "drag"), and ⌘Z's undo of it. Test runs only.
        guard Store.testing else { answer(["error": "picked only works on a --test run"]); return }
        func find(_ key: String) -> Tab? {
            guard let ref = (request[key] as? String)?.lowercased(), !ref.isEmpty else { return nil }
            return browser.tabs.first { $0.id.uuidString.lowercased().hasPrefix(ref) }
        }
        let named = request["name"] as? String ?? ""
        let drag = request["via"] as? String == "drag"
        switch request["action"] as? String ?? "state" {
        case "folder":
            let into: UUID?
            if named == "none" { into = nil }
            else if let folder = browser.pinFolders.first(where: { $0.name == named }) { into = folder.id }
            else { answer(["error": "no folder “\(named)”"]); return }
            if drag {
                guard let tab = find("id") else { answer(["error": "a drag needs id"]); return }
                browser.movePin(tab, to: PinTree.Place(folder: into, anchor: find("anchor")?.id,
                                                       after: request["after"] as? Bool ?? false))
            } else {
                browser.movePins(browser.pickedTabs, into: into)
            }
        case "newFolder":
            // New Folder with N Pins.
            let picked = browser.pickedTabs
            guard let first = picked.first else { answer(["error": "nothing picked"]); return }
            browser.undoableMove {
                if let made = browser.newPinFolder(named: named.isEmpty ? "New Folder" : named, holding: first, rename: false) {
                    browser.movePins(picked, into: made)
                }
            }
        case "group":
            if drag {
                guard let tab = find("id"), let group = browser.tabGroups.first(where: { $0.name == named }) else {
                    answer(["error": "a drag needs id and a group's name"]); return
                }
                browser.move(tab, toGroup: GroupDropTarget(group: group.id, member: find("member")?.id,
                                                           after: request["after"] as? Bool ?? false))
            } else if request["new"] as? Bool == true {
                guard let id = browser.addTabGroup(containing: browser.pickedTabs) else { answer(["error": "nothing picked"]); return }
                if !named.isEmpty { browser.renameTabGroup(id, to: named) }
                // "naming": left with its name ready to be typed, as the menu leaves it.
                if request["naming"] as? Bool != true { browser.editingGroupID = nil }
            } else if named == "none" {
                browser.move(browser.pickedTabs, toGroup: nil)
            } else if let group = browser.tabGroups.first(where: { $0.name == named }) {
                browser.move(browser.pickedTabs, toGroup: group.id)
            } else {
                answer(["error": "no group “\(named)”"]); return
            }
        case "undo":
            browser.undoMove()
        case "state":
            break
        default:
            answer(["error": "picked: state, folder, newFolder, group or undo"]); return
        }
        let folders = browser.pinFolders, groups = browser.tabGroups
        answer([
            "row": browser.tabs.map { Bench.short($0) },
            "folderOf": Dictionary(browser.tabs.filter { $0.pin != nil }.map {
                (Bench.short($0), $0.pinFolder.flatMap { id in folders.first { $0.id == id }?.name } ?? "")
            }, uniquingKeysWith: { a, _ in a }),
            "groupOf": Dictionary(browser.tabs.filter { $0.pin == nil }.map {
                (Bench.short($0), $0.groupID.flatMap { id in groups.first { $0.id == id }?.name } ?? "")
            }, uniquingKeysWith: { a, _ in a }),
            "groups": groups.map(\.name),
            "folders": folders.map(\.name),
            "selected": browser.pickedTabs.map { Bench.short($0) },
            "canUndo": browser.canUndoMove,
        ])
    }

    func pinFolder(in browser: Browser) {
        let answer = channel.send
        // Folders in pinned rows (PinFolders.swift), as the setting,
        // the menus and a drag make and change them, and the rows read
        // back as drawn. Test runs only: it rearranges your pins.
        guard let probe = browser.columnProbe else { answer(["error": "pinfolder only works on a --test run"]); return }
        let folders = browser.pinFolders
        func named(_ key: String) -> PinFolder? {
            guard let name = request[key] as? String, !name.isEmpty else { return nil }
            return folders.first { $0.name == name } ?? folders.first { $0.id.uuidString.lowercased().hasPrefix(name.lowercased()) }
        }
        func pinned(_ key: String) -> Tab? {
            guard let ref = (request[key] as? String)?.lowercased(), !ref.isEmpty else { return nil }
            return browser.tabs.first { $0.id.uuidString.lowercased().hasPrefix(ref) }
        }
        func state(_ extra: [String: Any] = [:]) -> [String: Any] {
            let now = browser.pinFolders
            let name = { (id: UUID?) -> Any in id.flatMap { id in now.first { $0.id == id }?.name } ?? NSNull() }
            var out: [String: Any] = [
                "setting": browser.prefs.pinFolders, "rows": browser.prefs.showsPinRows,
                "drawsFolders": browser.showsPinFolderRows,
                "folders": now.map { ["id": $0.id.uuidString, "name": $0.name, "parent": name($0.parent),
                                      "collapsed": $0.collapsed, "depth": PinTree.depth(of: $0.id, in: now),
                                      "feed": $0.feed?.absoluteString ?? NSNull(),
                                      "items": ($0.items ?? []).map { [$0.title, $0.link.absoluteString] },
                                      "failed": browser.windows.liveFolders.failed.contains($0.id)] as [String: Any] },
                // kind, depth, title, folded: what the column draws.
                "lines": browser.pinRowLines().map(\.described),
                // The rows in the order the row (and pins.json) keeps them.
                "order": browser.listedPins.map { [Bench.short($0), $0.name ?? $0.title, name($0.pinFolder)] },
                "saved": browser.windows.pins.defs(browser.spaceID).filter { $0.listed == true }.map { [$0.title, name($0.folder)] },
            ]
            for (key, value) in extra { out[key] = value }
            return out
        }
        switch request["action"] as? String ?? "state" {
        case "state":
            break
        case "on":
            // Pinned rows with it, which it means nothing without.
            browser.prefs.listsPins = true
            browser.prefs.pinFolders = true
            browser.pinsChanged(in: browser.spaceID)
        case "off":
            browser.prefs.pinFolders = false
        case "pin":
            // A tab pinned as a row, ready for a folder.
            guard let tab = pinned("id") else { answer(Bench.missing(request)); return }
            if tab.pin == nil { browser.pin(tab, listed: true) } else if !tab.listed { browser.setListed(tab, true) }
        case "new":
            // New Folder, holding a pin (its menu's) or inside a folder
            // (a folder's menu's New Folder Inside).
            let tab = pinned("id")
            if request["id"] != nil, tab == nil { answer(Bench.missing(request)); return }
            guard let made = browser.newPinFolder(named: request["name"] as? String ?? "New Folder",
                                                  in: named("in")?.id, holding: tab, rename: false)
            else { answer(["error": "no folder can be made there"]); return }
            answer(state(["made": made.uuidString])); return
        case "move":
            // Move to Folder, or with "anchor" where a drag lets it go.
            guard let tab = pinned("id") else { answer(Bench.missing(request)); return }
            let into: UUID?
            if request["folder"] as? String == "none" { into = nil }
            else if let folder = named("folder") { into = folder.id }
            else { answer(["error": "no folder “\(request["folder"] as? String ?? "")”"]); return }
            guard browser.takesFolder(tab) else { answer(["error": "only a pinned row of this space goes in a folder"]); return }
            browser.movePin(tab, into: into, anchor: pinned("anchor")?.id, after: request["after"] as? Bool ?? false)
        case "fold", "open":
            guard let folder = named("name") else { answer(["error": "no folder “\(request["name"] as? String ?? "")”"]); return }
            browser.setPinFolderFolded(folder.id, request["action"] as? String == "fold")
        case "peek":
            // A folded folder's peek (FolderPeek.swift): why it would not
            // open now and the pages it lists; "setting" turns its switch
            // first, and "open" clicks the row at that place.
            if let on = request["setting"] as? Bool { browser.prefs.pinFolderPeek = on }
            guard let folder = named("name") else { answer(["error": "no folder “\(request["name"] as? String ?? "")”"]); return }
            let pages = browser.folderPeek(folder.id)
            var out: [String: Any] = ["peekOn": browser.prefs.pinFolderPeek, "peek": pages.map(Bench.short),
                                      "refusal": browser.popovers.folderPeek.refusal(folder.id, in: browser) ?? ""]
            if let at = request["open"] as? Int {
                guard pages.indices.contains(at) else { answer(["error": "nothing at \(at) in that folder's peek"]); return }
                browser.popovers.folderPeek.open(pages[at], in: browser)
                out["front"] = browser.active.map(Bench.short) ?? NSNull()
            }
            answer(state(out)); return
        case "rename":
            guard let folder = named("name"), let to = request["to"] as? String else { answer(["error": "rename needs NAME TO"]); return }
            browser.renamePinFolder(folder.id, to: to)
        case "nest":
            guard let folder = named("name") else { answer(["error": "no folder “\(request["name"] as? String ?? "")”"]); return }
            let parent = request["parent"] as? String == "none" ? nil : named("parent")?.id
            guard request["parent"] as? String == "none" || parent != nil else { answer(["error": "no parent folder"]); return }
            guard PinTree.canMove(folder.id, into: parent, in: folders) else { answer(["error": "too deep, or inside itself"]); return }
            browser.movePinFolder(folder.id, into: parent)
        case "delete":
            guard let folder = named("name") else { answer(["error": "no folder “\(request["name"] as? String ?? "")”"]); return }
            browser.deletePinFolder(folder.id)
        case "live":
            // New Live Folder… with its address typed (LiveFolders.swift):
            // fetched, and the folder made from what it said.
            guard let url = Feed.address(request["url"] as? String ?? "") else { answer(["error": "live needs a url"]); return }
            let parent = named("in")?.id
            Task { @MainActor in
                switch await browser.windows.liveFolders.reader.load(url) {
                case .success(let read):
                    if let made = browser.newLiveFolder(read, in: parent) { answer(state(["made": made.uuidString])) }
                    else { answer(state(["error": "a private window keeps no folders"])) }
                case .failure(let problem): answer(state(["error": problem.said(url)]))
                }
            }
            return
        case "refresh":
            // Refresh in a live folder's menu; answered once it is back.
            guard let folder = named("name"), folder.isLive else { answer(["error": "no live folder “\(request["name"] as? String ?? "")”"]); return }
            let refreshed = browser.windows.liveFolders.refresh(folder.id, in: browser.spaceID)
            channel.keep(refreshed.firstSignal(within: 30).sink { answer(state()) })
            return
        case "openitem":
            // A live folder's post clicked: its page in a new tab.
            guard let folder = named("name"), let title = request["title"] as? String,
                  let item = folder.items?.first(where: { $0.title == title })
            else { answer(["error": "no post “\(request["title"] as? String ?? "")” in that folder"]); return }
            browser.openFeedItem(item)
            answer(state(["opened": item.link.absoluteString, "front": browser.active.map { ["pinned": $0.pin != nil] } ?? NSNull()]))
            return
        case "drawn":
            // The column drawn off screen, as `column` draws it, and the
            // lines it drew read back: kind, depth, title, folded.
            // "roomy": Settings › Appearance › Roomier tabs first.
            if let roomy = request["roomy"] as? Bool { browser.prefs.roomyTabs = roomy }
            let width = Double(browser.prefs.columnWidth)
            let host = NSHostingView(rootView: SideBar(browser: browser, prefs: browser.prefs).frame(width: width, height: 800))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 800)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            probe.drawnPinLines = []
            probe.drawnPinFrames = [:]
            host.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                host.layoutSubtreeIfNeeded()
                // Each line's kind, title and drawn height, in order.
                let heights = browser.pinRowLines().map { line -> [Any] in
                    let kind = line.described
                    return [kind[0], kind[2], probe.drawnPinFrames[line.id].map { Double($0.height) } ?? NSNull()]
                }
                answer(state(["drawn": probe.drawnPinLines, "heights": heights,
                              "row": Double(browser.prefs.sideRow), "roomy": browser.prefs.roomyTabs]))
                window.contentView = nil
            }
            return
        case "carry":
            // A folder carried by its heading and let go, as the column's
            // drag does it: the column drawn off screen, the place worked
            // out from where its lines were drawn (PinTree.folderPlace),
            // and the folder moved there. "over": a folder's name or a
            // pin's id; "part": "top" (its upper third) or "middle"; or
            // "at": "above" or "below" every line.
            guard let folder = named("name") else { answer(["error": "no folder “\(request["name"] as? String ?? "")”"]); return }
            let width = Double(browser.prefs.columnWidth)
            let host = NSHostingView(rootView: SideBar(browser: browser, prefs: browser.prefs).frame(width: width, height: 2000))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 2000)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            probe.drawnPinFrames = [:]
            host.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                host.layoutSubtreeIfNeeded()
                defer { window.contentView = nil }
                let lines = browser.pinRowLines()
                let measured = lines.compactMap { line -> (line: PinTree.Line, frame: CGRect)? in
                    guard let rect = probe.drawnPinFrames[line.id] else { return nil }
                    switch line {
                    case .folder(let folder, let depth): return (.folder(folder, depth: depth), rect)
                    case .pin(let tab, let depth): return (.pin(tab.id, depth: depth), rect)
                    case .item(let item, let folder, let depth): return (.item(item, folder: folder, depth: depth), rect)
                    }
                }
                var owners: [UUID: UUID?] = [:]
                for line in lines { if case .pin(let tab, _) = line { owners[tab.id] = tab.everywhere ? nil : tab.pinFolder } }
                let y: CGFloat
                switch request["at"] as? String {
                case "above": y = (measured.first?.frame.minY ?? 0) - 4
                case "below": y = (measured.last?.frame.maxY ?? 0) + 4
                default:
                    let over = named("over")?.id ?? pinned("over")?.id
                    guard let over, let rect = probe.drawnPinFrames[over] else {
                        answer(["error": "nothing drawn for “\(request["over"] as? String ?? "")”"]); return
                    }
                    y = request["part"] as? String == "top" ? rect.minY + 2 : rect.midY + 2
                }
                let place = PinTree.folderPlace(y: y, lines: measured, folders: browser.pinFolders,
                                                pinFolder: owners, carrying: folder.id)
                if let place { browser.movePinFolder(folder.id, to: place) }
                let name = { (id: UUID?) -> Any in id.flatMap { id in browser.pinFolders.first { $0.id == id }?.name } ?? NSNull() }
                answer(state(["place": place.map { ["parent": name($0.parent), "before": name($0.before)] as [String: Any] } ?? NSNull()]))
            }
            return
        default:
            answer(["error": "pinfolder: state|on|off|pin|new|move|fold|open|rename|nest|delete|live|refresh|openitem|drawn|carry"]); return
        }
        answer(state())
    }

    func column(in browser: Browser) {
        let answer = channel.send
        // The column of tabs, drawn off screen at its width, with what the
        // browser has now — the rows, the card for a new space, the dots.
        guard Store.testing else { answer(["error": "column only works on a --test run — it would picture your tabs"]); return }
        guard let path = request["path"] as? String else { answer(["error": "column needs a path"]); return }
        let height = request["height"] as? Double ?? 600
        let width = Double(browser.prefs.columnWidth)
        let host = NSHostingView(rootView: SideBar(browser: browser, prefs: browser.prefs).frame(width: width, height: height))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSApp.effectiveAppearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
            host.cacheDisplay(in: host.bounds, to: picture)
            do {
                try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                answer(["saved": path])
            } catch { answer(["error": error.localizedDescription]) }
            window.contentView = nil
        }
    }
}
