import AppKit
import AutofillRules
import Combine
import SwiftUI
import WebKit

extension Bench.Invocation {
    func notifications(in browser: Browser) {
        let answer = channel.send
        // What a test run would have posted, and every site's answer.
        guard Store.testing else { answer(["error": "notifications only works on a --test run"]); return }
        let sites = browser.webPermissions.notifications
        answer(["recorded": sites.recorded, "choices": sites.choices,
                "asking": browser.asking.map { "\($0.host) \($0.wants)" } ?? ""])
    }

    func answerPrompt(in browser: Browser) {
        let answer = channel.send
        guard Store.testing else { answer(["error": "answer only works on a --test run"]); return }
        switch request["with"] as? String {
        case "once": browser.allowCaptureOnce()
        case "always": browser.allowCapture()
        case "no": browser.denyCapture()
        case "screen": browser.shareScreen()
        case "window": browser.shareWindow()
        case "noscreen": browser.denyShare()
        default: answer(["error": "answer once|always|no|screen|window|noscreen"]); return
        }
        answer(["asking": browser.asking.map { "\($0.host) \($0.wants)" } ?? "", "locationAnswered": browser.prompts.probeLocation,
                "displayAnswered": browser.prompts.displayAnswered as Any? ?? NSNull()])
    }

    func cards(in browser: Browser) {
        let answer = channel.send
        // Saved cards and addresses (Cards.swift), test runs only: their
        // shelf is the run's memory, never a keychain. "on": the switch.
        // "add": a made-up card {number, exp, holder}; "address": one
        // {name, street, city, postalCode, country}. "paymentOrigin": an
        // origin to count as a payment service's (a local frame standing
        // in for Stripe's). "forget": every card, address and yes gone.
        // "proofAge": the last yes that many seconds old. "pick": the
        // list's card row by number. "keep"/"drop"/"never": the save
        // question's buttons. The answer: the cards (titles only), the
        // list's card and address rows, the question's card, and how
        // many times a fill asked for Touch ID (answered as `ui confirm`
        // says).
        guard Store.testing else { answer(["error": "cards only works on a --test run"]); return }
        if let on = request["on"] as? Bool { browser.prefs.fillsCards = on }
        if let origin = request["paymentOrigin"] as? String { browser.pageServices.handlers.paymentFrames?.origins.insert(origin) }
        if request["forget"] as? Bool == true {
            browser.signIn.cards.shelf.cards().forEach { browser.signIn.cards.shelf.remove(card: $0.id) }
            browser.signIn.cards.shelf.addresses().forEach { browser.signIn.cards.shelf.remove(address: $0.id) }
            browser.signIn.cards.never = []
            browser.signIn.cards.proof.forget()
            browser.pageServices.handlers.paymentFrames?.origins = []
            browser.dropCardOffer()
        }
        if let age = request["proofAge"] as? Double { age == 0 ? browser.signIn.cards.proof.forget() : browser.signIn.cards.proof.age(age) }
        if let add = request["add"] as? [String: String] {
            guard let number = add["number"].flatMap(CardNumber.clean), let expiry = add["exp"].flatMap(CardExpiry.parse),
                  browser.signIn.cards.shelf.keep(CardSecret(number: number, holder: add["holder"] ?? "", expiry: expiry),
                                        nickname: add["nickname"] ?? "", replacing: nil) != nil
            else { answer(["error": "not a card"]); return }
        }
        if let add = request["address"] as? [String: String] {
            let place = SavedAddress(name: add["name"] ?? "", street: add["street"] ?? "", city: add["city"] ?? "",
                                     postalCode: add["postalCode"] ?? "", country: add["country"] ?? "",
                                     countryName: SavedAddress.countryName(add["country"] ?? ""), email: add["email"] ?? "")
            browser.signIn.cards.shelf.keep(place)
        }
        if request["keep"] as? Bool == true { browser.keepCardOffer() }
        if request["drop"] as? Bool == true { browser.dropCardOffer() }
        if request["never"] as? Bool == true { browser.neverCardOffer() }
        if let pick = request["pick"] as? Int {
            guard let list = browser.suggesting, list.cards.indices.contains(pick) else { answer(["error": "no card row \(pick)"]); return }
            browser.choose(list.cards[pick])
        }
        let list = browser.suggesting
        answer([
            "on": browser.prefs.fillsCards,
            "cards": browser.signIn.cards.shelf.cards().map(\.title),
            "addresses": browser.signIn.cards.shelf.addresses().count,
            "shown": list != nil,
            "rows": list?.cards.map(\.title) ?? [],
            "contacts": list?.contacts.map(\.title) ?? [],
            "framed": list?.frame != nil,
            "offer": browser.cardOffering?.title ?? "",
            "never": browser.signIn.cards.never.sorted(),
            "proofs": browser.signIn.cards.proof.asked,
            "asking": browser.signIn.cards.proof.asking,
        ])
    }

