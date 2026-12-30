import AppKit
import Contacts
import Combine

// Your own details under a form's boxes: name, email, phone, address, from
// your card in Contacts (the one marked Make This My Card), as Safari does.
// Off unless turned on in Settings › Passwords, which is when macOS asks
// whether Search may read Contacts.
//
// Only your card is read, never anyone else's, and nothing of it is
// written anywhere: it is held in memory while Search runs, and read again
// when Contacts says it changed. Nothing goes into a
// page until you pick a row under a box; then the boxes of that box's form
// that you can see, and that are still empty, get what goes in them.

@MainActor
final class MeCard {
    /// One row under a box: one of your addresses, emails or phone numbers,
    /// with the rest of the card beside it.
    struct Offer: Identifiable, Equatable, Sendable {
        let id: String
        /// What goes into the box the caret is in.
        let title: String
        /// What else comes with it.
        let detail: String
        /// Everything for the form, by kind as autocomplete names it.
        let fields: [String: String]
    }

    /// Your card as last read, read off the main thread: Contacts answers
    /// from another process, and a list under a box can't wait on it.
    private var card: Card?
    private var read = false
    private var reading: Task<Bool, Never>?
    private var watch: AnyCancellable?

    init() {
        // Any change to Contacts, anyone's card: yours is read again now,
        // not when the caret next lands in a box.
        watch = NotificationCenter.default.publisher(for: .CNContactStoreDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.read else { return }
                Task { await self.reload() }
            }
    }

    /// A grant from Settings already populated the cache. A returning
    /// session has no copy until this first read.
    func prepare() async {
        if !read { await reload() }
    }

    static var allowed: Bool { CNContactStore.authorizationStatus(for: .contacts) == .authorized }

    /// The colour the boxes it fills flash: the Mac's accent colour (System
    /// Settings › Appearance), as CSS, faint enough to read the text through.
    static var tint: String {
        let color = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        func byte(_ part: CGFloat) -> Int { Int((part * 255).rounded()) }
        return "rgba(\(byte(color.redComponent)), \(byte(color.greenComponent)), \(byte(color.blueComponent)), 0.32)"
    }

