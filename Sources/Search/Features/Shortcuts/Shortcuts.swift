import AppKit
import SwiftUI
import WebKit

// Your own keys for the menu commands (Settings › Shortcuts). Only what you
// change is kept, on top of the keys the menus already have, so a browser
// nobody has customised behaves exactly as it always did — and a default
// that changes later still reaches everyone who never touched it.

/// A key and the modifiers held with it.
struct KeyCombo: Codable, Hashable {
    /// A lowercased character, or the name of a key that has none:
    /// left, right, up, down, return, delete, space, f1…f12.
    var key: String
    var command = false
    var shift = false
    var option = false
    var control = false

    init(_ key: String, command: Bool = true, shift: Bool = false, option: Bool = false, control: Bool = false) {
        // ⌘+ is ⇧⌘= on some keyboards and a key of its own on others; both
        // mean the same thing, so both are kept as "+" with nothing about ⇧.
        let plus = key == "=" || key == "+"
        self.key = plus ? "+" : key.lowercased()
        self.shift = plus ? false : shift
        self.command = command
        self.option = option
        self.control = control
    }

    /// The key an event pressed, read the way the keyboard's own layout
    /// names it with nothing held — so ⇧⌘] is "]" with shift, not "}" —
    /// and the top row by where it sits, as ⌘1–⌘9 are.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let named = KeyCombo.names[event.keyCode] ?? WindowKeys.digits[event.keyCode].map(String.init)
        let key = named ?? event.shortcutKey
        guard !key.isEmpty else { return nil }
        self.init(key, command: flags.contains(.command), shift: flags.contains(.shift),
                  option: flags.contains(.option), control: flags.contains(.control))
    }

    private static let names: [UInt16: String] = [
        123: "left", 124: "right", 125: "down", 126: "up", 36: "return", 76: "return",
        51: "delete", 117: "delete", 49: "space", 48: "tab", 53: "escape",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8",
        101: "f9", 109: "f10", 103: "f11", 111: "f12",
    ]

    private static let symbols: [String: String] = [
        "left": "←", "right": "→", "up": "↑", "down": "↓", "return": "↩", "delete": "⌫", "space": "Space",
        "tab": "⇥", "escape": "⎋",
    ]

    /// As a menu shows it: ⌃⌥⇧⌘ then the key.
    var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
            + (KeyCombo.symbols[key] ?? key.uppercased())
    }

    /// `combo` pressed against the switcher's `key`: nil when it isn't that
    /// key, true when it is with ⇧ added (back through the switcher).
    static func recentSwitch(_ combo: KeyCombo, key: KeyCombo?) -> Bool? {
        guard let key else { return nil }
        if combo == key { return false }
        var unshifted = combo
        unshifted.shift = false
        return combo.shift && !key.shift && unshifted == key ? true : nil
    }

    private var isFunctionKey: Bool { key.count > 1 && key.hasPrefix("f") && Int(key.dropFirst()) != nil }

    /// A key alone, or with only ⇧, is typing — never a shortcut.
    var isUsable: Bool { command || option || control || isFunctionKey }

    /// A key the text system uses to move or select, so a command bound to
    /// it stands aside while the caret is in a field. ⌘ and an arrow is the
    /// line or the document; ⌥ and an arrow is a word or a paragraph; ⇧
    /// selects. A letter shortcut is not one of these: ⌘T and ⌘W stay the
    /// browser's while you type.
    var movesCaret: Bool {
        let arrow = key == "left" || key == "right" || key == "up" || key == "down"
        guard arrow, !control else { return false }
        return (command && !option) || (option && !command)
    }

    var swiftUI: KeyboardShortcut? {
        let equivalent: KeyEquivalent
        switch key {
        case "left": equivalent = .leftArrow
        case "right": equivalent = .rightArrow
        case "up": equivalent = .upArrow
        case "down": equivalent = .downArrow
        case "return": equivalent = .return
        case "delete": equivalent = .delete
        case "space": equivalent = .space
        default:
            if isFunctionKey, let n = Int(key.dropFirst()), let scalar = UnicodeScalar(NSF1FunctionKey + n - 1) {
                equivalent = KeyEquivalent(Character(scalar))
            } else if key.count == 1, let character = key.first {
                equivalent = KeyEquivalent(character)
            } else {
                return nil
            }
        }
        var modifiers: EventModifiers = []
        if command { modifiers.insert(.command) }
        if shift { modifiers.insert(.shift) }
        if option { modifiers.insert(.option) }
        if control { modifiers.insert(.control) }
        return KeyboardShortcut(equivalent, modifiers: modifiers)
    }

    /// Keys an extension never has, wherever Search's own commands are:
    /// closing, and opening a tab or a window, as Chrome keeps them, and
    /// Spotlight's ⌘Space. Yours to move among Search's commands, not to
    /// give to an extension.
    static func isBrowserOnly(_ combo: KeyCombo) -> Bool {
        [KeyCombo("w"), KeyCombo("w", shift: true), KeyCombo("w", option: true),
         KeyCombo("t"), KeyCombo("t", shift: true), KeyCombo("n"), KeyCombo("n", shift: true),
         KeyCombo("space")].contains(combo)
    }
}

