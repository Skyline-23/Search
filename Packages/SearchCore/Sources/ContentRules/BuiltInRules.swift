import Foundation

/// The same ordered list is used for first launch, cached WebKit stores
/// and local fixtures. It has no dependency on a browser, defaults or UI.
public struct BuiltInRules: Sendable, Equatable {
    public let youtube: [String]
    public let soundCloud: [String]
    public let reddit: [String]

    public init(youtubeHosts: [String] = [], soundCloudHosts: [String] = [], redditHosts: [String] = []) {
        youtube = ["*youtube.com"] + youtubeHosts.map { "*" + $0 }
        soundCloud = ["*soundcloud.com"] + soundCloudHosts.map { "*" + $0 }
        reddit = ["*reddit.com"] + redditHosts.map { "*" + $0 }
    }

    /// The bytes are also the cache key. Preserve rule order and sort
    /// dictionary keys independently of this process's hash seed.
    public func encoded() throws -> Data {
        var rules: [[String: Any]] = Self.unwanted.map { domain in
            return [
                "trigger": [
                    "url-filter": Self.networkFilter(for: domain),
                    "load-type": ["third-party"],
                ],
                "action": ["type": "block"],
            ]
        }
        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": ["type": "css-display-none", "selector": Self.slots.joined(separator: ", ")],
        ])
        // YouTube's ad reports and ad paths (see YouTubeRules.swift).
        rules += YouTubeRules.rules(sites: youtube)
        // SoundCloud's audio ads and banner boxes (see SoundCloudAds.swift).
        rules += SoundCloudAds.rules(sites: soundCloud)
        rules += Self.slotsBySite.map { entry in
            [
                "trigger": ["url-filter": ".*", "if-domain": entry.sites],
                "action": ["type": "css-display-none", "selector": entry.selector],
            ]
        }

        rules.append([
            "trigger": ["url-filter": ".*", "if-domain": reddit],
            "action": ["type": "css-display-none", "selector": Self.redditSlots.joined(separator: ", ")],
        ])

        return try JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
    }

    public static func networkFilter(for domain: String) -> String {
        let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
        // WebKit's canonical HTTP URLs end the host with a port or a slash.
        return "^https?://([^/]+\\.)?\(escaped)[:/]"
    }

    /// Third parties whose only job is to watch or to sell. First-party
    /// requests are untouched: a site's own scripts are the site.
    private static let unwanted = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com",
        "googletagservices.com", "google-analytics.com", "googletagmanager.com",
        "adservice.google.com", "amazon-adsystem.com", "adnxs.com", "adsrvr.org",
        "criteo.com", "criteo.net", "taboola.com", "outbrain.com",
        "rubiconproject.com", "pubmatic.com", "openx.net", "casalemedia.com",
        "smartadserver.com", "sharethrough.com", "indexww.com", "bidswitch.net",
        "33across.com", "teads.tv", "moatads.com", "adroll.com",
        "scorecardresearch.com", "quantserve.com", "chartbeat.com",
        "hotjar.com", "mouseflow.com", "fullstory.com", "clarity.ms",
        "mixpanel.com", "amplitude.com", "segment.com", "segment.io",
        "branch.io", "appsflyer.com", "adjust.com", "analytics.tiktok.com",
        "connect.facebook.net", "ads-twitter.com", "analytics.twitter.com",
        // Playwire's ad stack and the scripts that come with it to bring ads
        // back past a blocker, or to see one (albumoftheyear.org): each a
        // whole-domain block in EasyList, as the beacon is in EasyPrivacy.
        "intergient.com", "btloader.com", "ad-delivery.net", "mentorsticks.com",
        "dns-finder.com", "confiant-integrations.net", "cloudflareinsights.com",
        // RaiPlay's display and video ads (ad.sxp.smartclip.net, drawn in
        // its s7p_ frames) and Nielsen's audience measurement: a
        // whole-domain block in EasyList and EasyPrivacy respectively.
        "smartclip.net", "imrworldwide.com",
    ]

    /// The few slots that are reliably an advertisement and nothing else. Kept
    /// deliberately short — a generous cosmetic list is how a blocker starts
    /// eating the page it was meant to clean.
    ///
    /// The second half are the boxes a site keeps open for the ad while it
    /// loads: with the ad blocked they stay, empty, a banner's height of
    /// nothing (#159). Each is a whole class name from EasyList's generic
    /// hiding list, matched as a whole word: an element whose class is
    /// `ad-slot` goes, one whose class merely contains "ad" stays.
    private static let slots = [
        ".adsbygoogle", "ins.adsbygoogle", "[id^=\"google_ads_\"]",
        "[id^=\"div-gpt-ad\"]", "[id^=\"taboola-\"]", "#taboola-below-article",
        "iframe[src*=\"doubleclick.net\"]", "iframe[src*=\"googlesyndication\"]",
        "iframe[src*=\"amazon-adsystem\"]",
        ".ad-slot", ".ad-slot-container", ".top-banner-ad-container",
        ".ad-leaderboard", ".ad-billboard", ".ad-giga", ".ad-mpu", ".ad-mrec",
        ".ad-unit", ".adunit", ".adslot", ".dfp-ad", ".gpt-ad", ".w_ad",
    ]

    /// Slots with names too plain, or too much a site's own, to hide
    /// everywhere — AS and El País call theirs just `.ad` — hidden only on
    /// the sites EasyList's own site rules hide them on.
    private static let slotsBySite: [(sites: [String], selector: String)] = [
        (["*as.com", "*elpais.com"], ".ad"),
        (["*theguardian.com"], ".top-fronts-banner-ad-container"),
        (["*independent.co.uk", "*the-independent.com"], "#billboard-wrapper"),
        (["*cnn.com"], ".ad-slot-header__wrapper"),
        (["*albumoftheyear.org"], ".headerAd, .homePageAdSquare"),
    ]

    /// Reddit's own promoted posts: custom elements the page puts straight
    /// in its light DOM (the feed, a post's comments, the sidebar), so a
    /// plain hiding rule reaches them. Only reddit.com; a normal post is a
    /// `shreddit-post`, never one of these. Test runs can add a local
    /// stand-in for Reddit (`test.redditHosts`).
    private static let redditSlots = [
        "shreddit-ad-post", "shreddit-comments-page-ad", "shreddit-sidebar-ad",
        "shreddit-dynamic-ad-link", "comment-tree-ad", ".promotedlink",
    ]
}
