import Foundation

enum YouTubeRules {
    /// Shield's rules for YouTube: where its player reports ads and fetches
    /// them, never the video. Each path is anchored on YouTube's own hosts;
    /// Google's ad hosts that are third parties on YouTube are already in
    /// Shield's list (doubleclick.net, googlesyndication.com…).
    static let paths = [
        "/api/stats/ads", "/pagead/", "/ptracking", "/get_midroll_info",
        "/youtubei/v1/player/ad_break", "/pcs/activeview",
    ]

    /// The ads YouTube puts in its own pages rather than in the player:
    /// the home grid's sponsored tiles, the masthead banner, the promoted
    /// cards in search results and beside a video (#1460). Each is a
    /// custom element YouTube only uses for an ad, matched by name, so a
    /// regular video tile never is. A sponsored tile is a normal grid cell
    /// (ytd-rich-item-renderer) holding an ad slot: the cell is hidden with
    /// it, so the grid closes up instead of keeping an empty hole. A
    /// section is hidden only for the banner it holds as its own content.
    /// The same names EasyList and uBlock Origin hide on youtube.com.
    static let tiles = [
        "ytd-rich-item-renderer:has(> #content > ytd-ad-slot-renderer)",
        "ytd-rich-item-renderer:has(ytd-ad-slot-renderer)",
        "ytd-rich-section-renderer:has(> #content > ytd-statement-banner-renderer)",
        "ytd-ad-slot-renderer", "ytd-in-feed-ad-layout-renderer", "ytd-display-ad-renderer",
        "ytd-promoted-sparkles-web-renderer", "ytd-promoted-video-renderer",
        "ytd-compact-promoted-video-renderer", "ytd-search-pyv-renderer",
        "ytd-banner-promo-renderer", "ytd-statement-banner-renderer",
        "ytd-video-masthead-ad-v3-renderer", "#masthead-ad",
        "ytd-companion-slot-renderer", "ytd-action-companion-ad-renderer",
        "ytd-player-legacy-desktop-watch-ads-renderer",
        // m.youtube.com's names for the same.
        "ytm-rich-item-renderer:has(> ad-slot-renderer)", "ad-slot-renderer",
        "ytm-promoted-sparkles-web-renderer", "ytm-companion-ad-renderer",
    ]

    static func filter(path: String) -> String {
        "^https?://([^/]+\\.)?youtube\\.com" + path.replacingOccurrences(of: ".", with: "\\.")
    }

    static func rules(sites: [String]) -> [[String: Any]] {
        var rules: [[String: Any]] = paths.map { path in
            ["trigger": ["url-filter": filter(path: path)], "action": ["type": "block"]]
        }
        // The player's quality reports for an ad, never the video's own.
        rules.append([
            "trigger": ["url-filter": "^https?://([^/]+\\.)?youtube\\.com/api/stats/qoe\\?.*adformat="],
            "action": ["type": "block"],
        ])
        // Google's own ad paths and the video ads SDK, only from YouTube's
        // pages: other sites' players may need the SDK to play at all.
        let youtube = ["*youtube.com", "*youtube-nocookie.com"]
        for filter in ["^https?://([^/]+\\.)?google\\.com/pagead/", "^https?://imasdk\\.googleapis\\.com/"] {
            rules.append([
                "trigger": ["url-filter": filter, "if-domain": youtube],
                "action": ["type": "block"],
            ])
        }
        // YouTube's own blocker test, a one-line script that sets
        // google_ad_status: let through in YouTube's own frames, including
        // embedded players on third-party sites (if-domain only checks the
        // main frame's host, #1752).
        // The host alone: no user name or password before it
        // (https://youtube.com:x@other.example/), and only a port after it.
        let youtubeFrames = [
            "^https?://([^/:@?#]+\\.)?youtube\\.com(:[0-9]+)?/",
            "^https?://([^/:@?#]+\\.)?youtube-nocookie\\.com(:[0-9]+)?/",
        ]
        rules.append([
            "trigger": [
                "url-filter": "^https?://static\\.doubleclick\\.net/instream/ad_status\\.js",
                "if-frame-url": youtubeFrames,
            ],
            "action": ["type": "ignore-previous-rules"],
        ])
        // The sponsored tiles and banners in YouTube's own pages.
        rules.append([
            "trigger": ["url-filter": ".*", "if-domain": sites],
            "action": ["type": "css-display-none", "selector": tiles.joined(separator: ", ")],
        ])
        return rules
    }
}
