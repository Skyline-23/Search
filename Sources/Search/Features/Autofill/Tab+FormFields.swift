import Combine
import URLRules
import WebKit

/// The frame and focus flags are updated together by the WebKit relay.
/// No password value is part of this state.
struct PageFormFocus {
    /// The host of the frame the sign-in box with the caret is in, when it
    /// isn't the page itself: an offer is only made from the page's own site
    /// (ApplePasswordsOffer). Set before `fieldFocused` by FormRelay.
    fileprivate var fieldFrameHost: String?
    /// The caret's stay in the box it is in, a new one each time it comes to
    /// a box (Forms.swift's `visit`): a scroll or a click there says the same.
    /// Set before `fieldFocused`, as the frame is.
    fileprivate var fieldVisit: String?

    /// The frame the card box with the caret is in: the page's own (nil
    /// frame info means the page) or a payment frame CardRelay let through.
    /// A pick fills that frame and no other.
    fileprivate var fieldFrame: WKFrameInfo?

    /// What is typed in the sign-in name box the caret is in, as the page
    /// last said: the list under it keeps the accounts whose name starts
    /// with it. Empty in any other box. In memory only.
    fileprivate var fieldTyped = ""
    /// A payment frame of another origin has the caret in a card box: the
    /// page's own "no box here", about the frame's element, isn't heard.
    fileprivate var cardFrameFocused = false
    /// Payment frames that had the caret in a card box, newest last: asked
    /// for the card typed in when the page sends its form (cardSent).
    fileprivate var cardFrames: [WKFrameInfo] = []
    /// A cross-origin same-site sign-in frame (such as idmsa.apple.com inside
    /// appstoreconnect.apple.com) has the caret in a sign-in or code box.
    fileprivate struct SignInFrame {
        let frame: WKFrameInfo
        let rect: CGRect
        let passwords: Bool
        let name: Bool
        let wide: Bool
        let code: Bool
        let typed: String
        let visit: String?
    }

    fileprivate var signInFrame: SignInFrame?

    // At most one field has the caret. Switching fields, navigating or
    // dropping the view cancels the previous measurement.
    fileprivate var measurement: AnyCancellable?
}

extension Tab {
    var fieldFrameHost: String? {
        get { formFocus.fieldFrameHost }
        set { formFocus.fieldFrameHost = newValue }
    }
    var fieldVisit: String? {
        get { formFocus.fieldVisit }
        set { formFocus.fieldVisit = newValue }
    }
    var fieldFrame: WKFrameInfo? {
        get { formFocus.fieldFrame }
        set { formFocus.fieldFrame = newValue }
    }

    var fieldTyped: String { formFocus.fieldTyped }
    var cardFrameFocused: Bool { formFocus.cardFrameFocused }
    var signInFrameFocused: Bool { formFocus.signInFrame != nil }

    func cardFrameLeft() {
        guard formFocus.cardFrameFocused else { return }
        formFocus.cardFrameFocused = false
        formFocus.measurement = nil
    }

    private func frameOffset() -> AnyPublisher<CGPoint, Never>? {
        built?.evaluation("window.__officeForms && window.__officeForms.frameBox()")
            .map { value in
                let place = value as? [String: Double]
                return CGPoint(x: place?["x"] ?? 0, y: place?["y"] ?? 0)
            }
            .eraseToAnyPublisher()
    }

    // MARK: same-site sign-in frames (#2320)

    func signInFrameLeft() {
        guard signInFrameFocused else { return }
        formFocus.measurement = nil
        formFocus.signInFrame = nil
    }

    func signInFrameMoved(_ offset: CGPoint) {
        guard let state = formFocus.signInFrame else { return }
        formFocus.measurement = nil
        let origin = state.frame.securityOrigin
        guard FormRelay.sameSiteFrame(scheme: origin.protocol, host: origin.host, as: pageAddress) else {
            signInFrameLeft()
            fieldFrame = nil
            fieldFrameHost = nil
            fieldVisit = nil
            fieldFocused(nil)
            return
        }
        fieldFrameHost = origin.host
        fieldFrame = state.frame
        fieldVisit = state.visit
        fieldFocused(state.rect.offsetBy(dx: offset.x, dy: offset.y),
                     passwords: state.passwords, name: state.name, wide: state.wide, code: state.code, typed: state.typed)
    }

