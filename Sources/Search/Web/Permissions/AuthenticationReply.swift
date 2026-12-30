import EventDelivery
import Foundation

typealias AuthenticationReply = PageReply<(URLSession.AuthChallengeDisposition, URLCredential?)>

extension PageReply where Value == (URLSession.AuthChallengeDisposition, URLCredential?) {
    func answer(_ disposition: URLSession.AuthChallengeDisposition, _ credential: URLCredential? = nil) {
        answer((disposition, credential))
    }
}
