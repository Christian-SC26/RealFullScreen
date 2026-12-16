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
    /// `hover` bars come out only when the pointer is pushed against the screen's very edge (menu bar: the top edge;
    /// Dock: the bottom or a side edge) and go away once it leaves them: the bars stay hidden in between, so
    /// clicks on the window's top strip reach the window instead of an auto-shown menu bar. It also makes Dock
    /// hover independent of the menu bar (AppKit alone can't hide the menu bar while auto-hiding the Dock).
    /// Measured 2026-12-16 (macOS 26): with `.autoHideMenuBar` AppKit keeps an invisible 39 pt `MenuBarAgent` strip
    /// over the top that swallows clicks (the menu bar itself comes out within ~2 pt of the edge); every switch from
    /// `.hideMenuBar` to `.autoHideMenuBar` not made at the top edge (an armed Dock) slides the menu bar's lower
    /// edge 5–8 pt in for ~0.1 s. `NSMenu.setMenuBarVisible(false)` after the switch stops that but also the Dock.
    public var revealsAtScreenEdge: Bool

    public init(
        menuBar: BarDisplayMode = .hide,
        dock: BarDisplayMode = .hide,
        menuItemTitles: MenuItemTitles? = nil,
        debugLogging: Bool = false,
        revealsAtScreenEdge: Bool = false
    ) {
        self.menuBar = menuBar
        self.dock = dock
        self.menuItemTitles = menuItemTitles
        self.debugLogging = debugLogging
        self.revealsAtScreenEdge = revealsAtScreenEdge
    }

    /// AppKit throws `NSInvalidArgumentException` if `.hideMenuBar` is requested without `.hideDock`.
    /// Edge reveal never asks for that pair (`presentationOptions(menuBarArmed:dockArmed:)`).
    public var isValidMenuBarDockPair: Bool {
        revealsAtScreenEdge || !(menuBar == .hide && dock != .hide)
    }

    /// Options for edge reveal: a `hover` bar is hidden until its edge is armed. An armed Dock edge needs the menu
    /// bar auto-hidden too (AppKit's rule); it stays out of sight because the pointer is not at the top edge.
    public func presentationOptions(menuBarArmed: Bool, dockArmed: Bool) -> NSApplication.PresentationOptions {
        guard revealsAtScreenEdge else { return presentationOptions }
        var menu: BarDisplayMode = menuBar == .hover && !menuBarArmed ? .hide : menuBar
        let dockShows = dockArmed || (menuBarArmed && menuBar == .hover)
        let dockMode: BarDisplayMode = dock == .hover && !dockShows ? .hide : dock
        if menu == .hide, dockMode != .hide {
            menu = .hover
        }
        return Self.presentationOptions(menuBar: menu, dock: dockMode)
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

/// Pure rules of edge reveal (`RealFullScreenConfiguration.revealsAtScreenEdge`), in Cocoa screen coordinates.
public enum EdgeReveal {
    public struct Screen: Sendable, Equatable {
        public var frame: CGRect
        public var menuBarHeight: CGFloat

        public init(frame: CGRect, menuBarHeight: CGFloat) {
            self.frame = frame
            self.menuBarHeight = menuBarHeight
        }
    }

    /// How close to the pointer's edge counts as "at" it (the pointer stops at the last point inside the screen).
    public static let edgeTolerance: CGFloat = 1.5
    /// How far from the Dock's edge the pointer may go before the Dock is put away: past a large, magnified Dock.
    public static let dockReach: CGFloat = 160

    /// Menu bar: armed when the pointer touches the top edge, disarmed once it is below the menu bar.
    /// Dock: armed at the bottom or a side edge (whichever holds the Dock: the system shows it only at its own),
    /// disarmed once the pointer is `dockReach` away from all three. With the menu bar not on hover, an armed Dock
    /// (which needs the menu bar auto-hidden) is disarmed in the menu bar's strip so the menu bar can't slip out.
    public static func next(
        pointer: CGPoint,
        screen: Screen,
        menuBarHover: Bool,
        dockHover: Bool,
        menuBarArmed: Bool,
        dockArmed: Bool
    ) -> (menuBar: Bool, dock: Bool) {
        let f = screen.frame
        guard f.insetBy(dx: -edgeTolerance, dy: -edgeTolerance).contains(pointer) else { return (false, false) }
        let inMenuBarStrip = pointer.y > f.maxY - screen.menuBarHeight
        var menuBar = false
        if menuBarHover {
            if pointer.y >= f.maxY - edgeTolerance {
                menuBar = true
            } else {
                menuBar = menuBarArmed && inMenuBarStrip
            }
        }
        var dock = false
        if dockHover, menuBarHover || !inMenuBarStrip {
            let atEdge = pointer.y <= f.minY + edgeTolerance
                || pointer.x <= f.minX + edgeTolerance
                || pointer.x >= f.maxX - edgeTolerance
            let near = pointer.y < f.minY + dockReach
                || pointer.x < f.minX + dockReach
                || pointer.x > f.maxX - dockReach
            dock = atEdge || (dockArmed && near)
        }
        return (menuBar, dock)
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
            syncEdgeWatcher()
            syncPresentationOptions()
            updateFullScreenMenuItemTitle()
        }
    }

    public nonisolated static let defaultPresentationOptions: NSApplication.PresentationOptions = [
        .hideMenuBar,
        .hideDock,
    ]

    public static var activePresentationOptions: NSApplication.PresentationOptions {
        configuration.presentationOptions(menuBarArmed: menuBarArmed, dockArmed: dockArmed)
    }

    /// Edge reveal state (`RealFullScreenConfiguration.revealsAtScreenEdge`): which bars the pointer has called up.
    private static var menuBarArmed = false
    private static var dockArmed = false
    private static var edgeTimer: Timer?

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
        syncEdgeWatcher()
    }

    // MARK: - Edge reveal

    /// Polls the pointer while edge reveal can matter: over the menu bar or the Dock it belongs to other processes,
    /// so neither local nor tracking-area events would tell when it leaves them. 30 Hz, no permission needed.
    private static func syncEdgeWatcher() {
        let needed = configuration.revealsAtScreenEdge
            && (configuration.menuBar == .hover || configuration.dock == .hover)
            && sharedApp?.isActive == true
            && hasVisibleActiveWindow()
        if needed {
            guard edgeTimer == nil else { return }
            // Default run-loop mode only: while one of our menus is tracked the timer pauses and the bar stays.
            let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { _ in
                MainActor.assumeIsolated { edgeTick() }
            }
            RunLoop.main.add(timer, forMode: .default)
            edgeTimer = timer
        } else {
            edgeTimer?.invalidate()
            edgeTimer = nil
            setArmed(menuBar: false, dock: false)
        }
    }

    private static func edgeTick() {
        let window = registrations.values.first(where: { reg in
            guard reg.isActive, let window = reg.window else { return false }
            return window.isVisible && !window.isMiniaturized
        })?.window
        guard let screen = window?.screen else {
            setArmed(menuBar: false, dock: false)
            return
        }
        let edges = EdgeReveal.Screen(frame: screen.frame, menuBarHeight: menuBarHeight(on: screen))
        let next = EdgeReveal.next(
            pointer: NSEvent.mouseLocation,
            screen: edges,
            menuBarHover: configuration.menuBar == .hover,
            dockHover: configuration.dock == .hover,
            menuBarArmed: menuBarArmed,
            dockArmed: dockArmed
        )
        setArmed(menuBar: next.menuBar, dock: next.dock)
    }

    private static func setArmed(menuBar: Bool, dock: Bool) {
        guard menuBar != menuBarArmed || dock != dockArmed else { return }
        menuBarArmed = menuBar
        dockArmed = dock
        log("edge reveal: menuBar=\(menuBar) dock=\(dock)")
        guard let app = sharedApp else { return }
        let desired = desiredPresentationOptions(appActive: app.isActive, keyWindow: app.keyWindow, mainWindow: app.mainWindow)
        if app.presentationOptions != desired {
            app.presentationOptions = desired
        }
    }

    /// The menu bar's height on a screen: the notch strip on notched displays, else the status bar's thickness.
    private static func menuBarHeight(on screen: NSScreen) -> CGFloat {
        max(NSStatusBar.system.thickness, screen.safeAreaInsets.top, sharedApp?.mainMenu?.menuBarHeight ?? 0)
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
