/// A distinct, stable Objective-C association key for each class.
/// Only the address is used. No allocation, shared table or mutable
/// byte is needed, and the attached object still belongs to its host.
func associatedObjectKey(_ type: AnyClass) -> UnsafeMutableRawPointer {
    Unmanaged.passUnretained(type as AnyObject).toOpaque()
}
