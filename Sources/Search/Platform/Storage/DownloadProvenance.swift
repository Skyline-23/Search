import CoreServices
import Foundation

enum DownloadProvenance {
    /// A file written here from a page (the PDF bar's download, Save Page
    /// As…) marked as downloaded: macOS checks it when it is first opened,
    /// as any other. No address goes with it, so a private page's says no
    /// more than an ordinary one's.
    ///
    /// A download's too, with `source`: WebKit marks it, but with no app's
    /// name and as a sandboxed app's file, so macOS said "created by the app
    /// (null)" on opening it, and Get Info had no Where from (#1731). Its
    /// mark is kept, given Search's name and a web download's kind, and the
    /// address goes in Where from. Not in the mark itself: macOS keeps no
    /// address handed to it there.
    static func mark(_ file: URL, from source: URL? = nil) {
        var file = file
        var properties = (try? file.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties ?? [:]
        properties[kLSQuarantineAgentNameKey as String] = "Search"
        properties[kLSQuarantineTypeKey as String] = kLSQuarantineTypeWebDownload as String
        var values = URLResourceValues()
        values.quarantineProperties = properties
        try? file.setResourceValues(values)
        guard let address = Keep.address(of: source),
              let list = try? PropertyListSerialization.data(fromPropertyList: [address], format: .binary, options: 0)
        else { return }
        file.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = list.withUnsafeBytes { setxattr(path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, list.count, 0, 0) }
        }
    }
}
