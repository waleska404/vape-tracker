# 0001: Foundations

Status: accepted, 2026-12-26

- **Native iOS, SwiftUI, Swift 6, iOS 17 minimum, no dependencies.** One app target and one unit test target. Layers are folders, not packages, until there is a reason to split them.
- **Xcode synchronized folders.** New files join their target automatically, with no project file edits.
- **English source strings, Spanish translation** in the string catalog.
- **Invented test data.** Usage records are personal, so fixtures reproduce the shape of real captures but not their contents.