/// One interpretation of the number row for both the menu and the
/// keyboard event that must match it. Take a fresh value for each event
/// so a change from Settings or defaults applies without a relaunch.
struct ShortcutRules: Equatable {
    let spacesOnCommand: Bool

    init(settings: UserDefaults) {
        spacesOnCommand = settings.bool(forKey: "spaces")
            && settings.bool(forKey: Preferences.spacesOnCommandKey)
    }

    private static let system: Set<KeyCombo> = [
        KeyCombo("q"), KeyCombo("q", option: true), KeyCombo("q", control: true),
        KeyCombo("q", shift: true), KeyCombo("q", shift: true, option: true),
        KeyCombo("h"), KeyCombo("h", option: true), KeyCombo("m"), KeyCombo("m", option: true),
        KeyCombo("c"), KeyCombo("v"), KeyCombo("x"), KeyCombo("a"), KeyCombo("z"), KeyCombo("z", shift: true),
        KeyCombo("`"), KeyCombo("`", shift: true), KeyCombo("f", control: true),
        KeyCombo("space", command: false, control: true),
        KeyCombo("space", option: true), KeyCombo("space", command: false, option: true, control: true),
    ]

    /// macOS's own, the ones every text field relies on, and the ones Search
    /// keeps for itself: ⌘1–⌘9 for tabs, Tab alone, with ⇧ or with ⌘, and
    /// Escape with anything. Not ours to give, and so never taken from the
    /// Mac. Tab with ⌃ or ⌥ is a key like another: ⌃Tab is the recent-tabs
    /// switcher's until it is given to something else, as in Arc.
    /// ⌘Space is yours to give to one of Search's commands once Spotlight
    /// lets go of it (#1956): while Spotlight has it, macOS takes it first
    /// and Search never sees it. Never an extension's (KeyCombo.isBrowserOnly).
    func isReserved(_ combo: KeyCombo) -> Bool {
        if Self.system.contains(combo) || combo.key == "escape" { return true }
        if combo.key == "tab", combo.command || !(combo.control || combo.option) { return true }
        return isTabNumber(combo)
    }

    /// What is held with the top row to pick a tab: ⌘, or ⌃ with spaces on ⌘.
    var tabNumberModifier: NSEvent.ModifierFlags { spacesOnCommand ? .control : .command }

    /// Whether the tabs' numbers should show while their modifier is held.
    func holdsTabNumbers(_ flags: NSEvent.ModifierFlags) -> Bool {
        holdsNumbers(tabNumberModifier, in: flags)
    }

    /// What is held with the top row to go to a space: ⌃, or ⌘ with spaces on ⌘.
    var spaceNumberModifier: NSEvent.ModifierFlags { spacesOnCommand ? .command : .control }

    /// Whether the spaces' numbers should show while their modifier is held (idea 1451).
    func holdsSpaceNumbers(_ flags: NSEvent.ModifierFlags) -> Bool {
        holdsNumbers(spaceNumberModifier, in: flags)
    }