    /// macOS's question, the first time; the answer it gave, after.
    func ask() async -> Bool {
        if Self.allowed { return true }
        return (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }

    /// Reads your card again; whether there is one to fill in from.
    @discardableResult
    func reload() async -> Bool {
        if let reading { return await reading.value }
        let task = Task<Bool, Never> {
            defer { reading = nil }
            guard Self.allowed else { card = nil; read = true; return false }
            let snapshot = await Task.detached(priority: .userInitiated) { () -> Card? in
                guard let card = try? CNContactStore().unifiedMeContactWithKeys(toFetch: MeCard.keys()) else { return nil }
                return Self.snapshot(card)
            }.value
            card = Self.allowed ? snapshot : nil
            read = true
            return card != nil
        }
        reading = task
        return await task.value
    }

    nonisolated private static func keys() -> [CNKeyDescriptor] {
        [CNContactGivenNameKey, CNContactMiddleNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
         CNContactEmailAddressesKey, CNContactPhoneNumbersKey, CNContactPostalAddressesKey] as [CNKeyDescriptor]
            + [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]
    }

    /// The rows under a box of `kind`, from the card as last read. Not read
    /// yet: nothing this once, and it is read for the next box.
    func offers(for kind: String) -> [Offer] {
        guard Self.allowed else { return [] }
        if !read { Task { await reload() } }
        return card?.offers(for: kind) ?? []
    }


    /// The rows for a box of `kind`: one per address under an address's
    /// box, per email under an email's, per number under a phone's; under
    /// a name's, one per address. Four at most.
    nonisolated static func offers(from card: CNContact, for kind: String) -> [Offer] {
        snapshot(card).offers(for: kind)
    }

    /// A value snapshot of the fields the form can accept. Contacts
    /// objects, formatting and phone parsing stay on the reader's worker.
    struct Card: Sendable {
        struct Row: Sendable {
            let id: String
            let fields: [String: String]
            let label: String?
            let line: String?
        }

        let name: String
        let emails: [Row]
        let phones: [Row]
        let places: [Row]
        let fallback: Row?

        func offers(for kind: String) -> [Offer] {
            let rows: [Row]
            switch kind {
            case "email": rows = emails
            case "tel", "tel-national": rows = phones
            default:
                let address = kind.hasPrefix("address-") || ["street-address", "postal-code", "country", "country-name"].contains(kind)
                if !address, let fallback { rows = [fallback] } else { rows = places }
            }
            var results: [Offer] = []
            for row in rows {
                let all = row.fields
                let shown = kind == "country" ? all["country-name"] : kind == "street-address"
                    ? all["street-address"]?.replacingOccurrences(of: "\n", with: ", ") : all[kind]
                guard let title = shown, !title.isEmpty else { continue }
                let detail: [String?]
                switch kind {
                case "email", "tel", "tel-national": detail = [name, row.label]
                case "address-line1", "street-address": detail = [row.label, name]
                case let k where k.hasPrefix("address-") || ["postal-code", "country", "country-name"].contains(k):
                    detail = [row.label, row.line]
                default: detail = row.line == nil ? [all["email"], all["tel"]] : [row.line, row.label]
                }
                let rest = detail.compactMap { $0 }.filter { !$0.isEmpty && $0 != title }
                results.append(Offer(id: row.id, title: title, detail: rest.isEmpty ? "Your card" : rest.joined(separator: " · "), fields: all))
                if results.count == 4 { break }
            }
            return results
        }
    }

    nonisolated static func snapshot(_ card: CNContact) -> Card {
        let name = CNContactFormatter.string(from: card, style: .fullName)
            ?? [card.givenName, card.familyName].filter { !$0.isEmpty }.joined(separator: " ")
        let emails = card.emailAddresses.map { (label: $0.label, value: $0.value as String) }
        let phones = card.phoneNumbers.map { (label: $0.label, value: $0.value.stringValue) }
        let places = card.postalAddresses.map { (label: $0.label, value: $0.value) }

        func fields(email: String?, phone: String?, place: CNPostalAddress?) -> [String: String] {
            var out: [String: String] = [
                "name": name, "given-name": card.givenName, "additional-name": card.middleName,
                "family-name": card.familyName, "organization": card.organizationName,
                "email": email ?? "", "tel": phone ?? "", "tel-national": national(phone),
            ]
            if let place {
                let lines = place.street.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                out["street-address"] = lines.joined(separator: "\n")
                out["address-line1"] = lines.first ?? ""
                out["address-line2"] = lines.dropFirst().joined(separator: ", ")
                out["address-level2"] = place.city
                out["address-level1"] = place.state
                out["postal-code"] = place.postalCode
                out["country"] = place.isoCountryCode.uppercased()
                out["country-name"] = place.country
            }
            return out.filter { !$0.value.isEmpty }
        }
        // The number without its country's code, for a box that asks for
        // it so (tel-national): "+1 555 0100" is "555 0100". A number
        // written with no space after the code is left whole.
        func national(_ phone: String?) -> String {
            guard let phone else { return "" }
            return phone.replacingOccurrences(of: #"^\s*\+\d{1,3}[\s.\-]+"#, with: "", options: .regularExpression)
        }
        // "home" as Contacts hands it over; "Home" as it shows it.
        func label(_ raw: String?) -> String? {
            guard let raw, !raw.isEmpty else { return nil }
            let word = CNLabeledValue<NSString>.localizedString(forLabel: raw)
            return word.prefix(1).uppercased() + word.dropFirst()
        }
        func oneLine(_ place: CNPostalAddress) -> String {
            [place.street.components(separatedBy: .newlines).first ?? "", place.city]
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        }

        let email = emails.first?.value
        let phone = phones.first?.value
        let place = places.first?.value
        let emailRows = emails.enumerated().map { i, e in
            Card.Row(id: "email\(i)", fields: fields(email: e.value, phone: phone, place: place),
                     label: label(e.label), line: nil)
        }
        let phoneRows = phones.enumerated().map { i, p in
            Card.Row(id: "tel\(i)", fields: fields(email: email, phone: p.value, place: place),
                     label: label(p.label), line: nil)
        }
        let addressRows = places.enumerated().map { i, p in
            Card.Row(id: "place\(i)", fields: fields(email: email, phone: phone, place: p.value),
                     label: label(p.label), line: oneLine(p.value))
        }
        let fallback = places.isEmpty
            ? Card.Row(id: "card", fields: fields(email: email, phone: phone, place: nil), label: nil, line: nil)
            : nil
        return Card(name: name, emails: emailRows, phones: phoneRows, places: addressRows, fallback: fallback)
    }
}