    func signInFrameFocus(_ frame: WKFrameInfo, body: [String: Any]) {
        let origin = frame.securityOrigin
        guard FormRelay.sameSiteFrame(scheme: origin.protocol, host: origin.host, as: pageAddress,
                                      ancestors: body["ancestors"] as? [String]) else { return }
        let typing = body["typing"] as? Bool ?? false
        if self.typing != typing { self.typing = typing }
        guard let inner = body["rect"] as? [String: Double],
              let x = inner["x"], let y = inner["y"], let w = inner["w"], let h = inner["h"]
        else {
            guard signInFrameFocused else { return }
            signInFrameLeft()
            fieldFrame = nil
            fieldFrameHost = nil
            fieldVisit = nil
            fieldFocused(nil)
            return
        }
        cardFrameLeft()
        let rect = CGRect(x: x, y: y, width: w, height: h)
        let passwords = body["passwords"] as? Bool ?? true
        let name = body["name"] as? Bool ?? false
        let wide = body["wide"] as? Bool ?? true
        let code = body["code"] as? Bool ?? false
        let typed = body["typed"] as? String ?? ""
        formFocus.signInFrame = .init(frame: frame, rect: rect, passwords: passwords, name: name,
                                      wide: wide, code: code, typed: typed, visit: body["visit"] as? String)
        formFocus.measurement = frameOffset()?.sink { [weak self] offset in
            self?.signInFrameMoved(offset)
        }
    }

    func cardFrameFocus(_ frame: WKFrameInfo, body: [String: Any]) {
        let origin = frame.securityOrigin
        let gate = CardGate.Frame(scheme: origin.protocol, host: origin.host, port: origin.port)
        guard services.prefs.fillsCards,
              CardGate.offers(page: pageAddress, privateTab: shy, agent: agent, frame: gate,
                              extra: services.handlers.paymentFrames?.origins ?? [], site: Vault.registrable)
        else { return }
        guard let inner = body["rect"] as? [String: Double], let kind = body["card"] as? String,
              let x = inner["x"], let y = inner["y"], let w = inner["w"], let h = inner["h"]
        else {
            guard formFocus.cardFrameFocused else { return }
            cardFrameLeft()
            fieldFrame = nil
            fieldFrameHost = nil
            fieldVisit = nil
            fieldFocused(nil)
            return
        }
        signInFrameLeft()
        formFocus.cardFrameFocused = true
        // The same frame, told by its origin and address (a message brings a
        // new WKFrameInfo each time).
        let same: (WKFrameInfo) -> Bool = { $0.securityOrigin.host == origin.host && $0.securityOrigin.port == origin.port
            && $0.securityOrigin.protocol == origin.protocol && $0.request.url == frame.request.url }
        formFocus.cardFrames = Array((formFocus.cardFrames.filter { !same($0) } + [frame]).suffix(4))
        let box = body["box"] as? Int ?? 0
        // Where the frame sits on the page, asked of the page: a frame of
        // another origin can't see it.
        formFocus.measurement = frameOffset()?.sink { [weak self] offset in
            guard let self, formFocus.cardFrameFocused else { return }
            formFocus.measurement = nil
            fieldFrameHost = origin.host
            fieldFrame = frame
            fieldVisit = "card \(origin.host) \(box)"
            let rect = CGRect(x: x + offset.x, y: y + offset.y, width: w, height: h)
            fieldFocused(rect, passwords: false, wide: false, fill: .card(kind, box: box))
        }
    }

