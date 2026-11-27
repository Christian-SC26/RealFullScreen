import Observation

/// Observable full-screen state for SwiftUI views (e.g. moving centered `.principal` toolbar
/// items out from behind the MacBook camera notch while the main window covers the full display).
@Observable
@MainActor
public final class RealFullScreenState {
    public static let shared = RealFullScreenState()

    /// True while a managed titled window (the main app window) is in real full screen.
    public private(set) var isMainWindowFullScreen = false

    /// True when the main window is in real full screen on a display with a camera notch.
    public private(set) var avoidsNotchInToolbar = false

    private init() {}

    internal func update(isMainFullScreen: Bool, hasNotch: Bool) {
        if isMainWindowFullScreen != isMainFullScreen {
            isMainWindowFullScreen = isMainFullScreen
        }
        let avoid = isMainFullScreen && hasNotch
        if avoidsNotchInToolbar != avoid {
            avoidsNotchInToolbar = avoid
        }
    }
}
