import WebKit

/// WebKit copies a C callback table, but does not retain its clientInfo.
/// Tie the table to the pool that owns the manager and keep the app weak.
/// The associated object is only for lifetime. Callbacks receive their own
/// client pointer directly and never look up a service in a registry.
@MainActor
package final class WebKitProvider<Owner: AnyObject> {
    package private(set) weak var owner: Owner?
    package private(set) weak var pool: WKProcessPool?
    private let storage: UnsafeMutableRawPointer
    package var table: UnsafeRawPointer { UnsafeRawPointer(storage) }

    package init(_ owner: Owner, in pool: WKProcessPool, version: Int32, callbacks: [UnsafeRawPointer]) {
        self.owner = owner
        self.pool = pool
        let stride = MemoryLayout<UnsafeRawPointer>.stride
        let size = (2 + callbacks.count) * stride
        storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: stride)
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        let info = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
        storage.storeBytes(of: version, as: Int32.self)
        storage.storeBytes(of: info, toByteOffset: stride, as: UnsafeRawPointer.self)
        for (index, callback) in callbacks.enumerated() {
            storage.storeBytes(of: callback, toByteOffset: (2 + index) * stride, as: UnsafeRawPointer.self)
        }
        objc_setAssociatedObject(pool, info, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    isolated deinit { storage.deallocate() }

    package nonisolated static func client(_ info: UnsafeRawPointer?) -> WebKitProvider? {
        guard let info else { return nil }
        return Unmanaged<WebKitProvider>.fromOpaque(info).takeUnretainedValue()
    }
}
