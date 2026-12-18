import AppKit
import Observation

/// Visibility behavior for the macOS menu bar or Dock while a window is in real full screen.
public enum BarDisplayMode: String, Sendable, CaseIterable, Codable, Identifiable {
    case hide
    case hover
    case show

    public var id: String { rawValue }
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

/// Global configuration controlling system menu bar and Dock visibility in borderless full screen.
public struct RealFullScreenConfiguration: Sendable, Equatable {
    public var menuBar: BarDisplayMode
    public var dock: BarDisplayMode
    public var menuItemTitles: MenuItemTitles?
    public var debugLogging: Bool

    public init(
        menuBar: BarDisplayMode = .hide,
        dock: BarDisplayMode = .hide,
        menuItemTitles: MenuItemTitles? = nil,
        debugLogging: Bool = false
    ) {
        self.menuBar = menuBar
        self.dock = dock
        self.menuItemTitles = menuItemTitles
        self.debugLogging = debugLogging
    }

    /// AppKit throws `NSInvalidArgumentException` if `.hideMenuBar` is requested without `.hideDock`.
    public var isValidMenuBarDockPair: Bool {
        !(menuBar == .hide && dock != .hide)
    }

    public var presentationOptions: NSApplication.PresentationOptions {
        Self.presentationOptions(menuBar: menuBar, dock: dock)
    }

