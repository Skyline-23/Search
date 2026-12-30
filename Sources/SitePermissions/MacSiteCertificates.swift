import SecurityInterface

package struct MacSiteCertificates: SiteCertificates {
    package init() {}

    package func isTrusted(_ trust: SecTrust) async -> Bool {
        await withCheckedContinuation { answer in
            // Security requires the caller and its callback to use the
            // same queue. On a start error no callback will be delivered.
            let status = SecTrustEvaluateAsyncWithError(trust, .main) { _, ok, _ in
                answer.resume(returning: ok)
            }
            if status != errSecSuccess { answer.resume(returning: false) }
        }
    }

    package func show(_ trust: SecTrust, in window: NSWindow) {
        SFCertificatePanel.shared().beginSheet(
            for: window, modalDelegate: nil, didEnd: nil, contextInfo: nil, trust: trust, showGroup: false
        )
    }
}
