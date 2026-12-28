import Foundation

// `CoreSessionBackend` keeps these for the terminals a window shows, which need the terminal engine.

final class CoreImageStoreBox: @unchecked Sendable {}

final class HeldTerminalInputs: @unchecked Sendable {
    var times = HeldTerminalInputTimes()
}