    public static func presentationOptions(
        menuBar: BarDisplayMode,
        dock: BarDisplayMode
    ) -> NSApplication.PresentationOptions {
        var opts: NSApplication.PresentationOptions = []
        switch (menuBar, dock) {
        case (.hide, .hide), (.hide, .hover), (.hide, .show):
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

/// Observable full-screen state for SwiftUI views.
@Observable
@MainActor
public final class RealFullScreenState {
    public static let shared = RealFullScreenState()

    public private(set) var isMainWindowFullScreen = false
    public private(set) var avoidsNotchInToolbar = false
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

/// Public-API `NSWindow` subclass for App Store–safe `.borderless` real full screen.
/// Zero swizzling and zero private AppKit selectors.
@MainActor
open class RealFullScreenWindow: NSWindow {
    open override var canBecomeKey: Bool {
        if RealFullScreen.hidesTitlebar(on: self) {
            return true
        }
        return super.canBecomeKey
    }

    open override var canBecomeMain: Bool {
        if RealFullScreen.hidesTitlebar(on: self) {
            return true
        }
        return super.canBecomeMain
    }

    open override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        if RealFullScreen.isActive(on: self) {
            return (self.screen ?? screen ?? NSScreen.main)?.frame ?? frameRect
        }
        return super.constrainFrameRect(frameRect, to: screen)
    }

    open override func toggleFullScreen(_ sender: Any?) {
        if RealFullScreen.isInstalled(on: self) {
            RealFullScreen.toggle(self)
            return
        }
        super.toggleFullScreen(sender)
    }

    /// An Escape no view handled leaves full screen, as in Preview and Keynote, so the window can be left
    /// without knowing ⌃⌘F even when the menu bar and the traffic lights are hidden.
    /// Set to `false` when the app needs Escape for itself.
    open var exitsFullScreenOnEscape = true

    open override func keyDown(with event: NSEvent) {
        if exitsFullScreenOnEscape,
           event.keyCode == 53,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           RealFullScreen.isActive(on: self) || styleMask.contains(.fullScreen) {
            toggleFullScreen(nil)
            return
        }
        super.keyDown(with: event)
    }

    open override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSWindow.toggleFullScreen(_:)),
           RealFullScreen.hidesTitlebar(on: self) {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }
}

/// Game-style borderless full screen built strictly on public AppKit APIs (App Store–safe).
/// Registered `RealFullScreenWindow` instances stretch across the entire physical `screen.frame`
/// (including the camera notch strip) without creating a separate macOS Space.
@MainActor
public enum RealFullScreen {
    private struct SavedWindowState {
        let frame: NSRect
        let hasShadow: Bool
        let isMovable: Bool
        let level: NSWindow.Level
        let isBorderlessPresentation: Bool
        let styleMask: NSWindow.StyleMask
        let title: String
        let titleVisibility: NSWindow.TitleVisibility
        let titlebarAppearsTransparent: Bool
        let toolbarStyle: NSWindow.ToolbarStyle
        let toolbar: NSToolbar?
        let toolbarWasVisible: Bool?
    }

    private final class Registration {
        weak var window: NSWindow?
        let managesMainToolbarState: Bool
        var savedState: SavedWindowState?
        var onDidEnter: (() -> Void)?
        var onDidExit: (() -> Void)?

        init(
            window: NSWindow,
            managesMainToolbarState: Bool,
            onDidEnter: (() -> Void)?,
            onDidExit: (() -> Void)?
        ) {
            self.window = window
            self.managesMainToolbarState = managesMainToolbarState
            self.onDidEnter = onDidEnter
            self.onDidExit = onDidExit
        }

        var isActive: Bool { savedState != nil }
    }

    public static var configuration = RealFullScreenConfiguration() {
        didSet {
            guard configuration != oldValue else { return }
            syncPresentationOptions()
            updateFullScreenMenuItemTitle()
        }
    }

    public nonisolated static let defaultPresentationOptions: NSApplication.PresentationOptions = [
        .hideMenuBar,
        .hideDock,
    ]

    public static var activePresentationOptions: NSApplication.PresentationOptions {
        configuration.presentationOptions
    }

    private static var registrations: [ObjectIdentifier: Registration] = [:]
    private static var observersInstalled = false
    private static var shortcutMonitor: Any?

    public static func configure(_ configuration: RealFullScreenConfiguration) {
        self.configuration = configuration
    }

    /// Matches ⌃⌘F by hardware key code (`kVK_ANSI_F` = 3) on any keyboard layout and with Caps Lock on.
    public nonisolated static func isToggleFullScreenShortcut(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        return keyCode == 3 && modifiers.intersection(relevant) == [.control, .command]
    }

    public static func install(
        on window: NSWindow,
        managesMainToolbarState: Bool = true,
        onDidEnter: (() -> Void)? = nil,
        onDidExit: (() -> Void)? = nil
    ) {
        installObserversIfNeeded()
        pruneDeadRegistrations()

        let id = ObjectIdentifier(window)
        if let existing = registrations[id] {
            if let onDidEnter { existing.onDidEnter = onDidEnter }
            if let onDidExit { existing.onDidExit = onDidExit }
            return
        }

        if !window.collectionBehavior.contains(.fullScreenPrimary),
           window.styleMask.contains(.titled) {
            window.collectionBehavior.insert(.fullScreenPrimary)
        }

        registrations[id] = Registration(
            window: window,
            managesMainToolbarState: managesMainToolbarState,
            onDidEnter: onDidEnter,
            onDidExit: onDidExit
        )
        log("installed on window=\(window.title)")
    }

    public static func isInstalled(on window: NSWindow) -> Bool {
        registrations[ObjectIdentifier(window)]?.window != nil
    }

    public static func isActive(on window: NSWindow) -> Bool {
        registrations[ObjectIdentifier(window)]?.isActive == true
    }

    public static func hidesTitlebar(on window: NSWindow) -> Bool {
        guard let saved = registrations[ObjectIdentifier(window)]?.savedState else { return false }
        return !saved.isBorderlessPresentation
    }

    public static func belongsToActiveWindow(_ window: NSWindow?) -> Bool {
        var current = window
        while let candidate = current {
            if isActive(on: candidate) { return true }
            current = candidate.parent ?? candidate.sheetParent
        }
        return false
    }

    public static func toggle(_ window: NSWindow) {
        if isActive(on: window) {
            exit(window)
        } else {
            enter(window)
        }
    }

    @discardableResult
    public static func togglePreferredWindow() -> Bool {
        guard let window = preferredTargetWindow() else { return false }
        toggle(window)
        return true
    }

    public static func enter(_ window: NSWindow, isBorderlessPresentation: Bool = false) {
        if !isInstalled(on: window) {
            install(on: window, managesMainToolbarState: !isBorderlessPresentation)
        }
        guard let reg = registrations[ObjectIdentifier(window)], !reg.isActive else { return }
        guard let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }

        reg.savedState = SavedWindowState(
            frame: window.frame,
            hasShadow: window.hasShadow,
            isMovable: window.isMovable,
            level: window.level,
            isBorderlessPresentation: isBorderlessPresentation,
            styleMask: window.styleMask,
            title: window.title,
            titleVisibility: window.titleVisibility,
            titlebarAppearsTransparent: window.titlebarAppearsTransparent,
            toolbarStyle: window.toolbarStyle,
            toolbar: window.toolbar,
            toolbarWasVisible: window.toolbar?.isVisible
        )

        window.hasShadow = false
        window.isMovable = false
        if !isBorderlessPresentation {
            applyBorderlessStyle(on: window)
        }
        syncPresentationOptions()
        applyFullScreenFrame(screen.frame, to: window)
        if !isBorderlessPresentation && !window.isKeyWindow {
            let savedResponder = window.firstResponder
            window.makeKeyAndOrderFront(nil)
            if let savedResponder, savedResponder !== window, window.firstResponder !== savedResponder {
                window.makeFirstResponder(savedResponder)
            }
        }
        window.resetCursorRects()

        DispatchQueue.main.async { [weak window] in
            guard let window, let reg = registrations[ObjectIdentifier(window)], let saved = reg.savedState else { return }
            let targetScreen = window.screen ?? screen
            if !saved.isBorderlessPresentation {
                applyBorderlessStyle(on: window)
            }
            applyFullScreenFrame(targetScreen.frame, to: window)
            window.resetCursorRects()
            syncPresentationOptions()
            syncMainWindowState()
        }

        syncMainWindowState()
        updateFullScreenMenuItemTitle()
        reg.onDidEnter?()
        log("entered borderless full screen: \(screen.frame)")
    }

    public static func exit(_ window: NSWindow) {
        guard let reg = registrations[ObjectIdentifier(window)],
              let saved = reg.savedState else { return }
        reg.savedState = nil

        if !saved.isBorderlessPresentation {
            restoreTitlebar(on: window, saved: saved)
            window.hasShadow = saved.hasShadow
            window.isMovable = saved.isMovable
            window.level = saved.level
            window.setFrame(saved.frame, display: true, animate: false)
            window.resetCursorRects()
        }

        syncPresentationOptions()
        syncMainWindowState()
        updateFullScreenMenuItemTitle()
        reg.onDidExit?()
        log("exited borderless full screen -> \(saved.frame)")
    }

    public static func uninstall(from window: NSWindow) {
        if isActive(on: window) {
            exit(window)
        }
        registrations.removeValue(forKey: ObjectIdentifier(window))
        syncPresentationOptions()
        syncMainWindowState()
        updateFullScreenMenuItemTitle()
    }

    public static func desiredPresentationOptions(
        appActive: Bool,
        keyWindow: NSWindow?,
        mainWindow: NSWindow?,
        activeOptions: NSApplication.PresentationOptions? = nil
    ) -> NSApplication.PresentationOptions {
        guard appActive else { return [] }
        let resolvedOptions = activeOptions ?? self.activePresentationOptions
        if belongsToActiveWindow(keyWindow) {
            return resolvedOptions
        }
        // Focusing another managed window that is NOT in full screen restores normal chrome.
        if let keyWindow, isInstalled(on: keyWindow) {
            return []
        }
        if belongsToActiveWindow(mainWindow) {
            return resolvedOptions
        }
        if let mainWindow, isInstalled(on: mainWindow) {
            return []
        }
        // Auxiliary app windows (Settings, Shortcuts, Guide, open/save panels) inherit the active
        // full-screen presentation options while a registered full-screen window stays visible.
        if hasVisibleActiveWindow() {
            return resolvedOptions
        }
        return []
    }

    private static func hasVisibleActiveWindow() -> Bool {
        registrations.values.contains { reg in
            guard reg.isActive, let window = reg.window else { return false }
            return window.isVisible && !window.isMiniaturized
        }
    }

    public static func syncPresentationOptions() {
        pruneDeadRegistrations()
        guard let app = sharedApp else { return }
        let desired = desiredPresentationOptions(
            appActive: app.isActive,
            keyWindow: app.keyWindow,
            mainWindow: app.mainWindow
        )
        if app.presentationOptions != desired {
            app.presentationOptions = desired
        }
    }

    // MARK: - Private helpers

    private static var sharedApp: NSApplication? { NSApp }

    private static func log(_ message: @autoclosure () -> String) {
        guard configuration.debugLogging else { return }
        fputs("[RealFullScreenPublic] \(message())\n", stderr)
    }

    private static func preferredTargetWindow() -> NSWindow? {
        if let key = sharedApp?.keyWindow, isInstalled(on: key) { return key }
        if let main = sharedApp?.mainWindow, isInstalled(on: main) { return main }
        if let active = registrations.values.first(where: { $0.isActive })?.window { return active }
        return registrations.values.compactMap(\.window).first
    }

    private static func syncMainWindowState() {
        pruneDeadRegistrations()
        if let activeMain = registrations.values.first(where: { $0.managesMainToolbarState && $0.isActive }),
           let window = activeMain.window {
            let screen = window.screen ?? NSScreen.main
            let hasNotch = (screen?.safeAreaInsets.top ?? 0) > 0
            let isTitlebarHidden = activeMain.savedState?.isBorderlessPresentation == false
            RealFullScreenState.shared.update(
                isMainFullScreen: true,
                hasNotch: hasNotch,
                isTitlebarHidden: isTitlebarHidden
            )
        } else {
            RealFullScreenState.shared.update(
                isMainFullScreen: false,
                hasNotch: false,
                isTitlebarHidden: false
            )
        }
    }

    private static func updateFullScreenMenuItemTitle() {
        guard let titles = configuration.menuItemTitles,
              let app = sharedApp,
              let mainMenu = app.mainMenu else { return }
        let active = belongsToActiveWindow(app.keyWindow ?? app.mainWindow)
        let selector = #selector(NSWindow.toggleFullScreen(_:))
        for item in mainMenu.items {
            guard let submenu = item.submenu else { continue }
            for sub in submenu.items where sub.action == selector {
                sub.title = active ? titles.exit : titles.enter
            }
        }
    }

    private static func applyBorderlessStyle(on window: NSWindow) {
        window.toolbar?.isVisible = false
        let borderless: NSWindow.StyleMask = [.borderless]
        if window.styleMask != borderless {
            let savedResponder = window.firstResponder
            window.styleMask = borderless
            if let savedResponder, savedResponder !== window {
                window.makeFirstResponder(savedResponder)
            }
        }
        window.contentView?.needsLayout = true
    }

    private static func restoreTitlebar(on window: NSWindow, saved: SavedWindowState) {
        if window.styleMask != saved.styleMask {
            let savedResponder = window.firstResponder
            window.styleMask = saved.styleMask
            if let savedResponder, savedResponder !== window {
                window.makeFirstResponder(savedResponder)
            }
        }
        window.title = saved.title
        window.titleVisibility = saved.titleVisibility
        window.titlebarAppearsTransparent = saved.titlebarAppearsTransparent
        window.toolbarStyle = saved.toolbarStyle
        if window.toolbar == nil, let toolbar = saved.toolbar {
            window.toolbar = toolbar
        }
        if let wasVisible = saved.toolbarWasVisible {
            window.toolbar?.isVisible = wasVisible
        }
        window.contentView?.needsLayout = true
    }

    private static func applyFullScreenFrame(_ frame: NSRect, to window: NSWindow) {
        if window.frame != frame {
            window.setFrame(frame, display: true, animate: false)
        }
    }

    private static func enforceActiveBounds(for window: NSWindow) {
        guard let reg = registrations[ObjectIdentifier(window)],
              reg.isActive,
              let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        applyFullScreenFrame(screen.frame, to: window)
    }

    private static func handleScreenParametersChanged() {
        pruneDeadRegistrations()
        for reg in registrations.values where reg.isActive {
            guard let window = reg.window,
                  let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { continue }
            applyFullScreenFrame(screen.frame, to: window)
        }
        syncMainWindowState()
    }

    private static func pruneDeadRegistrations() {
        registrations = registrations.filter { $0.value.window != nil }
    }

    private static func installObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let nc = NotificationCenter.default

        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                syncPresentationOptions()
                updateFullScreenMenuItemTitle()
            }
        }
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                syncPresentationOptions()
            }
        }
        nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                syncPresentationOptions()
                updateFullScreenMenuItemTitle()
            }
        }
        nc.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                syncPresentationOptions()
                updateFullScreenMenuItemTitle()
            }
        }
        nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                uninstall(from: window)
            }
        }
        nc.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                enforceActiveBounds(for: window)
            }
        }
        nc.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                enforceActiveBounds(for: window)
            }
        }
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                handleScreenParametersChanged()
            }
        }

        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard isToggleFullScreenShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags) else {
                return event
            }
            let activeFallback = registrations.values.first(where: { $0.isActive })?.window
            guard let window = event.window ?? sharedApp?.keyWindow ?? sharedApp?.mainWindow ?? activeFallback,
                  isInstalled(on: window)
            else {
                return event
            }
            toggle(window)
            return nil
        }
    }
}
