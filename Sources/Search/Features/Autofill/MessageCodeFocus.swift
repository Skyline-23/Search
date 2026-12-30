import Combine
import WebKit

/// One check while the field is focused, plus a synchronous answer for
/// AppKit each time it asks its text input client for the content type.
@MainActor
protocol MessageCodeFocus {
    func isCurrent(_ target: MessageCodeTarget, on page: PageView) -> Bool
    func trust(_ target: MessageCodeTarget, on page: PageView) -> AnyPublisher<Bool, Never>
}

@MainActor
struct TabCodeFocus: MessageCodeFocus {
    weak var browser: Browser?
    weak var tab: Tab?

    func isCurrent(_ target: MessageCodeTarget, on page: PageView) -> Bool {
        guard let browser, let tab, tab.delegate === browser else { return false }
        return browser.prefs.offersMessageCodes && !browser.isPopup && !tab.agent && !tab.shy &&
            browser.activeID == tab.id && tab.id == target.tab && tab.built === page &&
            page.url == target.page && tab.committed == target.page && tab.documentGeneration == target.document &&
            tab.codeFieldID == target.field && page.hasOnlySecureContent
    }

    func trust(_ target: MessageCodeTarget, on page: PageView) -> AnyPublisher<Bool, Never> {
        guard let host = target.page.host(), let trust = page.serverTrust else {
            return Just(false).eraseToAnyPublisher()
        }
        // The local certificate check only needs the chain and hostname.
        // A slow check must not keep a tab or its page alive.
        return Future { answer in
            Task {
                let valid = await MessageCodeTarget.trusts(trust, host: host)
                answer(.success(valid))
            }
        }.eraseToAnyPublisher()
    }
}

@MainActor
struct MessageCodeHint {
    let target: MessageCodeTarget
    let frame: WKFrameInfo
    let focus: any MessageCodeFocus

    func arm(on page: PageView) -> AnyPublisher<Bool, Never> {
        focus.trust(target, on: page)
            .first()
            .receive(on: DispatchQueue.main)
            .flatMap { [weak page] trusted -> AnyPublisher<Bool, Never> in
                guard trusted, let page, focus.isCurrent(target, on: page) else {
                    return Just(false).eraseToAnyPublisher()
                }
                return page.callResult("return !!window.__officeForms?.armCode(field);",
                                       arguments: ["field": target.field], in: frame)
                    .map { $0 as? Bool == true }.eraseToAnyPublisher()
            }
            .replaceEmpty(with: false)
            .eraseToAnyPublisher()
    }
}
