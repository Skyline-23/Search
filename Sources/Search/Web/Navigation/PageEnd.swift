import Foundation

/// A page's process dying again and again: made again twice a minute at
/// most, then left as it is. Without a limit, a page that takes its process
/// down as it loads reloads for ever. Tabs and the side panel's website go
/// by the same rule.
struct CrashCount {
    private var times: [Date] = []

    /// One more death. Answers whether making the page again is still worth it.
    mutating func another(at now: Date = Date()) -> Bool {
        times = times.filter { now.timeIntervalSince($0) < 60 } + [now]
        return times.count <= 2
    }

    var gaveUp: Bool { times.count > 2 }
}

/// Why WebKit says a page's process went away: its private
/// `_WKProcessTerminationReason`, given to
/// `_webView:webContentProcessDidTerminateWithReason:` (see Dialogs.swift).
/// `unknown` is a WebKit that gives no reason, through the public callback.
enum PageEnd: Int {
    case unknown = -1
    case memory = 0
    case processor = 1
    case asked = 2
    case crash = 3

    init(webKit reason: Int) { self = PageEnd(rawValue: reason) ?? .crash }

    /// For the log: what to look for there the next time a page gives up.
    var name: String {
        switch self {
        case .unknown: return "no reason given"
        case .memory: return "memory limit"
        case .processor: return "CPU limit"
        case .asked: return "on request"
        case .crash: return "crash"
        }
    }

    /// Over the page, once it has stopped being made again.
    var message: String {
        switch self {
        case .memory: return "This page kept running out of memory."
        default: return "This page kept crashing."
        }
    }
}
