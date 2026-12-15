import AppKit
import ObjectiveC

/// Borderless / full-display full screen: registered windows stretch across the entire physical
/// display (`screen.frame`), occupying the menu-bar region on both sides of a MacBook camera notch
/// with zero black letterbox bars, while `NSApp.presentationOptions` hides (or auto-hides) the
/// system menu bar and Dock whenever a registered full-screen window or one of its popovers/sheets
/// is active.
///
/// Green traffic-light click, ⌃⌘F, and View -> Enter/Exit Full Screen all route through
/// `NSWindow.toggleFullScreen(_:)`, which is intercepted only for windows registered via
/// `RealFullScreen.install(on:)` (or discovered via `RealFullScreen.enableAutomaticInstall()`).
/// Unregistered windows keep standard macOS behavior untouched.
@MainActor
public enum RealFullScreen {
    private struct SavedWindowState {
        var mode: RealFullScreenMode
        let frame: NSRect
        let minSize: NSSize
        let maxSize: NSSize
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
        var isTitlebarHidden: Bool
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

    /// Global presentation and titlebar configuration. Updating this property applies changes
    /// immediately to any currently active full-screen windows.
    public static var configuration = RealFullScreenConfiguration() {
        didSet {
            guard configuration != oldValue else { return }
            applyConfigurationChange()
        }
    }

    /// Default presentation options applied when menu bar and Dock are hidden.
    /// Uses `.hideMenuBar` + `.hideDock` (never paired with `.autoHide*`, which AppKit rejects).
    public nonisolated static let defaultPresentationOptions: NSApplication.PresentationOptions = [
        .hideMenuBar,
        .hideDock,
    ]

    /// Presentation options currently configured for active full-screen windows.
    public static var activePresentationOptions: NSApplication.PresentationOptions {
        configuration.presentationOptions
    }

    private static var registrations: [ObjectIdentifier: Registration] = [:]
    private static var observersInstalled = false
    private static var autoInstallEnabled = false
    private static var autoEnterNewWindows = false
    private static var hookedVisibilitySelectors = false
    private static var hookedConstrainClasses: Set<ObjectIdentifier> = []
    private static var hookedToggleClasses: Set<ObjectIdentifier> = []
    private static var hookedMinSizeClasses: Set<ObjectIdentifier> = []
    private static var hookedMaxSizeClasses: Set<ObjectIdentifier> = []
    private static var hookedCanBecomeKeyClasses: Set<ObjectIdentifier> = []
    private static var hookedCanBecomeMainClasses: Set<ObjectIdentifier> = []
    private static var hookedValidateUIClasses: Set<ObjectIdentifier> = []
    private static var hookedEdgeCursorClasses: Set<ObjectIdentifier> = []
    private static var hookedResizeCursorClasses: Set<ObjectIdentifier> = []
    private static var hookedResizeLoopClasses: Set<ObjectIdentifier> = []
    private static var hookedWindowBottomCornerClasses: Set<ObjectIdentifier> = []
    private static var hookedFrameTopCornerClasses: Set<ObjectIdentifier> = []
    private static var hookedFrameBottomCornerClasses: Set<ObjectIdentifier> = []
    private static var isApplyingLockedBounds = false
    private static var shortcutMonitor: Any?

    /// Updates `configuration` in one step.
    public static func configure(_ configuration: RealFullScreenConfiguration) {
        self.configuration = configuration
    }

    /// Matches ⌃⌘F by hardware key code (`kVK_ANSI_F` = 3) so toggling full screen works on
    /// any keyboard layout (including Cyrillic) and with Caps Lock on.
    public nonisolated static func isToggleFullScreenShortcut(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        return keyCode == 3 && modifiers.intersection(relevant) == [.control, .command]
    }

