# 0001: Foundations

Status: accepted, 2026-12-26

- **Native iOS, SwiftUI, Swift 6, iOS 26 minimum, no dependencies.** One app target, one unit test target and one UI test target. The minimum was iOS 17 until [0008](0008-ios-26-paging-and-ui-tests.md). Layers are folders, not packages, until there is a reason to split them.
- **Xcode synchronized folders.** New files join their target automatically, with no project file edits.
- **English source strings, Spanish translation** in the string catalog.
- **Invented test data.** Usage records are personal, so fixtures reproduce the shape of real captures but not their contents.
