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

    /// True while the main window's titlebar and traffic lights are hidden in real full screen
    /// (either via `.borderless` mode or `hideTitlebar = true`).
    public private(set) var isMainWindowTitlebarHidden = false

    private init() {}

    internal func update(isMainFullScreen: Bool, hasNotch: Bool, isTitlebarHidden: Bool) {
        if isMainWindowFullScreen != isMainFullScreen {
            isMainWindowFullScreen = isMainFullScreen
        }
        let avoid = isMainFullScreen && hasNotch
        if avoidsNotchInToolbar != avoid {
            avoidsNotchInToolbar = avoid
        }
        if isMainWindowTitlebarHidden != isTitlebarHidden {
            isMainWindowTitlebarHidden = isTitlebarHidden
        }
    }
}
