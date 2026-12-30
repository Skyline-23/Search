import Combine
import AppKit
import SwiftUI
import AutofillRules

// What you see of saved cards and addresses (Cards.swift): the question
// after a form with a card went out, and the list in Settings › Passwords,
// under Fill in your contact details, with Add, Edit and Remove. A number
// is never shown in the list, only its last four digits; Edit shows it
// once the Mac's owner has said yes.

/// "Save Visa •••• 1234 in Search?" at the foot of the window.
struct CardSaveOffer: View {
    @ObservedObject var browser: Browser
    let offer: Browser.CardOffer

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { question; actions }.fixedSize()
            VStack(alignment: .leading, spacing: 12) {
                question
                ViewThatFits(in: .horizontal) {
                    actions.fixedSize()
                    VStack(alignment: .leading, spacing: 10) { buttons }
                }
            }
        }
        .font(.system(size: 12))
        .buttonStyle(.plain)
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 9)
        .background(Palette.ground, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 20, y: 6)
    }

    private var question: some View {
        Text(browser.signIn.cards.macHasPassword
             ? "Save \(offer.title) · \(offer.secret.expiry.short) in Search? The security code is never kept."
             : "\(CardKeeper.needsPassword), then Search can keep \(offer.title).")
            .font(.system(size: 12.5))
            .foregroundStyle(Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View { HStack(spacing: 12) { buttons } }

    @ViewBuilder
    private var buttons: some View {
        Button("Save") { browser.keepCardOffer() }
            .foregroundStyle(Palette.ground)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Palette.ink, in: Capsule())
        Button("Not now") { browser.dropCardOffer() }
            .foregroundStyle(Palette.muted)
        Button("Never here") { browser.neverCardOffer() }
            .foregroundStyle(Palette.muted)
    }
}

/// Settings › Passwords, under Fill in your contact details, while Cards and
/// addresses saved in Search is on.
struct SavedCardsSettings: View {
    @ObservedObject var browser: Browser
    @State private var editing: AnyCancellable?
    @State private var cards: [SavedCard] = []
    @State private var places: [SavedAddress] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(cards) { card in
                Rule()
                SettingRow(icon: "creditcard", title: card.title, detail: card.detail) {
                    HStack(spacing: 8) {
                        Button("Edit…") { edit(card) }.buttonStyle(PillStyle())
                        Button("Remove") { remove(card) }.buttonStyle(PillStyle())
                    }
                }
            }
            ForEach(places) { place in
                Rule()
                SettingRow(icon: "house", title: place.name.isEmpty ? place.oneLine : place.name,
                           detail: place.name.isEmpty ? "Saved address" : place.oneLine) {
                    HStack(spacing: 8) {
                        Button("Edit…") { edit(place) }.buttonStyle(PillStyle())
                        Button("Remove") { remove(place) }.buttonStyle(PillStyle())
                    }
                }
            }
            Rule()
            SettingRow(icon: "plus.circle", title: "Add a card or an address",
                       detail: "Kept in this Mac's keychain only. A card's security code is never kept",
                       more: "A card's number, name and expiry stay in this Mac's keychain, never synced. Filling one asks for Touch ID or your Mac's password (a yes holds a minute for that site), and only the card's own boxes get it: the page, a frame of the same site, or a known payment service's frame such as Stripe's. Never in private tabs, never by an agent or a script. After a payment, Search offers to save the card you typed; it never saves one by itself.") {
                HStack(spacing: 8) {
                    Button("Add Card…") { addCard() }.buttonStyle(PillStyle())
                    Button("Add Address…") { addAddress() }.buttonStyle(PillStyle())
                }
            }
            if !browser.signIn.cards.never.isEmpty {
                Rule()
                SettingRow(icon: "hand.raised.slash", title: "Sites never asked to save a card",
                           detail: "\(browser.signIn.cards.never.count) sites") {
                    Button("Forget") {
                        browser.signIn.cards.never = []
                        reload()
                    }
                    .buttonStyle(PillStyle())
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: browser.cardsChanged) { _, _ in reload() }
    }

    private func reload() {
        cards = browser.signIn.cards.shelf.cards()
        places = browser.signIn.cards.shelf.addresses()
    }

    private func addCard() {
        guard browser.signIn.cards.macHasPassword else { browser.announce(CardKeeper.needsPassword); return }
        guard let (secret, nickname) = CardEditor.card(title: "Add a Card", confirm: "Add", initial: nil) else { return }
        save(secret, nickname: nickname, replacing: nil)
    }

    private func save(_ secret: CardSecret, nickname: String, replacing id: String?) {
        guard browser.signIn.cards.shelf.keep(secret, nickname: nickname, replacing: id) != nil else {
            browser.announce("The keychain refused it")
            return
        }
        browser.cardsChanged &+= 1
    }

    /// The number is shown only once the Mac's owner has said yes.
    private func edit(_ card: SavedCard) {
        editing = browser.signIn.cards.proof.ask(.settings, reason: "show your \(card.title)").sink { context in
            guard let context, let secret = browser.signIn.cards.shelf.secret(of: card.id, context: context) else { return }
            guard let (changed, nickname) = CardEditor.card(title: "Edit \(card.title)", confirm: "Save",
                                                            initial: (secret, card.nickname)) else { return }
            save(changed, nickname: nickname, replacing: card.id)
        }
    }

