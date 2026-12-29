import Foundation

extension Browser {
    /// The text changes synchronously. Only the expensive lookup can arrive
    /// later. Never allow a click on a row from the preceding edit.
    @discardableResult
    func userTyped(_ text: String, completion: AddressCompletion? = nil) -> Task<Void, Never>? {
        typing.query.cancel()
        typing.typed = text
        defer { warmBlank() }
        guard !summoning, !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            guess()
            return nil
        }
        typing.suggester.stop()
        offers = []
        ending = nil
        picked = nil
        siteOffer = nil
        return typing.query.start(in: self, text: text, field: true) { [weak self] matches in
            guard let self, self.fieldShowing, self.typed == text else { return }
            self.guess(using: matches)
            if let suffix = self.ending, completion?.apply(suffix) == false { self.ending = nil }
        }
    }

    @discardableResult
    func userEditedTab(_ text: String, completion: AddressCompletion? = nil) -> Task<Void, Never>? {
        typing.tabQuery.cancel()
        tabDraft = text
        tabPicked = nil
        tabOffers = []
        guard let id = editingTab, !renamingTab, !text.trimmingCharacters(in: .whitespaces).isEmpty,
              text != tabEditor.original else { return nil }
        return typing.tabQuery.start(in: self, text: text) { [weak self] matches in
            guard let self, self.editingTab == id, !self.renamingTab, self.tabDraft == text else { return }
            let (offers, ending) = self.placeOffers(for: text, using: matches)
            self.tabOffers = offers
            if let ending, completion?.apply(ending) != false { self.tabDraft = text + ending }
        }
    }
}