    private func holdsNumbers(_ modifier: NSEvent.ModifierFlags, in flags: NSEvent.ModifierFlags) -> Bool {
        // Clear the hints before macOS takes the screenshot key, including ⌃ for copying to the clipboard.
        flags.contains(modifier) && !flags.contains([.command, .shift])
    }

    /// The tab numbers as menus write them: "⌘1–⌘9", or "⌃1–⌃9".
    var tabNumbers: String { spacesOnCommand ? "⌃1–⌃9" : "⌘1–⌘9" }

    /// The key that picks the Nth tab: ⌘N, or ⌃N with spaces on ⌘.
    func tabNumber(_ number: Int) -> KeyCombo {
        KeyCombo(String(number), command: !spacesOnCommand, control: spacesOnCommand)
    }

    /// One of the keys that pick a tab by its place, kept for that.
    func isTabNumber(_ combo: KeyCombo) -> Bool {
        guard combo.key.count == 1, let digit = Int(combo.key), (1...9).contains(digit) else { return false }
        return combo == tabNumber(digit)
    }
}

/// A settings edit can only affect commands already loaded by this app.
@MainActor
protocol ExtensionCommandSource: AnyObject {
    @available(macOS 15.4, *)
    func extensionCommands() -> [ShortcutStore.ExtensionCommand]
}

/// What you've changed, on top of the defaults: a new key, or none. One for
/// the app, whichever window the key is pressed in. Only Settings › Shortcuts
/// changes it: no page and no extension can.
@MainActor
final class ShortcutStore: ObservableObject {
    weak var commandSource: (any ExtensionCommandSource)?

    private struct Override: Codable, Equatable { var key: KeyCombo? }

    @Published private var changed: [String: Override]
    /// A key is being typed into Settings; the app's own keys stand aside.
    @Published var recording = false
    /// The key each extension command came with, as its extension loaded
    /// (see `adopt`), by its id here: "ext:" + extension + ":" + command.
    private var manifest: [String: Override] = [:]

    private let settings: UserDefaults
    var rules: ShortcutRules { ShortcutRules(settings: settings) }

    init(settings: UserDefaults) {
        self.settings = settings
        // Read with the same rules the Settings box keeps: a key that isn't
        // ours to give stays the Mac's, whatever the file says.
        let saved = settings.data(forKey: "shortcuts")
            .flatMap { try? JSONDecoder().decode([String: Override].self, from: $0) } ?? [:]
        let rules = ShortcutRules(settings: settings)
        changed = saved.filter { id, override in
            override.key.map { !rules.isReserved($0) && !(id.hasPrefix("ext:") && KeyCombo.isBrowserOnly($0)) } ?? true
        }
    }

    func key(for id: String) -> KeyCombo? {
        if let override = changed[id] { return override.key }
        return defaultKey(for: id)
    }

    private func defaultKey(for command: Command) -> KeyCombo? {
        guard command.section == .spaces, var key = command.defaultKey, key.control,
              rules.spacesOnCommand else { return command.defaultKey }
        key.control = false
        key.command = true
        return key
    }

    func defaultKey(for id: String) -> KeyCombo? {
        guard id.hasPrefix("ext:") else { return Command.named(id).flatMap { defaultKey(for: $0) } }
        // What the manifest asked for, while no key of Search's is in the
        // way: checked each time, so moving or resetting one of Search's
        // commands frees or takes an extension's key at once.
        return manifest[id]?.key.flatMap { extensionKey(asking: $0, for: id) }
    }

