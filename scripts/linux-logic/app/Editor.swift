/// The change bar of the editor's gutter, as the vendored CodeEditSourceEditor declares it. Its view needs AppKit.
enum GutterView {
    struct LineChange: Equatable {
        enum Kind: Equatable { case added, modified, deleted }
        var line: Int
        var count: Int
        var kind: Kind
        var isStaged: Bool
    }
}