    /// Registers `window` so green button, ⌃⌘F, and View -> Enter Full Screen use real
    /// full screen across the full physical `screen.frame`.
    public static func install(
        on window: NSWindow,
        managesMainToolbarState: Bool = true,
        onDidEnter: (() -> Void)? = nil,
        onDidExit: (() -> Void)? = nil
    ) {
        installHooksIfNeeded(for: window, mode: configuration.mode)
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

    /// Returns whether `window` is an eligible standard document/app window for automatic installation.
    public static func isEligibleForAutoInstall(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled)
            && window.styleMask.contains(.resizable)
            && window.styleMask.contains(.closable)
            && !(window is NSPanel)
            && window.level == .normal
    }

    /// Enables automatic installation on all existing and future eligible windows.
    public static func enableAutomaticInstall(autoEnter: Bool = false) {
        autoInstallEnabled = true
        autoEnterNewWindows = autoEnter
        installVisibilityHooks()
        installObserversIfNeeded()
        installOnEligibleWindows(autoEnter: autoEnter)
    }

    /// Installs on every currently existing eligible window in `NSApp.windows`,
    /// optionally entering full screen on the key/main/first eligible window.
    public static func installOnEligibleWindows(autoEnter: Bool = false) {
        for window in (sharedApp?.windows ?? []) where isEligibleForAutoInstall(window) {
            install(on: window)
        }
        if autoEnter,
           let target = preferredTargetWindow(),
           !isActive(on: target) {
            enter(target)
        }
    }

    public static func isInstalled(on window: NSWindow) -> Bool {
        registrations[ObjectIdentifier(window)]?.window != nil
    }

    public static func isActive(on window: NSWindow) -> Bool {
        registrations[ObjectIdentifier(window)]?.isActive == true
    }

    /// True while `window` is in real full screen without a titlebar or traffic lights
    /// (`.borderless` mode or `hideTitlebar = true`).
    public static func hidesTitlebar(on window: NSWindow) -> Bool {
        registrations[ObjectIdentifier(window)]?.savedState?.isTitlebarHidden == true
    }

    /// The active presentation mode for `window`, or `nil` when not in real full screen.
    public static func activeMode(on window: NSWindow) -> RealFullScreenMode? {
        registrations[ObjectIdentifier(window)]?.savedState?.mode
    }

    /// True if `window` itself or any parent/sheet ancestor is in real full screen
    /// (keeps presentation options active when opening popovers, menus, or sheets).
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

    /// Toggles real full screen on the currently focused (or first active/installed) window.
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

        let activeMode: RealFullScreenMode = isBorderlessPresentation ? .borderless : configuration.mode
        let isBorderlessMode = !isBorderlessPresentation && activeMode == .borderless
        let shouldHideTitlebar = isBorderlessMode || (!isBorderlessPresentation && configuration.hideTitlebar)
        let usesTitledHooks = !isBorderlessPresentation && activeMode == .titled

        installHooksIfNeeded(for: window, mode: activeMode)

        reg.savedState = SavedWindowState(
            mode: activeMode,
            frame: window.frame,
            minSize: window.minSize,
            maxSize: window.maxSize,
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
            toolbarWasVisible: window.toolbar?.isVisible,
            isTitlebarHidden: shouldHideTitlebar
        )

        window.hasShadow = false
        window.isMovable = false
        if isBorderlessMode {
            applyBorderlessStyle(on: window)
        } else if shouldHideTitlebar {
            hideTitlebar(on: window)
        }
        // Update presentation options before stretching so AppKit knows the menu bar is gone.
        syncPresentationOptions()
        if usesTitledHooks {
            hookWindowCornersIfNeeded(for: window)
        }
        applyLockedFullScreenFrame(screen.frame, to: window, lockSize: usesTitledHooks)
        if usesTitledHooks {
            refreshWindowCorners(on: window)
        }
        if shouldHideTitlebar && !window.isKeyWindow {
            let savedResponder = window.firstResponder
            window.makeKeyAndOrderFront(nil)
            if let savedResponder, savedResponder !== window, window.firstResponder !== savedResponder {
                window.makeFirstResponder(savedResponder)
            }
        }
        window.resetCursorRects()