    func accounts(in browser: Browser) {
        let answer = channel.send
        // The list under the sign-in box the caret is in — passkeys, then
        // passwords — and, with "pick", a click on its row by number,
        // counted from 0. Only on a SEARCH_PROBE run: it would sign in.
        // Also the name the save question would keep ("offer"), and,
        // with "forget", every login this test world kept — its own
        // label's, never another world's or the real one's. "keep" is
        // the save question's Save.
        // "prove": Settings › Passwords › Ask for Touch ID before
        // filling, switched; "proofAge": the last yes made that many
        // seconds old (0 forgets it). Every answer says how many times
        // a fill has asked ("proofs") — answered as `ui confirm`
        // says, never by the Mac's own question.
        guard Store.testing else { answer(["error": "accounts only works on a --test run"]); return }
        if let on = request["prove"] as? Bool { browser.prefs.asksBeforeFilling = on }
        if let age = request["proofAge"] as? Double { age == 0 ? browser.windows.passwordProtection.forget() : browser.windows.passwordProtection.age(age) }
        // "proveError": the Mac says it can't ask, for this reason
        // ("passcodeNotSet", "invalidContext"; "" for the real answer).
        if let reason = request["proveError"] as? String {
            browser.windows.passwordProtection.probe?.unavailable = ["passcodeNotSet": .passcodeNotSet, "invalidContext": .invalidContext][reason]
        }
        if request["keep"] as? Bool == true { browser.keepOffer() }
        // "fillOn": a made-up password ("fillWith") into the tab in front,
        // for that page only, as a pick hands it over (Tab.fill), and
        // whether the page took it.
        if let on = request["fillOn"] as? String, let page = URL(string: on) {
            guard let tab = browser.active else { answer(["error": "no tab"]); return }
            let result = tab.fill(user: "", password: request["fillWith"] as? String ?? "", onlyOn: page)
            channel.keep(result.sink { answer(["filled": $0]) })
            return
        }
        if request["forget"] as? Bool == true {
            Vault.all().forEach { Vault.forget(host: $0.host, user: $0.user) }
            browser.dropOffer()
        } else if let user = request["forget"] as? String {
            // One account's, as Settings › Passwords forgets it: "" is
            // the login kept under no name.
            Vault.all().filter { $0.user == user }.forEach { Vault.forget(host: $0.host, user: $0.user) }
        }
        let offer: [String: Any] = browser.offering.map { ["user": $0.login.user, "host": $0.login.host, "changed": $0.changed] } ?? [:]
        // Every account this world keeps, by name, without a secret.
        let users = Vault.all().map(\.user)
        let proofs: [String: Any] = ["proofs": browser.windows.passwordProtection.asked, "asking": browser.windows.passwordProtection.asking,
                                     "fresh": browser.windows.passwordProtection.fresh(), "prove": browser.prefs.asksBeforeFilling]
        guard let list = browser.suggesting else {
            answer(["shown": false, "offer": offer, "kept": users.count, "users": users].merging(proofs) { a, _ in a }); return
        }
        // A pick in a probe must address the same account as the drawn row.
        let choices = list.choices
        let rows = choices.compactMap { choice -> [String: String]? in
            switch choice {
            case .passkey(let key): ["passkey": key.label]
            case .login(let login): ["login": login.user]
            case .apple(let login): ["apple": login.user]
            default: nil
            }
        }
        if let press = request["press"] as? [Double], press.count == 2 {
            // A press and a release at a point of the window, from its
            // top-left, handed to whatever the window says is there — the
            // way a click on a row reaches the list, without the pointer.
            guard let window = browser.window, let frame = window.contentView?.superview else {
                answer(["error": "no window"]); return
            }
            let point = NSPoint(x: press[0], y: Double(window.frame.height) - press[1])
            guard let target = frame.hitTest(frame.convert(point, from: nil)) else { answer(["error": "nothing there"]); return }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                else { continue }
                if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
            }
            // What it reached and who has the keys after: a hidden
            // probe's SwiftUI button never fires, so the pick itself is
            // `pick`'s to check.
            answer(["pressed": "\(type(of: target))", "responder": window.firstResponder.map { "\(type(of: $0))" } ?? ""])
            return
        }
        // "lit": ↓ that many times and Return, as App.take hands the
        // keys to the list under the box.
        if let lit = request["lit"] as? Int {
            for _ in 0..<lit { _ = browser.moveChoice(by: 1) }
            _ = browser.takeLitChoice()
        }
        if let pick = request["pick"] as? Int {
            guard rows.indices.contains(pick) else { answer(["error": "no row \(pick)"]); return }
            switch choices[pick] {
            case .passkey(let key): browser.choose(key)
            case .login(let login): browser.choose(login)
            case .apple(let login): browser.choose(login)
            default: break
            }
        }
        var out: [String: Any] = ["shown": true, "rows": rows, "nameOnly": list.nameOnly, "wide": list.wide, "offer": offer, "kept": users.count,
                                  "users": users, "spot": [list.spot.minX, list.spot.minY, list.spot.width, list.spot.height]]
        out.merge(proofs) { a, _ in a }
        // What the name box said it holds, and the rows that leaves drawn
        // (none: the list stepped aside), Search's own and Apple's by
        // name, for the narrowing as you type.
        out["typed"] = list.typed
        // Put away with Escape, the caret still in the box.
        out["away"] = browser.accountsAway?.tab == list.tab
        out["drawn"] = (browser.suggestionShown?.choices ?? []).compactMap { choice -> String? in
            switch choice {
            case .login(let login): login.user
            case .apple(let login): login.user
            default: nil
            }
        }
        // With Split View's stage, the card as drawn, in the window from
        // its top-left, and the page-sized box it hangs in.
        if let drawn = PaneStage.accountCard(in: browser, for: list.tab) {
            func box(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map { Double($0) } }
            out["card"] = box(drawn.card)
            out["host"] = box(drawn.host)
        }
        answer(out)
    }

    func appleOffer(in browser: Browser) {
        let answer = channel.send
        // The rows about Apple Passwords under a sign-in box. First,
        // "Use your Apple passwords?" (ApplePasswordsOffer),
        // which a test run never shows unless asked here. "asks": offer as a
        // person would see it, with a stand-in for Apple's helper that
        // only counts its starts (Apple's own is never run from a test).
        // "helper": false, as on a Mac without it. "show"/"drop": the row
        // up under the tab in front, or the list taken down. "use",
        // "never": its row or its ✕ clicked. "forget": never offered.
        guard Store.testing else { answer(["error": "appleoffer only works on a --test run"]); return }
        guard let helper = browser.applePasswords.helper as? StandInLink else {
            answer(["error": "no simulated helper"])
            return
        }
        if let on = request["asks"] as? Bool { helper.offers.asks = on }
        if let on = request["helper"] as? Bool { helper.offers.available = on }
        if request["forget"] as? Bool == true { browser.credentials.appleOffer.forget(); browser.prefs.applePasswords = false }
        if let site = request["show"] as? String, let tab = browser.activeID {
            browser.testOffer(on: tab, site: site, age: request["age"] as? Double ?? 1)
        }
        // "open": "Open Passwords App" up under a box of the tab in front,
        // for that host, as lookUpApple puts it once a paired helper has
        // answered: alone, or under made-up accounts kept for the host
        // ("names"). "spot": the box, [x, y, w, h] in the page's points.
        // A test run never pairs with Apple's helper, so the list is put up
        // as the answer would put it. "pick": its row clicked.
        if let host = request["open"] as? String, let tab = browser.activeID {
            let at = request["spot"] as? [Double] ?? [40, 120, 280, 30]
            guard at.count == 4 else { answer(["error": "spot is [x, y, w, h]"]); return }
            let names = request["names"] as? [String] ?? []
            var list = Browser.Suggesting(tab: tab, spot: CGRect(x: at[0], y: at[1], width: at[2], height: at[3]), logins: [],
                                          host: host, clear: false, apple: names.map { AppleLogin(user: $0, sites: [host]) },
                                          appleHost: host, appleOpen: true)
            list.shown = Date().addingTimeInterval(-(request["age"] as? Double ?? 1))
            browser.testSuggest(list)
        }
        if request["pick"] as? Bool == true { browser.openApplePasswordsApp() }
        if request["drop"] as? Bool == true { browser.testOffer(on: nil) }
        if request["use"] as? Bool == true { browser.useApplePasswords() }
        if request["never"] as? Bool == true { browser.neverOfferApplePasswords() }
        let offer = browser.credentials.appleOffer
        answer([
            "open": browser.suggesting?.appleOpen ?? false,
            "asks": helper.offers.asks,
            "offered": offer.offered.sorted(),
            "unanswered": offer.store.integer(forKey: ApplePasswordsOffer.unansweredKey),
            "never": offer.store.bool(forKey: ApplePasswordsOffer.neverKey),
            "retired": offer.retired,
            "row": browser.suggesting?.appleOffer ?? "",
            "shown": browser.suggesting != nil,
            "on": browser.prefs.applePasswords,
            "pairing": browser.applePairing != nil,
            "state": "\(browser.applePasswords.state)",
            "standInStarts": helper.starts,
        ])
    }

    func fill(in browser: Browser) {
        let answer = channel.send
        // What the window spends on the page scrolling: the page's report
        // of where it is, STEPS times, 8 ms apart, each timed until the
        // run loop rests again — SwiftUI's update and Core Animation's
        // commit included. For the reading fill and what watches the tab.
        guard Store.testing else { answer(["error": "fill only works on a --test run"]); return }
        guard let tab = browser.active else { answer(["error": "no tab"]); return }
        let steps = request["steps"] as? Int ?? 200
        var times: [Double] = []
        @MainActor func step(_ n: Int) {
            guard n < steps else {
                let sorted = times.sorted()
                answer(["steps": steps, "median": sorted[sorted.count / 2], "p90": sorted[sorted.count * 9 / 10],
                        "total": times.reduce(0, +), "reading": tab.reading])
                return
            }
            let start = CACurrentMediaTime()
            // Down and back, half a percent at a time.
            let at = Double(n % 200 < 100 ? n % 100 : 100 - n % 100) / 100
            tab.scrolled(to: at * 4000, of: 4000)
            channel.keep(Bench.whenResting(since: start).sink { ms in
                times.append(ms)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { step(n + 1) }
            })
        }
        step(0)
    }

    func clientCertificate(in browser: Browser) {
        let answer = channel.send
        // A site's certificate question in a test run (ClientCertificates):
        // "answer" sets what the next pickers choose — the identity at
        // `index`, or none (cancelled); "forget" drops this launch's
        // choices. Always the pickers so far and the sites remembered.
        guard Store.testing else { answer(["error": "clientcert only works on a --test run"]); return }
        let certificates = browser.webPermissions.certificates
        switch request["action"] as? String {
        case "answer": certificates.answerInTest = request["index"] as? Int
        case "forget": certificates.chosen.removeAll()
        default: break
        }
        answer(["asked": certificates.askedInTest, "chosen": certificates.chosen.keys.map { String($0.split(separator: " ").last ?? "") }.sorted(),
                "open": browser.prompts.certificateAsks.filter(\.open).count])
    }
}