    /// The key an extension's command gets for the one its manifest asks
    /// for. A manifest's "Ctrl" is ⌘ on a Mac, as Chrome reads it and WebKit
    /// with it: Raindrop.io's Ctrl+Shift+S asks for ⇧⌘S, Show Tabs in
    /// Sidebar here, and kept from it, its Save page had no key at all —
    /// neither ⇧⌘S nor the ⌃⇧S its manifest spells out did anything. When
    /// Search or the Mac has the ⌘ key, the command gets the same key with ⌃
    /// instead, as the manifest wrote it, if nobody has that one either.
    ///
    /// Only with ⇧ or ⌥ kept: a plain ⌃ letter (⌃A, ⌃E, ⌃K…) is how text
    /// fields move and delete on a Mac, and an extension asking for Ctrl+A
    /// must not take it from every field by accident. Nor when another
    /// extension has the ⌃ key, set in Settings or asked for in its manifest,
    /// or asks for the same ⌘ key and comes first by id: one key, one command.
    func extensionKey(asking combo: KeyCombo, for id: String? = nil) -> KeyCombo? {
        if !keepsFromExtensions(combo) { return combo }
        guard combo.command, !combo.control, combo.shift || combo.option else { return nil }
        var control = combo
        control.command = false
        control.control = true
        if keepsFromExtensions(control) { return nil }
        if let id {
            if changed.contains(where: { $0.key != id && $0.key.hasPrefix("ext:") && $0.value.key == control }) { return nil }
            if manifest.contains(where: { $0.key != id && ($0.value.key == control || ($0.value.key == combo && $0.key < id)) }) { return nil }
        }
        return control
    }

    func isChanged(_ id: String) -> Bool { changed[id] != nil }

    /// Words that name a key, with each key moved in Settings › Shortcuts
    /// said as it is now: "⌘S keeps the tabs out" once the fold is on ⌥⌘S.
    /// Whole keys only, so ⇧⌘S is never read as ⌘S; a key taken away
    /// altogether is left as written.
    func relabel(_ text: String) -> String {
        let rules = self.rules
        let swapped = rules.spacesOnCommand
        guard !changed.isEmpty || swapped, text.contains(where: { "⌃⌥⇧⌘".contains($0) }) else { return text }
        var moved: [String: String] = [:]
        // As written, a space is on ⌃N and a tab on ⌘N; with the two
        // swapped, each says where it is now.
        for command in Command.all where changed[command.id] != nil || (swapped && command.section == .spaces) {
            guard let was = command.defaultKey?.display, let now = key(for: command.id)?.display, now != was else { continue }
            moved[was] = now
        }
        if swapped {
            for number in 1...9 { moved[KeyCombo(String(number)).display] = rules.tabNumber(number).display }
        }
        guard !moved.isEmpty else { return text }
        let whole = NSRange(text.startIndex..., in: text)
        var out = text
        for match in ShortcutStore.keyWords.matches(in: text, range: whole).reversed() {
            guard let range = Range(match.range, in: text), let now = moved[String(text[range])] else { continue }
            out.replaceSubrange(range, with: now)
        }
        return out
    }

    /// A key as menus write it: its modifiers, then the key (see KeyCombo.display).
    private static let keyWords = try! NSRegularExpression(pattern: "[⌃⌥⇧⌘]+(?:Space|[^\\s⌃⌥⇧⌘])")

    /// A press of the recent-tabs switcher's key, and whether it walks back:
    /// its key as set, or the same with ⇧ added. Nil for any other key.
    func recentSwitch(_ event: NSEvent) -> Bool? {
        guard event.type == .keyDown, let combo = KeyCombo(event: event) else { return nil }
        return KeyCombo.recentSwitch(combo, key: key(for: Command.recentTabs))
    }

    /// The modifiers its key is held with — ⌃ for ⌃Tab — which keep the
    /// switcher up until one is let go of.
    var recentHold: NSEvent.ModifierFlags {
        key(for: Command.recentTabs)?.flags.intersection([.command, .option, .control]) ?? .control
    }

    /// Whether the switcher's modifiers are all still down.
    func recentHeld(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection(.deviceIndependentFlagsMask).isSuperset(of: recentHold)
    }