    /// A form went out. `card`: what the page's own boxes held, or nil, and
    /// then the payment frames that had a card box are asked (in their own
    /// frame, Search's world) for theirs. Each answer is the frame's alone:
    /// a number from one frame of one origin goes with an expiry from
    /// another frame of that same origin only.
    func cardSent(_ card: [String: Any]?) {
        guard services.prefs.fillsCards, !shy, !agent, let page = pageAddress, let host = page.host()?.lowercased() else { return }
        func strings(_ any: [String: Any]?) -> [String: String] {
            (any ?? [:]).compactMapValues { $0 as? String }.filter { $0.key == "number" || $0.key.hasPrefix("cc-") }
        }
        let own = strings(card)
        if own["number"] != nil {
            report(.card(host: host, fields: own))
            return
        }
        guard let built else { return }
        let frames = formFocus.cardFrames
        var found: [String: [String: String]] = [:]
        var waiting = frames.count
        guard waiting > 0 else { return }
        for frame in frames {
            let origin = frame.securityOrigin
            let key = CardGate.origin(scheme: origin.protocol, host: origin.host, port: origin.port)
            built.callAsyncJavaScript("""
                if (location.origin !== origin) return null;
                var c = window.__searchCards;
                return c && c.found ? c.found() : null;
                """, arguments: ["origin": key], in: frame, in: Web.world) { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let got = try? result.get() as? [String: Any] {
                        found[key, default: [:]].merge(strings(got)) { mine, _ in mine }
                    }
                    waiting -= 1
                    guard waiting == 0, self.pageAddress.flatMap(Tab.origin(of:)) == Tab.origin(of: page) else { return }
                    if let whole = found.values.first(where: { $0["number"] != nil }) {
                        self.report(.card(host: host, fields: whole))
                    }
                }
            }
        }
    }

    /// The kinds of card box the form of the box the list hung from has,
    /// asked of `frame` (nil: the page) still on `origin`.
    func cardKinds(box: Int?, frame: WKFrameInfo?, origin: String) -> AnyPublisher<[String], Never> {
        guard let built else { return Just([]).eraseToAnyPublisher() }
        return built.callResult("""
            if (location.origin !== origin) return [];
            var c = window.__searchCards;
            return c ? c.kinds(box) : [];
            """, arguments: ["origin": origin, "box": box.map { $0 as Any } ?? NSNull()], in: frame)
            .map { ($0 as? [String]) ?? [] }
            .eraseToAnyPublisher()
    }

    /// A card's details into the form of the box the list hung from, in
    /// `frame` (nil: the page), only if it is still on `origin`.
    /// Reports how many boxes took one (0 or less: none).
    func fillCard(_ values: [String: String], box: Int?, frame: WKFrameInfo?, origin: String, flash: Bool) -> AnyPublisher<Int, Never> {
        guard let built else { return Just(-1).eraseToAnyPublisher() }
        let tint: Any = flash ? MeCard.tint : NSNull()
        return built.callResult("""
            if (location.origin !== origin) return -1;
            var c = window.__searchCards;
            return c ? c.fill(values, box, tint) : -1;
            """, arguments: ["origin": origin, "values": values, "box": box.map { $0 as Any } ?? NSNull(), "tint": tint],
            in: frame)
            .map { ($0 as? Int) ?? -1 }
            .eraseToAnyPublisher()
    }

    /// `wide`: clearly a sign-in's box, so accounts kept for the site's
    /// other hosts (its registrable domain) may come; otherwise only this
    /// host's own.
    /// `code`: a box for a verification code, which takes nothing of a
    /// sign-in's.
    /// `typed`: what is in a sign-in's name box so far (never a password
    /// box's), which narrows the accounts under it (`fieldTyped`).
    func fieldFocused(_ rect: CGRect?, passwords: Bool = true, name: Bool = false, wide: Bool = true, code: Bool = false,
                      typed: String = "", fill: Fill? = nil) {
        formFocus.fieldTyped = rect == nil ? "" : String(typed.prefix(256))
        guard let rect else {
            report(.field(nil, passwords: false, name: false, wide: false, code: false, fill: nil))
            return
        }
        let zoom = built?.pageZoom ?? 1
        report(.field(CGRect(
            x: rect.minX * zoom, y: rect.minY * zoom,
            width: rect.width * zoom, height: rect.height * zoom
        ), passwords: passwords, name: name, wide: wide, code: code, fill: fill))
    }

    /// The name a sign-in that asks for it first was just sent, for the
    /// page after it: that one asks for the password alone, with no box
    /// for the name, and a password saved without its name is half a
    /// login. In memory only — never written down — for this tab alone,
    /// a few minutes, and only for the same site: a private tab's name
    /// never reaches another tab, and another site never sees it.
    func gaveName(_ user: String) {
        formSession.remember(user, on: pageAddress)
    }

    func givenName() -> String? {
        currentForm?.name(on: pageAddress)
    }

    func sentSignIn(user: String, password: String, updateOnly: Bool = false, newPassword: Bool = false) {
        formSession.submit(on: pageAddress, user: user, password: password,
                           updateOnly: updateOnly, newPassword: newPassword)
    }

    /// A form of this page's on its way out, as the browser is asked
    /// whether it may go. The page still has its boxes filled in, so what
    /// is in them is read now (see `sent` in Forms.swift) and held like
    /// any other sign-in, to be offered only if the next page takes it.
    func formSent() {
        built?.evaluateInSearch("window.__officeForms && window.__officeForms.sent && window.__officeForms.sent()")
    }

    /// The page has moved on — a new document has loaded, or the sign-in
    /// fields have gone. If a password went out recently and there is no
    /// longer a box for it, that is a sign-in that took.
    ///
    /// A new document is judged at once. Fields that a page removed by
    /// itself are given a moment first: a sign-in built into the page closes
    /// its form the instant you press the button and puts it back if the
    /// server says no — and offering in between is offering a password that
    /// may be wrong.
    func settleSignIn(navigated: Bool = true) {
        guard let form = currentForm, let request = form.current() else { return }
        guard navigated else {
            let pause = Just(request).delay(for: .milliseconds(1500), scheduler: DispatchQueue.main)
            form.checks.observe(pause) { delayed in
                delayed.sink { [weak self] id in
                    guard let self, self.currentForm?.current() == id else { return }
                    self.settleSignIn()
                }
            }
            return
        }
        guard let built else { return }
        let check = built.evaluation("!!(window.__officeForms && window.__officeForms.hasPassword())")
        form.checks.observe(check) { result in
            result.sink { [weak self] still in
                guard let self, let offer = self.currentForm?.result(for: request, hasPassword: still as? Bool) else { return }
                self.report(.credentials(offer))
            }
        }
    }

    /// Puts a remembered name and password where a person would have typed
    /// them. Nothing is echoed back and nothing is written down here.
    /// Returns `false` for the one case worth saying
    /// something about: the sign-in fields that were there a moment ago,
    /// when this was offered, are gone by the time it actually runs.
    /// With `onlyOn`, the page checks for itself, when the script runs, that
    /// it is still that origin, port and all: a document that changed after the
    /// last check on this side gets nothing.
    func fill(user: String, password: String, apple: Bool = false, onlyOn page: URL? = nil,
              in frame: WKFrameInfo? = nil) -> AnyPublisher<Bool, Never> {
        callForms("fill(user, password, apple)", ["user": user, "password": password, "apple": apple],
                  in: frame, onlyOn: page)
    }

    func fillGeneratedPassword(_ password: String, field: String, onlyOn page: URL) -> AnyPublisher<Bool, Never> {
        callForms("generate(field, password)", ["field": field, "password": password], onlyOn: page)
    }

    /// A verification code, into the box it was offered under, on that page
    /// alone (see `fill`).
    func fillCode(_ code: String, onlyOn page: URL, in frame: WKFrameInfo? = nil) -> AnyPublisher<Bool, Never> {
        callForms("code(code)", ["code": code], in: frame, onlyOn: page)
    }

    /// A first step's name alone, picked from the accounts under its box.
    func fillName(_ user: String, in frame: WKFrameInfo? = nil) -> AnyPublisher<Bool, Never> {
        callForms("name(user)", ["user": user], in: frame, onlyOn: nil)
    }

    /// One of the page script's calls, its values handed over as arguments,
    /// never written into the source. With a page or child frame, the script
    /// first checks it is still that origin — scheme, host and port, as
    /// `fillContact` does; a page or frame that can't be checked gets nothing.
    private func callForms(_ call: String, _ values: [String: Any], in frame: WKFrameInfo? = nil,
                           onlyOn page: URL?) -> AnyPublisher<Bool, Never> {
        var origin = ""
        if let frame, !frame.isMainFrame {
            let frameOrigin = frame.securityOrigin
            guard !frameOrigin.host.isEmpty else { return Just(false).eraseToAnyPublisher() }
            origin = CardGate.origin(scheme: frameOrigin.protocol, host: frameOrigin.host, port: frameOrigin.port)
        } else if let page {
            guard let known = Self.origin(of: page) else { return Just(false).eraseToAnyPublisher() }
            origin = known
        }
        let arguments = values.merging(["origin": origin]) { own, _ in own }
        return web.callResult("""
            if (origin && location.origin !== origin) return false;
            return !!(window.__officeForms && window.__officeForms.\(call));
            """, arguments: arguments, in: frame)
            .map { ($0 as? Bool) ?? false }
            .eraseToAnyPublisher()
    }

    /// Your card's details, picked from under a box for one, into the
    /// boxes of its form: `fields` by kind, as autocomplete names them.
    /// Reports whether any box took one. `alone`: the box with the
    /// caret only, not the rest of its form. `box`: the page's number for
    /// the box the list hung from. `onlyOn`: the page the list was made
    /// for, whose origin, port and all, the page has to still be. `flash`:
    /// the boxes it fills flash in the accent colour (MeCard.tint).
    func fillContact(_ fields: [String: String], alone: Bool = false, box: Int? = nil, onlyOn page: URL? = nil,
                     flash: Bool = false) -> AnyPublisher<Bool, Never> {
        var origin = ""
        if let page {
            guard let known = Self.origin(of: page) else { return Just(false).eraseToAnyPublisher() }
            origin = known
        }
        let tint: Any = flash ? MeCard.tint : NSNull()
        return web.callResult("""
            if (origin && location.origin !== origin) return false;
            return !!(window.__officeForms && window.__officeForms.contact(card, alone, box, tint) > 0);
            """, arguments: ["origin": origin, "card": fields, "alone": alone, "box": box.map { $0 as Any } ?? NSNull(), "tint": tint])
            .map { ($0 as? Bool) ?? false }
            .eraseToAnyPublisher()
    }

    /// A page's origin as the page itself gives it (location.origin):
    /// scheme and host, and the port only when it isn't the scheme's own.
    nonisolated static func origin(of url: URL?) -> String? {
        WebOrigin.origin(of: url)
    }
}