    private func remove(_ card: SavedCard) {
        let questions = browser.windows.questions
        let choice = questions.sure("Remove \(card.title)?", detail: "It's taken out of this Mac's keychain.", confirm: "Remove")
        questions.replies.observe(choice) { answer in
            answer.sink {
                browser.signIn.cards.shelf.remove(card: card.id)
                browser.cardsChanged &+= 1
            }
        }
    }

    private func addAddress() {
        save(CardEditor.address(title: "Add an Address", confirm: "Add", initial: SavedAddress()))
    }

    private func edit(_ place: SavedAddress) {
        save(CardEditor.address(title: "Edit Address", confirm: "Save", initial: place))
    }

    private func save(_ place: SavedAddress?) {
        guard let place else { return }
        guard browser.signIn.cards.shelf.keep(place) else { browser.announce("The keychain refused it"); return }
        browser.cardsChanged &+= 1
    }

    private func remove(_ place: SavedAddress) {
        let questions = browser.windows.questions
        let choice = questions.sure("Remove this address?", detail: place.oneLine, confirm: "Remove")
        questions.replies.observe(choice) { answer in
            answer.sink {
                browser.signIn.cards.shelf.remove(address: place.id)
                browser.cardsChanged &+= 1
            }
        }
    }
}

/// The forms behind Add and Edit: an alert with a few boxes, asked again
/// with what was wrong until it is right or cancelled. Never in a test run,
/// which has no screen to put it on (bench `cards` adds them there).
@MainActor
enum CardEditor {
    private static func box(_ placeholder: String, _ value: String, width: CGFloat = 300) -> NSTextField {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: width, height: 24))
        field.placeholderString = placeholder
        field.stringValue = value
        return field
    }

    private static func stack(_ rows: [(String, NSView)]) -> NSView {
        let grid = NSGridView(views: rows.map { label, view in
            let name = NSTextField(labelWithString: label)
            name.alignment = .right
            return [name, view]
        })
        grid.rowSpacing = 6
        grid.columnSpacing = 8
        grid.frame = NSRect(x: 0, y: 0, width: 420, height: CGFloat(rows.count) * 30)
        return grid
    }

    static func card(title: String, confirm: String, initial: (CardSecret, String)?) -> (CardSecret, String)? {
        guard !Store.testing else { return nil }
        let number = box("1234 5678 9012 3456", initial?.0.number ?? "")
        let expiry = box("MM/YY", initial?.0.expiry.short ?? "", width: 90)
        let holder = box("As written on the card", initial?.0.holder ?? "")
        let nickname = box("Optional, such as Work", initial?.1 ?? "")
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Kept in this Mac's keychain only. The security code on the back is never kept: you type it each time."
        alert.accessoryView = stack([("Card number", number), ("Expires", expiry), ("Name on card", holder), ("Nickname", nickname)])
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = number
        while alert.runModal() == .alertFirstButtonReturn {
            guard let digits = CardNumber.clean(number.stringValue), CardNumber.valid(digits) else {
                alert.informativeText = "That card number doesn't look right. Check its digits."
                alert.window.initialFirstResponder = number
                continue
            }
            guard let when = CardExpiry.parse(expiry.stringValue) else {
                alert.informativeText = "Write the expiry as on the card, such as 08/29."
                alert.window.initialFirstResponder = expiry
                continue
            }
            let name = holder.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return (CardSecret(number: digits, holder: String(name.prefix(80)), expiry: when),
                    String(nickname.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)))
        }
        return nil
    }

    static func address(title: String, confirm: String, initial: SavedAddress) -> SavedAddress? {
        guard !Store.testing else { return nil }
        let lines = initial.street.components(separatedBy: .newlines)
        let name = box("Full name", initial.name)
        let company = box("Optional", initial.organization)
        let line1 = box("Street and number", lines.first ?? "")
        let line2 = box("Apartment, floor (optional)", lines.dropFirst().joined(separator: ", "))
        let city = box("City", initial.city)
        let region = box("State, region (optional)", initial.region)
        let zip = box("Postal code", initial.postalCode, width: 120)
        let country = box("FR, US, GB…", initial.country, width: 70)
        let email = box("Optional", initial.email)
        let phone = box("Optional", initial.phone)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Kept in this Mac's keychain only, offered under address boxes beside your card in Contacts."
        alert.accessoryView = stack([("Name", name), ("Company", company), ("Address", line1), ("", line2), ("City", city),
                                     ("Region", region), ("Postal code", zip), ("Country", country), ("Email", email), ("Phone", phone)])
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        func clean(_ field: NSTextField) -> String { String(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }
        var place = initial
        place.name = clean(name)
        place.organization = clean(company)
        place.street = [clean(line1), clean(line2)].filter { !$0.isEmpty }.joined(separator: "\n")
        place.city = clean(city)
        place.region = clean(region)
        place.postalCode = clean(zip)
        place.country = String(clean(country).uppercased().prefix(2))
        place.countryName = SavedAddress.countryName(place.country)
        place.email = clean(email)
        place.phone = clean(phone)
        return place.isEmpty ? nil : place
    }
}