    /// Exactly the switcher's modifiers held, ⇧ aside: the arrows and the
    /// card keys move through it then.
    func recentOnly(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .option, .control]) == recentHold
    }
    var anyChanged: Bool { !changed.isEmpty }

    /// Changed commands, and Space keys which have no menu to handle their defaults.
    func customCommand(on combo: KeyCombo) -> Command? {
        Command.all.first { (changed[$0.id] != nil || $0.section == .spaces) && key(for: $0.id) == combo }
    }

    /// A key an extension may not have: one of the Mac's, or one of
    /// Search's commands has as things stand.
    func keepsFromExtensions(_ combo: KeyCombo) -> Bool {
        rules.isReserved(combo) || KeyCombo.isBrowserOnly(combo) || Command.all.contains { key(for: $0.id) == combo }
    }

    /// A key the menus had that no command has now: the page's again —
    /// unless you gave it to an extension's command.
    func isFreed(_ combo: KeyCombo) -> Bool {
        guard Command.all.contains(where: { changed[$0.id] != nil && defaultKey(for: $0) == combo }),
              !Command.all.contains(where: { key(for: $0.id) == combo })
        else { return false }
        if #available(macOS 15.4, *), extensionCommands().contains(where: { key(for: $0.id) == combo }) { return false }
        return true
    }

    /// The command already on `combo`, other than `id`: one of Search's,
    /// or an extension's.
    func owner(of combo: KeyCombo, except id: String) -> (id: String, title: String)? {
        if let command = Command.all.first(where: { $0.id != id && key(for: $0.id) == combo }) {
            return (command.id, command.title)
        }
        if #available(macOS 15.4, *),
           let other = extensionCommands().first(where: { $0.id != id && key(for: $0.id) == combo }) {
            return (other.id, other.command.title)
        }
        return nil
    }

    /// `combo` for `id`, taken from whichever command had it. An
    /// extension's command doesn't take a key WebKit refuses (see
    /// KeyCombo.suitsExtensions).
    func assign(_ combo: KeyCombo, to id: String) {
        if id.hasPrefix("ext:") && !combo.suitsExtensions {
            NSSound.beep()
            return
        }
        if let other = owner(of: combo, except: id) { set(nil, for: other.id) }
        set(combo, for: id)
    }

    func clear(_ id: String) { set(nil, for: id) }

    func reset(_ id: String) {
        if let key = defaultKey(for: id) { assign(key, to: id) }
        else { set(nil, for: id) }
    }

    func resetAll() {
        changed = [:]
        save()
        applyExtensions()
    }

    /// Only a difference from the default is kept.
    private func set(_ combo: KeyCombo?, for id: String) {
        changed[id] = combo == defaultKey(for: id) ? nil : Override(key: combo)
        save()
        applyExtensions()
    }

    /// Every extension command's key as it now stands, handed to WebKit: a
    /// change to one of Search's can free or take an extension's.
    private func applyExtensions() {
        guard #available(macOS 15.4, *) else { return }
        for item in extensionCommands() { apply(item.id, to: item.command) }
    }

    /// An extension command's key, handed to WebKit, which matches it.
    @available(macOS 15.4, *)
    private func apply(_ id: String, to command: WKWebExtension.Command) {
        // A key WebKit refuses it throws on, and with the key kept Search
        // quit at every launch: such a key is never handed to it.
        let combo = key(for: id), given = combo?.webKitKey
        command.activationKey = given
        command.modifierFlags = given == nil ? [] : combo?.flags ?? []
    }

    private func save() {
        if changed.isEmpty {
            settings.removeObject(forKey: "shortcuts")
        } else {
            settings.set(try? JSONEncoder().encode(changed), forKey: "shortcuts")
        }
    }
}

// Extension commands, #189: the keys an extension's manifest asks for, set
// otherwise here as WebKit means them to be — it matches the key it is
// given, and the app keeps it. Only single keys, as a manifest has them.

@available(macOS 15.4, *)
extension ShortcutStore {
    struct ExtensionCommand {
        let id: String
        let extensionName: String
        let command: WKWebExtension.Command
    }

    /// The commands of every extension loaded, with a name to show.
    func extensionCommands() -> [ExtensionCommand] {
        commandSource?.extensionCommands() ?? []
    }

