import Foundation

// Enough of Combine and SwiftUI for the models that publish their state; nothing observes them here.

protocol ObservableObject: AnyObject {}

@propertyWrapper
struct Published<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}

enum AccessibilityNotification {
    struct Announcement {
        init(_ text: String) {}
        func post() {}
    }
}
