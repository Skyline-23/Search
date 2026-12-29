import WebKit

extension PageServices {
    /// `space`: the space the tab belongs to, when it is not the one on
    /// screen — a parked row made ahead of time (see Spaces.swift).
    /// `store`: a shy tab's own, for one opened from it — a link followed
    /// out of a private page is still signed in to whatever that page was.
    func configuration(shy: Bool = false, space: UUID? = nil, store: WKWebsiteDataStore? = nil) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        // The real store, not the ephemeral one: staying signed in between
        // launches is the difference between a browser and a preview pane. A
        // shy tab gets its own store, which exists only while it does — its own
        // cookies, its own sign-ins, and nothing left behind when it closes.
        // With spaces on, each space's tabs share a store of that space's.
        config.websiteDataStore = store ?? (shy ? .nonPersistent() : directory.store(for: space ?? directory.current))
        // A private tab's store is made right here and is in no list, so the
        // proxy is put on it here too, or a private tab alone would go direct.
        if shy {
            let own = config.websiteDataStore
            connections.proxy(own, profile: directory.profile(of: space ?? directory.current))
        }
        // Web notifications go through the store (see Notifications.swift);
        // a private tab's is left without, and a page there is refused.
        if !shy { connections.notifications(config.websiteDataStore) }
        processes.configure(config)
        // A test run's pretend camera and microphone (see ExtensionCapture).
        if #available(macOS 15.4, *), Store.testing { ExtensionCapture.mockDevices(config.preferences) }
        // Chrome extensions see every page but a private one, unless Settings
        // › Extensions lets one in, and WebKit then lets in only that one.
        // The controller has to be there when the view is made; it can't be
        // added after.
        if #available(macOS 15.4, *) {
            let id = space.map(directory.profile(of:))
                ?? store.flatMap(directory.profile(of:))
                ?? store?.identifier.map(directory.profile(of:))
                ?? directory.profile(of: directory.current)
            extensions.attach(config, profile: id, shy: shy)
        }
        // Left alone, WKWebView says only "AppleWebKit … (KHTML, like Gecko)" —
        // no browser, no version. Google reads that as something it doesn't
        // recognise and serves the stripped-back page from a decade ago:
        // no side panel, no dark mode, none of the modern tabs. Naming a
        // version turns it into the same string Safari sends, and the modern
        // page comes back.
        config.applicationNameForUserAgent = Web.userAgentName
        config.allowsAirPlayForMediaPlayback = true
        // Off by default on macOS, which is why a full-screen button on a video
        // did nothing at all: the page asks, and WebKit refuses without a word.
        config.preferences.isElementFullscreenEnabled = true
        // WebKit's synchronous popup check rejects async POST sign-ins.
        // The UI delegate instead consumes a recent trusted interaction
        // recorded in Search's isolated world (see PopupGesture.swift).
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        // Sound waits for a click, as everywhere; video too when Settings
        // says videos wait (Never Auto-Play, in Safari's words).
        config.mediaTypesRequiringUserActionForPlayback = playback
        PrivacySignal.apply(to: config, on: prefs.sendsPrivacySignal, shy: shy)
        ClickIDs.apply(to: config.preferences, on: prefs.removesClickIDs, shy: shy)
        HTTPSFirst.apply(to: config, on: prefs.triesHTTPSFirst)
        // Answers nothing but a site let reach this Mac's servers; it can't
        // be added once the view is made.
        config.setURLSchemeHandler(connections.servers, forURLScheme: LocalServers.scheme)
        if Store.testing, !Store.measuring { config.preferences.inactiveSchedulingPolicy = .none }
        Web.systemAndWebFonts(config.preferences)
        Web.inspector(config.preferences)
        Web.backspaceStays(config.preferences, settings: settings)
        Web.tabLinks(config.preferences, settings: settings)
        NativePiP.allow(config.preferences, on: prefs.allowsSystemPiP)
        return config
    }

    /// What a page may not play until it is clicked or a key pressed, as
    /// Settings › Auto-play says: sound (Stop Media with Sound), video as
    /// well (Never Auto-Play), or nothing (Allow All Auto-Play).
    var playback: WKAudiovisualMediaTypes {
        if settings.bool(forKey: Preferences.waitsKey) { return .all }
        return settings.bool(forKey: Preferences.soundKey) ? [] : .audio
    }
}
