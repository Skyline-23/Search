import Darwin

enum LocalSocket {
    /// A dispatch source only promises that some work may be ready. On
    /// the main queue a blocking accept, read or write could stall the UI.
    /// The caller still owns the descriptor when configuration fails.
    static func makeNonblocking(_ fd: Int32) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        return flags != -1 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
    }
}
