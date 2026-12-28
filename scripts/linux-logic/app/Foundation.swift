import Foundation

// What Apple's Foundation, SwiftUI and Darwin have and Linux lacks, as far as the compiled sources use it.

func autoreleasepool<R>(invoking body: () throws -> R) rethrows -> R { try body() }

let RENAME_EXCL: UInt32 = 1  // RENAME_NOREPLACE
let RENAME_SWAP: UInt32 = 2  // RENAME_EXCHANGE

@_silgen_name("renameat2")
private func renameat2(_: Int32, _: UnsafePointer<CChar>, _: Int32, _: UnsafePointer<CChar>, _: UInt32) -> Int32

func renameatx_np(_ from: Int32, _ old: UnsafePointer<CChar>, _ to: Int32, _ new: UnsafePointer<CChar>, _ flags: UInt32) -> Int32 {
    renameat2(from, old, to, new, flags)
}

extension Array {
    /// SwiftUI's.
    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moved = source.map { self[$0] }
        let target = destination - source.count(in: 0..<destination)
        for index in source.reversed() { remove(at: index) }
        insert(contentsOf: moved, at: target)
    }
}

extension FileManager {
    func trashItem(at url: URL, resultingItemURL: UnsafeMutablePointer<NSURL?>?) throws {
        throw CocoaError(.featureUnsupported)
    }
}

/// Its text is not Apple's: only that there is one can be tested here.
final class RelativeDateTimeFormatter {
    enum UnitsStyle { case full, spellOut, short, abbreviated }
    enum DateTimeStyle { case numeric, named }
    var unitsStyle = UnitsStyle.full
    var dateTimeStyle = DateTimeStyle.numeric
    var locale: Locale! = .current
    var calendar: Calendar! = .current
    func localizedString(for date: Date, relativeTo reference: Date) -> String {
        "\(Int(reference.timeIntervalSince(date))) seconds ago"
    }
}

func ignoreSIGPIPE() -> Bool {
    signal(SIGPIPE, SIG_IGN)
    return true
}

extension NSDictionary {
    /// On Linux the one for `[AnyHashable: Any]` finds a nested dictionary or array different from itself. This overload
    /// is what the sources get for the `[String: Any]` they compare. Strings are equal by their UTF-16, as Apple's are:
    /// Swift's `==` takes a composed and a decomposed "é" for the same.
    func isEqual(to other: [String: Any]) -> Bool {
        func same(_ a: Any, _ b: Any) -> Bool {
            if let a = a as? [String: Any], let b = b as? [String: Any] {
                return a.count == b.count && a.allSatisfy { key, value in
                    b.index(forKey: key).map { b[$0].key.utf16.elementsEqual(key.utf16) && same(value, b[$0].value) } ?? false
                }
            }
            if let a = a as? [Any], let b = b as? [Any] { return a.count == b.count && zip(a, b).allSatisfy(same) }
            if a is NSNull || b is NSNull { return a is NSNull && b is NSNull }
            if let a = a as? String, let b = b as? String { return a.utf16.elementsEqual(b.utf16) }
            if let a = a as? NSNumber, let b = b as? NSNumber { return a == b }
            return false
        }
        return same(self as? [String: Any] ?? [:], other)
    }
}

extension NSString {
    /// Linux's stops the program for a name without a "/" (Swift 6.4).
    var deletingLastPathComponent: String { standInParentFolder(of: self as String) }
}

func standInParentFolder(of path: String) -> String {
    var path = Substring(path)
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    guard let slash = path.lastIndex(of: "/") else { return "" }
    path = path[..<slash]
    while path.hasSuffix("/") { path.removeLast() }
    return path.isEmpty ? "/" : String(path)
}