        // Re-apply once more on the next run-loop tick in case SwiftUI's hosting view tries to
        // clamp the window frame during layout after the toolbar updates.
        DispatchQueue.main.async { [weak window] in
            guard let window, let reg = registrations[ObjectIdentifier(window)], let saved = reg.savedState else { return }
            let targetScreen = window.screen ?? screen
            let isBorderless = !saved.isBorderlessPresentation && saved.mode == .borderless
            let lockBounds = !saved.isBorderlessPresentation && saved.mode == .titled
            if isBorderless {
                applyBorderlessStyle(on: window)
            } else if saved.isTitlebarHidden {
                hideTitlebar(on: window)
            }
            if lockBounds {
                hookWindowCornersIfNeeded(for: window)
            }
            applyLockedFullScreenFrame(targetScreen.frame, to: window, lockSize: lockBounds)
            if lockBounds {
                refreshWindowCorners(on: window)
            }
            window.resetCursorRects()
            syncPresentationOptions()
            syncMainWindowState()
        }

        syncMainWindowState()
        updateFullScreenMenuItemTitle()
        reg.onDidEnter?()
        log("entered full screen: \(screen.frame) mode=\(activeMode.rawValue) hideTitlebar=\(shouldHideTitlebar)")
    }

    public static func exit(_ window: NSWindow) {
        guard let reg = registrations[ObjectIdentifier(window)],
              let saved = reg.savedState else { return }
        reg.savedState = nil

        let usesTitledHooks = !saved.isBorderlessPresentation && saved.mode == .titled

        if saved.isTitlebarHidden {
            restoreTitlebar(on: window, saved: saved)
        }

        if !saved.isBorderlessPresentation {
            if usesTitledHooks {
                // Restore size bounds before restoring frame so the locked minSize does not block shrinking back.
                isApplyingLockedBounds = true
                window.minSize = saved.minSize
                window.maxSize = saved.maxSize
                isApplyingLockedBounds = false
            }
            window.hasShadow = saved.hasShadow
            window.isMovable = saved.isMovable
            window.level = saved.level
            window.setFrame(saved.frame, display: true, animate: false)
            if usesTitledHooks {
                refreshWindowCorners(on: window)
            }
            window.resetCursorRects()
        }

        syncPresentationOptions()
        syncMainWindowState()
        updateFullScreenMenuItemTitle()
        reg.onDidExit?()
        log("exited full screen -> \(saved.frame)")
    }

    /// Removes registration when a temporary window (such as a full-screen player) closes.
    public static func uninstall(from window: NSWindow) {
        if isActive(on: window) {
            exit(window)
        }
        registrations.removeValue(forKey: ObjectIdentifier(window))
        syncPresentationOptions()
        syncMainWindowState()
        updateFullScreenMenuItemTitle()
    }

