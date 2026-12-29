import WebKit

extension Browser {
    @discardableResult
    func hidePicked(_ veil: Veil, in tab: Tab) -> Task<Void, Never>? {
        guard let host = curtain.host(of: tab.address) else { return nil }
        let checked: Veil
        if tab.shy {
            // Never write private choices to the site's saved rules.
            tab.passingVeils.append(veil)
            tab.applyVeils(curtain.css(on: host) + tab.passingCSS)
            checked = veil
        } else {
            curtain.hide(veil, on: host)
            reveil(host)
            // Re-picking a selector keeps the original saved rule.
            checked = curtain.veils(on: host).first { $0.selector == veil.selector } ?? veil
        }

        let document = tab.documentGeneration
        // Let WebKit apply the stylesheet before checking the result (#1270).
        // A late answer must never remove a newer edit to the same selector.
        return Task { [weak self, weak tab, weak page = tab.built] in
            let visible = await page?.stillShows(veil.target) ?? false
            guard !Task.isCancelled, let self, let tab, tab.built === page, tab.documentGeneration == document,
                  tab.delegate === self else { return }
            if tab.shy {
                guard tab.passingVeils.contains(checked) else { return }
                guard visible else { return announce("Hidden on this page — ⌘Z puts it back") }
                tab.passingVeils.removeAll { $0 == checked }
                tab.applyVeils(curtain.css(on: host) + tab.passingCSS)
            } else {
                guard curtain.veils(on: host).contains(checked) else { return }
                guard visible else { return announce("Hidden — ⌘Z puts it back") }
                curtain.restore(checked, on: host)
                reveil(host)
            }
            announce(Self.keptOnScreen)
        }
    }

    func reshapePicked(_ veil: Veil, in tab: Tab) {
        guard let host = curtain.host(of: tab.address) else { return }
        let done = veil.shape?.resized == true ? "Resized" : "Moved"
        // A private tab writes nothing down: changed on this page only.
        if tab.shy {
            guard let list = Curtain.reshaped(veil, in: tab.passingVeils) else { return }
            tab.passingVeils = list
            tab.applyVeils(curtain.css(on: host) + tab.passingCSS)
            return announce(done + " on this page only. ⌘Z puts it back")
        }
        curtain.shape(veil, on: host)
        reveil(host)
        announce(done + ", kept for this site. ⌘Z puts it back")
    }
}

extension WKWebView {
    /// Whether what `selector` names is still on screen once the stylesheet
    /// is worn: the page can keep a thing there with its own
    /// `style="… !important"`, and "Hidden" was said of it all the same
    /// (#1270). Asked after `applyVeils`, which the page runs first. Nothing
    /// matching is not "still there".
    func stillShows(_ selector: String) async -> Bool {
        let visible = try? await callAsyncJavaScript("""
            try {
              var el = document.querySelector(selector);
              return !!el && getComputedStyle(el).display !== 'none';
            } catch (e) { return false; }
            """, arguments: ["selector": selector], contentWorld: Web.world)
        return visible as? Bool ?? false
    }
}