    /// An extension just loaded: the keys it came with noted, and yours
    /// put in their place. A key its manifest asks for that is the Mac's,
    /// or that one of Search's commands has, it doesn't get — as in Chrome,
    /// an extension never has a key the browser uses. Its command gets the
    /// same key with ⌃ for ⌘ if that one is free (extensionKey), else none,
    /// for you to give it one in Settings › Keyboard & Mouse › Shortcuts.
    func adopt(_ context: WKWebExtensionContext, id ext: String) {
        for command in context.commands {
            let id = "ext:\(ext):\(command.id)"
            // What WebKit holds is the manifest's on a fresh load, or an
            // update's; once applied here, it is ours, and not taken again.
            let current = KeyCombo(activation: command.activationKey, flags: command.modifierFlags)
            if manifest[id] == nil || current != key(for: id) { manifest[id] = Override(key: current) }
            apply(id, to: command)
        }
    }
}

extension KeyCombo {
    /// Whether WebKit takes it as an extension command's key (webKitKey).
    var suitsExtensions: Bool { webKitKey != nil }

    /// The key as WebKit's WKWebExtension.Command takes it, or nil for one
    /// it refuses: WebKit asserts on anything but one letter or digit, a
    /// comma, a full stop, a space, or the function-key characters of the
    /// arrows, F1–F12, Insert, Delete (forward), Home, End, Page Up and Page
    /// Down. Handed anything else, ";" or a key's name ("left") alike, it
    /// throws, and with the key saved Search quit at every launch. Named
    /// keys are written as WebKit's characters; Return, Tab, Escape and
    /// Backspace ("delete" here) it has none for.
    var webKitKey: String? {
        let named: [String: Unicode.Scalar] = ["up": "\u{F700}", "down": "\u{F701}", "left": "\u{F702}", "right": "\u{F703}", "space": " "]
        if let scalar = named[key] { return String(Character(scalar)) }
        if key.count > 1, key.hasPrefix("f"), let n = Int(key.dropFirst()), (1...12).contains(n),
           let scalar = Unicode.Scalar(0xF704 + n - 1) {
            return String(Character(scalar))
        }
        guard key.unicodeScalars.count == 1, let c = key.unicodeScalars.first else { return nil }
        if ("a"..."z").contains(c) || ("0"..."9").contains(c) || c == "," || c == "." || c == " " { return key }
        // A key WebKit itself read from a manifest comes back as its character.
        let functionKeys: [ClosedRange<UInt32>] = [0xF700...0xF703, 0xF704...0xF70F, 0xF727...0xF729, 0xF72B...0xF72D]
        return functionKeys.contains { $0.contains(c.value) } ? key : nil
    }

    /// An extension command's key, as WebKit holds it.
    init?(activation key: String?, flags: NSEvent.ModifierFlags) {
        guard let key, !key.isEmpty else { return nil }
        self.init(key, command: flags.contains(.command), shift: flags.contains(.shift),
                  option: flags.contains(.option), control: flags.contains(.control))
    }

    var flags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if command { flags.insert(.command) }
        if shift { flags.insert(.shift) }
        if option { flags.insert(.option) }
        if control { flags.insert(.control) }
        return flags
    }
}

extension View {
    /// The command's key as it stands, or none (see ShortcutStore).
    @MainActor
    func shortcut(_ keys: ShortcutStore, _ id: String?) -> some View {
        keyboardShortcut(id.flatMap { keys.key(for: $0)?.swiftUI })
    }

    /// Observe the store only at the label. Remapping a command then
    /// updates its tooltip without refreshing the whole toolbar.
    @MainActor @ViewBuilder
    func shortcutHelp(_ keys: ShortcutStore?, _ title: String, _ id: String?, suffix: String = "") -> some View {
        if let keys, let id {
            modifier(ShortcutHelp(keys: keys, title: title, id: id, suffix: suffix))
        } else {
            help(title + suffix)
        }
    }
}

private struct ShortcutHelp: ViewModifier {
    @ObservedObject var keys: ShortcutStore
    let title: String
    let id: String
    let suffix: String

    func body(content: Content) -> some View {
        content.help(keys.tip(title, id) + suffix)
    }
}

extension ShortcutStore {
    /// "Title   ⇧⌘J", or the title alone while the command has no key.
    func tip(_ title: String, _ id: String?) -> String {
        guard let id, let key = key(for: id) else { return title }
        return "\(title)   \(key.display)"
    }

    /// The command's key as a menu shows it, or nil with none.
    func display(_ id: String) -> String? { key(for: id)?.display }
}
