import SwiftUI

/// The Command Line Tools toolchain ships without the `SwiftUIMacros` compiler plugin,
/// so the macOS 26+ SDK's `@State` macro (which declares the `State` property wrapper as
/// an attached macro) cannot be expanded by `swift build` alone.
///
/// `SwiftUI.State` itself is still a regular, fully supported property wrapper, so we
/// alias it under a different name to use it directly as an attribute.
typealias AuraState = SwiftUI.State