    /// Computes the presentation options AppKit should use given the current key/main windows.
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
        // If no key window is set yet (e.g. mid-transition), fall back to the main window.
        if keyWindow == nil, belongsToActiveWindow(mainWindow) {
            return resolvedOptions
        }
        return []
    }

    /// Recomputes `NSApp.presentationOptions` based on the currently focused window.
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

    /// `NSApp` is an implicitly-unwrapped optional that is `nil` in hostless test runners before
    /// `NSApplication.shared` is created; reading it through an optional avoids crashing there.
    private static var sharedApp: NSApplication? { NSApp }

    private static func log(_ message: @autoclosure () -> String) {
        guard configuration.debugLogging else { return }
        fputs("[RealFullScreen] \(message())\n", stderr)
    }

    private static func preferredTargetWindow() -> NSWindow? {
        if let key = sharedApp?.keyWindow, isInstalled(on: key) { return key }
        if let main = sharedApp?.mainWindow, isInstalled(on: main) { return main }
        if let active = registrations.values.first(where: { $0.isActive })?.window { return active }
        return registrations.values.compactMap(\.window).first
    }

    private static func applyConfigurationChange() {
        pruneDeadRegistrations()
        for reg in registrations.values {
            guard let window = reg.window else { continue }
            installHooksIfNeeded(for: window, mode: configuration.mode)
            guard var saved = reg.savedState, !saved.isBorderlessPresentation else { continue }
            let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first

            if saved.mode != configuration.mode {
                let wasTitled = saved.mode == .titled
                saved.mode = configuration.mode
                switch configuration.mode {
                case .borderless:
                    if wasTitled {
                        isApplyingLockedBounds = true
                        window.minSize = saved.minSize
                        window.maxSize = saved.maxSize
                        isApplyingLockedBounds = false
                    }
                    saved.isTitlebarHidden = true
                    reg.savedState = saved
                    applyBorderlessStyle(on: window)
                    if let screen {
                        applyLockedFullScreenFrame(screen.frame, to: window, lockSize: false)
                    }
                    if !window.isKeyWindow {
                        let savedResponder = window.firstResponder
                        window.makeKeyAndOrderFront(nil)
                        if let savedResponder, savedResponder !== window, window.firstResponder !== savedResponder {
                            window.makeFirstResponder(savedResponder)
                        }
                    }
                case .titled:
                    saved.isTitlebarHidden = configuration.hideTitlebar
                    reg.savedState = saved
                    if configuration.hideTitlebar {
                        restoreTitlebar(on: window, saved: saved)
                        hideTitlebar(on: window)
                    } else {
                        restoreTitlebar(on: window, saved: saved)
                    }
                    hookWindowCornersIfNeeded(for: window)
                    if let screen {
                        applyLockedFullScreenFrame(screen.frame, to: window, lockSize: true)
                    }
                    refreshWindowCorners(on: window)
                }
                window.resetCursorRects()
                continue
            }

            guard saved.mode == .titled else { continue }
            if configuration.hideTitlebar {
                if !saved.isTitlebarHidden {
                    saved.isTitlebarHidden = true
                    reg.savedState = saved
                }
                hideTitlebar(on: window)
            } else if saved.isTitlebarHidden {
                saved.isTitlebarHidden = false
                reg.savedState = saved
                restoreTitlebar(on: window, saved: saved)
                hookWindowCornersIfNeeded(for: window)
                refreshWindowCorners(on: window)
            }
        }
        syncPresentationOptions()
        syncMainWindowState()
        updateFullScreenMenuItemTitle()
    }

    private static func syncMainWindowState() {
        pruneDeadRegistrations()
        if let activeMain = registrations.values.first(where: { $0.managesMainToolbarState && $0.isActive }),
           let window = activeMain.window {
            let screen = window.screen ?? NSScreen.main
            let hasNotch = (screen?.safeAreaInsets.top ?? 0) > 0
            let isTitlebarHidden = activeMain.savedState?.isTitlebarHidden == true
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

    private static func hideTitlebar(on window: NSWindow) {
        window.toolbar?.isVisible = false
        // Removing `.titled` (and `.fullSizeContentView`) collapses the titlebar slot completely
        // so `contentLayoutRect` and `NSScrollView.contentInsets` expand to the very top edge.
        // Changing `styleMask` resets `firstResponder` to the window itself, so preserve it.
        let stripped = window.styleMask.subtracting([.titled, .fullSizeContentView])
        if window.styleMask != stripped {
            let savedResponder = window.firstResponder
            window.styleMask = stripped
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

    private static func applyLockedFullScreenFrame(_ frame: NSRect, to window: NSWindow, lockSize: Bool) {
        guard !isApplyingLockedBounds else { return }
        isApplyingLockedBounds = true
        defer { isApplyingLockedBounds = false }
        if lockSize {
            // Temporarily open bounds so setFrame can expand or adapt to a new display size,
            // then lock minSize == maxSize so edges cannot be dragged while keeping the green
            // traffic-light button enabled (removing `.resizable` would disable the green button).
            window.minSize = .zero
            window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        if window.frame != frame {
            window.setFrame(frame, display: true, animate: false)
        }
        if lockSize {
            window.minSize = frame.size
            window.maxSize = frame.size
        }
    }

    private static func enforceActiveBounds(for window: NSWindow) {
        guard !isApplyingLockedBounds,
              let reg = registrations[ObjectIdentifier(window)],
              let saved = reg.savedState,
              let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let lockSize = !saved.isBorderlessPresentation && saved.mode == .titled
        if window.frame != screen.frame || (lockSize && (window.minSize != screen.frame.size || window.maxSize != screen.frame.size)) {
            applyLockedFullScreenFrame(screen.frame, to: window, lockSize: lockSize)
        }
    }

    private static func handleScreenParametersChanged() {
        pruneDeadRegistrations()
        for reg in registrations.values where reg.isActive {
            guard let window = reg.window,
                  let saved = reg.savedState,
                  let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { continue }
            let lockSize = !saved.isBorderlessPresentation && saved.mode == .titled
            applyLockedFullScreenFrame(screen.frame, to: window, lockSize: lockSize)
        }
        syncMainWindowState()
    }

    private static func pruneDeadRegistrations() {
        registrations = registrations.filter { $0.value.window != nil }
    }

    private static func installVisibilityHooks() {
        guard !hookedVisibilitySelectors else { return }
        hookedVisibilitySelectors = true
        typealias OrderIMP = @convention(c) (NSWindow, Selector, Any?) -> Void

        for selector in [#selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(NSWindow.orderFront(_:))] {
            if let (_, method) = definingClass(for: NSWindow.self, selector: selector) {
                let orig = unsafeBitCast(method_getImplementation(method), to: OrderIMP.self)
                let block: @convention(block) (NSWindow, Any?) -> Void = { window, sender in
                    orig(window, selector, sender)
                    MainActor.assumeIsolated {
                        guard RealFullScreen.autoInstallEnabled else { return }
                        let wasInstalled = RealFullScreen.isInstalled(on: window)
                        if RealFullScreen.isEligibleForAutoInstall(window) {
                            RealFullScreen.install(on: window)
                            if !wasInstalled && RealFullScreen.autoEnterNewWindows {
                                RealFullScreen.enter(window)
                            }
                        }
                    }
                }
                method_setImplementation(method, imp_implementationWithBlock(block))
            }
        }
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
        nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                if autoInstallEnabled, let window, isEligibleForAutoInstall(window) {
                    install(on: window)
                }
                syncPresentationOptions()
                updateFullScreenMenuItemTitle()
            }
        }
        nc.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                if autoInstallEnabled, let window, isEligibleForAutoInstall(window) {
                    install(on: window)
                }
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

        // Local ⌃⌘F monitor ensures toggling works on Cyrillic layouts and while the menu bar is hidden.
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

    private static func installHooksIfNeeded(for window: NSWindow, mode: RealFullScreenMode) {
        let isPublicSubclass = window is RealFullScreenWindow
        if mode == .borderless && isPublicSubclass {
            // Public-API path: `RealFullScreenWindow` overrides every needed public NSWindow method,
            // so zero swizzling and zero private AppKit selectors are touched.
            return
        }
        let windowClass: AnyClass = type(of: window)
        if !isPublicSubclass {
            hookConstrainFrameRectIfNeeded(on: windowClass)
            hookToggleFullScreenIfNeeded(on: windowClass)
            hookKeyMainWindowHooksIfNeeded(on: windowClass)
            hookValidateUserInterfaceIfNeeded(on: windowClass)
        }
        if mode == .titled {
            hookSizeBoundsIfNeeded(on: windowClass)
            hookEdgeResizeBehaviorIfNeeded(on: windowClass)
            hookWindowCornersIfNeeded(for: window)
        }
    }

    /// Walks up the class hierarchy to find the class that actually defines `selector` for `cls`
    /// so we wrap each unique implementation at most once (including SwiftUI `AppKitWindow` overrides).
    private static func definingClass(for cls: AnyClass, selector: Selector) -> (AnyClass, Method)? {
        guard let method = class_getInstanceMethod(cls, selector) else { return nil }
        var owner: AnyClass = cls
        while let sup = class_getSuperclass(owner),
              let superMethod = class_getInstanceMethod(sup, selector),
              superMethod == method {
            owner = sup
        }
        return (owner, method)
    }

    private static func hookConstrainFrameRectIfNeeded(on cls: AnyClass) {
        let selector = #selector(NSWindow.constrainFrameRect(_:to:))
        guard let (owner, method) = definingClass(for: cls, selector: selector) else { return }
        let ownerID = ObjectIdentifier(owner)
        guard hookedConstrainClasses.insert(ownerID).inserted else { return }

        typealias OriginalIMP = @convention(c) (NSWindow, Selector, NSRect, NSScreen?) -> NSRect
        let original = unsafeBitCast(method_getImplementation(method), to: OriginalIMP.self)
        let block: @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect = { window, frameRect, screen in
            if MainActor.assumeIsolated({ RealFullScreen.isActive(on: window) }) {
                return MainActor.assumeIsolated {
                    (window.screen ?? screen ?? NSScreen.main)?.frame ?? frameRect
                }
            }
            return original(window, selector, frameRect, screen)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func hookToggleFullScreenIfNeeded(on cls: AnyClass) {
        let selector = #selector(NSWindow.toggleFullScreen(_:))
        guard let (owner, method) = definingClass(for: cls, selector: selector) else { return }
        let ownerID = ObjectIdentifier(owner)
        guard hookedToggleClasses.insert(ownerID).inserted else { return }

        typealias OriginalIMP = @convention(c) (NSWindow, Selector, Any?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: OriginalIMP.self)
        let block: @convention(block) (NSWindow, Any?) -> Void = { window, sender in
            if MainActor.assumeIsolated({ RealFullScreen.isInstalled(on: window) }) {
                MainActor.assumeIsolated { RealFullScreen.toggle(window) }
                return
            }
            original(window, selector, sender)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    /// Prevents SwiftUI layout updates (e.g. `.frame(minWidth: 600)`) or AppKit internal passes
    /// from unlocking edge resizing while the window is in real full screen.
    private static func hookSizeBoundsIfNeeded(on cls: AnyClass) {
        typealias SizeSetterIMP = @convention(c) (NSWindow, Selector, NSSize) -> Void

        let minSelector = #selector(setter: NSWindow.minSize)
        if let (owner, method) = definingClass(for: cls, selector: minSelector),
           hookedMinSizeClasses.insert(ObjectIdentifier(owner)).inserted {
            let original = unsafeBitCast(method_getImplementation(method), to: SizeSetterIMP.self)
            let block: @convention(block) (NSWindow, NSSize) -> Void = { window, newSize in
                let intercept = MainActor.assumeIsolated { () -> Bool in
                    guard !RealFullScreen.isApplyingLockedBounds,
                          let reg = RealFullScreen.registrations[ObjectIdentifier(window)],
                          let saved = reg.savedState,
                          !saved.isBorderlessPresentation,
                          saved.mode == .titled else { return false }
                    return true
                }
                if intercept { return }
                original(window, minSelector, newSize)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        let maxSelector = #selector(setter: NSWindow.maxSize)
        if let (owner, method) = definingClass(for: cls, selector: maxSelector),
           hookedMaxSizeClasses.insert(ObjectIdentifier(owner)).inserted {
            let original = unsafeBitCast(method_getImplementation(method), to: SizeSetterIMP.self)
            let block: @convention(block) (NSWindow, NSSize) -> Void = { window, newSize in
                let intercept = MainActor.assumeIsolated { () -> Bool in
                    guard !RealFullScreen.isApplyingLockedBounds,
                          let reg = RealFullScreen.registrations[ObjectIdentifier(window)],
                          let saved = reg.savedState,
                          !saved.isBorderlessPresentation,
                          saved.mode == .titled else { return false }
                    return true
                }
                if intercept { return }
                original(window, maxSelector, newSize)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
    }

    /// Removing `.titled` makes AppKit default `canBecomeKey`/`canBecomeMain` to `false`,
    /// so preserve key/main focusability while a titlebar-hidden window is in full screen.
    private static func hookKeyMainWindowHooksIfNeeded(on cls: AnyClass) {
        typealias BoolGetterIMP = @convention(c) (NSWindow, Selector) -> Bool

        let keySel = #selector(getter: NSWindow.canBecomeKey)
        if let (owner, method) = definingClass(for: cls, selector: keySel),
           hookedCanBecomeKeyClasses.insert(ObjectIdentifier(owner)).inserted {
            let original = unsafeBitCast(method_getImplementation(method), to: BoolGetterIMP.self)
            let block: @convention(block) (NSWindow) -> Bool = { window in
                let force = MainActor.assumeIsolated {
                    RealFullScreen.registrations[ObjectIdentifier(window)]?.savedState?.isTitlebarHidden == true
                }
                if force { return true }
                return original(window, keySel)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        let mainSel = #selector(getter: NSWindow.canBecomeMain)
        if let (owner, method) = definingClass(for: cls, selector: mainSel),
           hookedCanBecomeMainClasses.insert(ObjectIdentifier(owner)).inserted {
            let original = unsafeBitCast(method_getImplementation(method), to: BoolGetterIMP.self)
            let block: @convention(block) (NSWindow) -> Bool = { window in
                let force = MainActor.assumeIsolated {
                    RealFullScreen.registrations[ObjectIdentifier(window)]?.savedState?.isTitlebarHidden == true
                }
                if force { return true }
                return original(window, mainSel)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
    }

    private static func hookValidateUserInterfaceIfNeeded(on cls: AnyClass) {
        let sel = #selector(NSWindow.validateUserInterfaceItem(_:))
        guard let (owner, method) = definingClass(for: cls, selector: sel),
              hookedValidateUIClasses.insert(ObjectIdentifier(owner)).inserted else { return }
        typealias ValidateIMP = @convention(c) (NSWindow, Selector, AnyObject) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: ValidateIMP.self)
        let toggleSel = #selector(NSWindow.toggleFullScreen(_:))
        let block: @convention(block) (NSWindow, AnyObject) -> Bool = { window, item in
            if let validated = item as? NSValidatedUserInterfaceItem,
               validated.action == toggleSel,
               MainActor.assumeIsolated({
                   RealFullScreen.registrations[ObjectIdentifier(window)]?.savedState?.isTitlebarHidden == true
               }) {
                return true
            }
            return original(window, sel, item)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    /// Suppresses AppKit's window-edge resize cursors and resize tracking loop while in real full screen,
    /// without removing `.resizable` from `styleMask` (removing `.resizable` hides/disables the green
    /// traffic-light button in SwiftUI windows). Guarded by method & type-encoding checks for safety.
    private static func hookEdgeResizeBehaviorIfNeeded(on cls: AnyClass) {
        let cursorUpdateSel = Selector(("_edgeResizingCursorUpdate:atLocation:"))
        if let (owner, method) = definingClass(for: cls, selector: cursorUpdateSel),
           let enc = method_getTypeEncoding(method), String(cString: enc).hasPrefix("B"),
           hookedEdgeCursorClasses.insert(ObjectIdentifier(owner)).inserted {
            typealias EdgeCursorIMP = @convention(c) (NSWindow, Selector, AnyObject?, NSPoint) -> Bool
            let original = unsafeBitCast(method_getImplementation(method), to: EdgeCursorIMP.self)
            let block: @convention(block) (NSWindow, AnyObject?, NSPoint) -> Bool = { window, event, location in
                if MainActor.assumeIsolated({ RealFullScreen.isActive(on: window) }) {
                    return false
                }
                return original(window, cursorUpdateSel, event, location)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        let resizeCursorSel = Selector(("_cursorForResizeDirection:"))
        if let (owner, method) = definingClass(for: cls, selector: resizeCursorSel),
           let enc = method_getTypeEncoding(method), String(cString: enc).hasPrefix("@"),
           hookedResizeCursorClasses.insert(ObjectIdentifier(owner)).inserted {
            typealias ResizeCursorIMP = @convention(c) (NSWindow, Selector, Int) -> NSCursor?
            let original = unsafeBitCast(method_getImplementation(method), to: ResizeCursorIMP.self)
            let block: @convention(block) (NSWindow, Int) -> NSCursor? = { window, direction in
                if MainActor.assumeIsolated({ RealFullScreen.isActive(on: window) }) {
                    return nil
                }
                return original(window, resizeCursorSel, direction)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        let resizeLoopSel = Selector(("_attemptResizeUsingTrackingLoopWithEvent:"))
        if let (owner, method) = definingClass(for: cls, selector: resizeLoopSel),
           let enc = method_getTypeEncoding(method), String(cString: enc).hasPrefix("B"),
           hookedResizeLoopClasses.insert(ObjectIdentifier(owner)).inserted {
            typealias ResizeLoopIMP = @convention(c) (NSWindow, Selector, AnyObject?) -> Bool
            let original = unsafeBitCast(method_getImplementation(method), to: ResizeLoopIMP.self)
            let block: @convention(block) (NSWindow, AnyObject?) -> Bool = { window, event in
                if MainActor.assumeIsolated({ RealFullScreen.isActive(on: window) }) {
                    return false
                }
                return original(window, resizeLoopSel, event)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
    }

    /// Disables rounded window corners on titled windows while in real full screen so all four
    /// display corners fill edge-to-edge (matching native full screen), then restores them on exit.
    private static func hookWindowCornersIfNeeded(for window: NSWindow) {
        typealias BoolGetterIMP = @convention(c) (AnyObject, Selector) -> Bool

        let isBoolEncoding: (Method) -> Bool = { method in
            guard let enc = method_getTypeEncoding(method) else { return false }
            let s = String(cString: enc)
            return s.hasPrefix("B") || s.hasPrefix("c")
        }

        let bottomCornerSel = Selector(("bottomCornerRounded"))
        if let (owner, method) = definingClass(for: type(of: window), selector: bottomCornerSel),
           isBoolEncoding(method),
           hookedWindowBottomCornerClasses.insert(ObjectIdentifier(owner)).inserted {
            let original = unsafeBitCast(method_getImplementation(method), to: BoolGetterIMP.self)
            let block: @convention(block) (NSWindow) -> Bool = { win in
                if MainActor.assumeIsolated({ RealFullScreen.isActive(on: win) }) {
                    return false
                }
                return original(win, bottomCornerSel)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        guard let frameView = window.contentView?.superview else { return }
        let frameClass: AnyClass = type(of: frameView)

        let topCornerSel = Selector(("topCornerRounded"))
        if let (owner, method) = definingClass(for: frameClass, selector: topCornerSel),
           isBoolEncoding(method),
           hookedFrameTopCornerClasses.insert(ObjectIdentifier(owner)).inserted {
            let original = unsafeBitCast(method_getImplementation(method), to: BoolGetterIMP.self)
            let block: @convention(block) (NSView) -> Bool = { view in
                if let win = view.window,
                   MainActor.assumeIsolated({ RealFullScreen.isActive(on: win) }) {
                    return false
                }
                return original(view, topCornerSel)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        if let (owner, method) = definingClass(for: frameClass, selector: bottomCornerSel),
           isBoolEncoding(method),
           hookedFrameBottomCornerClasses.insert(ObjectIdentifier(owner)).inserted {
            let original = unsafeBitCast(method_getImplementation(method), to: BoolGetterIMP.self)
            let block: @convention(block) (NSView) -> Bool = { view in
                if let win = view.window,
                   MainActor.assumeIsolated({ RealFullScreen.isActive(on: win) }) {
                    return false
                }
                return original(view, bottomCornerSel)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
    }

    private static func refreshWindowCorners(on window: NSWindow) {
        invokeVoidSelectorIfAvailable(Selector(("_updateWindowCornerMask")), on: window)
        invokeVoidSelectorIfAvailable(Selector(("_cornerMaskChanged")), on: window)
        if let frameView = window.contentView?.superview {
            invokeVoidSelectorIfAvailable(Selector(("_updateCornerInsets")), on: frameView)
            frameView.needsDisplay = true
        }
    }

    private static func invokeVoidSelectorIfAvailable(_ selector: Selector, on object: AnyObject) {
        guard let method = class_getInstanceMethod(type(of: object), selector),
              let enc = method_getTypeEncoding(method),
              String(cString: enc).hasPrefix("v") else { return }
        typealias VoidIMP = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(method_getImplementation(method), to: VoidIMP.self)(object, selector)
    }
}
