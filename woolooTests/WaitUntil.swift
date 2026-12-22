import Foundation
import XCTest

/// Waits until `condition` holds, looking again every `interval` seconds, and returns at once when it does. When the time runs out the
/// test fails at the line that called. The condition runs on the caller's actor, which is free between two looks.
///
/// The time is counted in looks, not on the clock, so a runner that stalls doesn't use it up. Write a loop of your own only
/// when it does something else in each turn: `for _ in 0..<300 where !condition() { sleep }` looks like this, but asks for the condition in every
/// turn that is left once it holds, which took 15 s when the condition ran git.
@discardableResult
func waitUntil(_ description: String = "the condition", seconds: Double = 15, every interval: Double = 0.01,
               isolation: isolated (any Actor)? = #isolation, file: StaticString = #filePath, line: UInt = #line,
               _ condition: () throws -> Bool) async rethrows -> Bool {
    for _ in 0..<Int((seconds / interval).rounded()) {
        if try condition() { return true }
        try? await Task.sleep(for: .seconds(interval))
    }
    if try condition() { return true }
    XCTFail("Waited \(seconds) s for: \(description)", file: file, line: line)
    return false
}

/// `waitUntil` for a test that isn't async: it blocks its thread between two looks.
@available(*, noasync)
@discardableResult
func waitUntilBlocking(_ description: String = "the condition", seconds: Double = 15, every interval: Double = 0.01,
                       file: StaticString = #filePath, line: UInt = #line, _ condition: () throws -> Bool) rethrows -> Bool {
    for _ in 0..<Int((seconds / interval).rounded()) {
        if try condition() { return true }
        Thread.sleep(forTimeInterval: interval)
    }
    if try condition() { return true }
    XCTFail("Waited \(seconds) s for: \(description)", file: file, line: line)
    return false
}
