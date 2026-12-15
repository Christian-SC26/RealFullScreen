import AppKit

/// Visibility behavior for the macOS menu bar or Dock while a window is in real full screen.
public enum BarDisplayMode: String, Sendable, CaseIterable, Codable, Identifiable {
    case hide
    case hover
    case show

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .hide: return "Hide"
        case .hover: return "Hover"
        case .show: return "Show"
        }
    }

    /// Integer encoding used by C/FFI injection entry points (`0 = hide`, `1 = hover`, `2 = show`).
    public var rawInt: Int32 {
        switch self {
        case .hide: return 0
        case .hover: return 1
        case .show: return 2
        }
    }

    public init?(rawInt: Int32) {
        switch rawInt {
        case 0: self = .hide
        case 1: self = .hover
        case 2: self = .show
        default: return nil
        }
    }

    public init?(parsing raw: String?) {
        switch raw?.lowercased() {
        case "hide": self = .hide
        case "hover", "autohide": self = .hover
        case "show": self = .show
        default: return nil
        }
    }
}

/// Custom titles for the application's View -> Enter/Exit Full Screen menu item.
public struct MenuItemTitles: Sendable, Equatable {
    public var enter: String
    public var exit: String

    public init(enter: String, exit: String) {
        self.enter = enter
        self.exit = exit
    }

    public static let english = MenuItemTitles(
        enter: "Enter Full Screen",
        exit: "Exit Full Screen"
    )

    public static let russian = MenuItemTitles(
        enter: "Перейти в полноэкранный режим",
        exit: "Выйти из полноэкранного режима"
    )
}

/// Presentation strategy used when a window enters real full screen.
public enum RealFullScreenMode: String, Sendable, CaseIterable, Codable, Identifiable {
    /// Keeps the window `.titled` and `.resizable` so macOS traffic lights remain available;
    /// uses AppKit hooks to square window corners and suppress edge-resize cursors.
    case titled
    /// Switches the window to `.borderless` (game-style full screen): square corners, no edge
    /// resize, and 100% public AppKit APIs when paired with `RealFullScreenWindow`.
    case borderless

    public var id: String { rawValue }
}

/// Global configuration controlling how `RealFullScreen` manages system chrome and title bars.
public struct RealFullScreenConfiguration: Sendable, Equatable {
    public var mode: RealFullScreenMode
    public var menuBar: BarDisplayMode
    public var dock: BarDisplayMode
    public var hideTitlebar: Bool
    public var menuItemTitles: MenuItemTitles?
    public var debugLogging: Bool

    public init(
        mode: RealFullScreenMode = .titled,
        menuBar: BarDisplayMode = .hide,
        dock: BarDisplayMode = .hide,
        hideTitlebar: Bool = false,
        menuItemTitles: MenuItemTitles? = nil,
        debugLogging: Bool = false
    ) {
        self.mode = mode
        self.menuBar = menuBar
        self.dock = dock
        self.hideTitlebar = hideTitlebar
        self.menuItemTitles = menuItemTitles
        self.debugLogging = debugLogging
    }

    /// Whether the `menuBar`/`dock` pair is accepted by AppKit without fallback.
    /// AppKit throws `NSInvalidArgumentException` if `.hideMenuBar` is requested without `.hideDock`.
    public var isValidMenuBarDockPair: Bool {
        !(menuBar == .hide && dock != .hide)
    }

    /// AppKit `NSApplication.PresentationOptions` corresponding to `menuBar` and `dock`.
    public var presentationOptions: NSApplication.PresentationOptions {
        Self.presentationOptions(menuBar: menuBar, dock: dock)
    }

    /// Computes valid `NSApplication.PresentationOptions` for a menu bar / Dock pair.
    public static func presentationOptions(
        menuBar: BarDisplayMode,
        dock: BarDisplayMode
    ) -> NSApplication.PresentationOptions {
        var opts: NSApplication.PresentationOptions = []
        switch (menuBar, dock) {
        case (.hide, .hide), (.hide, .hover), (.hide, .show):
            // AppKit throws NSInvalidArgumentException if .hideMenuBar is used without .hideDock.
            opts.insert([.hideMenuBar, .hideDock])
        case (.hover, .hide):
            opts.insert([.autoHideMenuBar, .hideDock])
        case (.hover, .hover):
            opts.insert([.autoHideMenuBar, .autoHideDock])
        case (.hover, .show):
            opts.insert(.autoHideMenuBar)
        case (.show, .hide):
            opts.insert(.hideDock)
        case (.show, .hover):
            opts.insert(.autoHideDock)
        case (.show, .show):
            break
        }
        return opts
    }
}
