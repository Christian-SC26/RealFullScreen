import AppKit
import RealFullScreen
import Testing

@Suite("RealFullScreen", .serialized)
@MainActor
struct RealFullScreenTests {
    @Test("Active presentation options hide menu bar and dock without mutually exclusive flags")
    func activePresentationOptionsAreValid() {
        RealFullScreen.configure(RealFullScreenConfiguration())
        let options = RealFullScreen.activePresentationOptions
        #expect(options.contains(.hideMenuBar))
        #expect(options.contains(.hideDock))
        #expect(!options.contains(.autoHideMenuBar))
        #expect(!options.contains(.autoHideDock))
        #expect(!options.contains(.autoHideToolbar))
        #expect(!options.contains(.disableProcessSwitching))
    }

    @Test("Configuration maps BarDisplayMode pairs to valid AppKit presentation options")
    func configurationPresentationOptionsMapping() {
        #expect(RealFullScreenConfiguration(menuBar: .hide, dock: .hide).presentationOptions == [.hideMenuBar, .hideDock])
        #expect(RealFullScreenConfiguration(menuBar: .hover, dock: .hide).presentationOptions == [.autoHideMenuBar, .hideDock])
        #expect(RealFullScreenConfiguration(menuBar: .hover, dock: .hover).presentationOptions == [.autoHideMenuBar, .autoHideDock])
        #expect(RealFullScreenConfiguration(menuBar: .hover, dock: .show).presentationOptions == [.autoHideMenuBar])
        #expect(RealFullScreenConfiguration(menuBar: .show, dock: .hide).presentationOptions == [.hideDock])
        #expect(RealFullScreenConfiguration(menuBar: .show, dock: .hover).presentationOptions == [.autoHideDock])
        #expect(RealFullScreenConfiguration(menuBar: .show, dock: .show).presentationOptions == [])
        // Invalid hideMenuBar + non-hideDock is normalized to [.hideMenuBar, .hideDock] so AppKit never throws.
        #expect(!RealFullScreenConfiguration(menuBar: .hide, dock: .hover).isValidMenuBarDockPair)
        #expect(RealFullScreenConfiguration(menuBar: .hide, dock: .hover).presentationOptions == [.hideMenuBar, .hideDock])
    }

    @Test("Toggle full screen shortcut matches Control-Command-F regardless of layout or caps lock")
    func toggleShortcutMatching() {
        #expect(RealFullScreen.isToggleFullScreenShortcut(keyCode: 3, modifiers: [.control, .command]))
        #expect(RealFullScreen.isToggleFullScreenShortcut(keyCode: 3, modifiers: [.control, .command, .capsLock]))
        #expect(!RealFullScreen.isToggleFullScreenShortcut(keyCode: 3, modifiers: [.command]))
        #expect(!RealFullScreen.isToggleFullScreenShortcut(keyCode: 3, modifiers: [.control, .command, .shift]))
        #expect(!RealFullScreen.isToggleFullScreenShortcut(keyCode: 0, modifiers: [.control, .command]))
    }

    @Test("Entering real full screen lets titled window span full physical screen without notch clamping and restores on exit")
    func enterAndExitPreservesFullDisplayFrame() throws {
        RealFullScreen.configure(RealFullScreenConfiguration())
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let originalFrame = NSRect(x: screen.visibleFrame.minX + 80, y: screen.visibleFrame.minY + 80, width: 720, height: 500)
        let window = NSWindow(
            contentRect: originalFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        defer { RealFullScreen.uninstall(from: window) }

        var enterCount = 0
        var exitCount = 0
        RealFullScreen.install(
            on: window,
            onDidEnter: { enterCount += 1 },
            onDidExit: { exitCount += 1 }
        )

        #expect(RealFullScreen.isInstalled(on: window))
        #expect(!RealFullScreen.isActive(on: window))
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))

        let originalMinSize = window.minSize
        let originalMaxSize = window.maxSize
        // Routing through standard NSWindow.toggleFullScreen enters real full screen.
        window.toggleFullScreen(nil)

        #expect(RealFullScreen.isActive(on: window))
        #expect(enterCount == 1)
        #expect(window.constrainFrameRect(screen.frame, to: screen) == screen.frame)
        #expect(window.frame == screen.frame)
        #expect(window.styleMask.contains(.resizable))
        #expect(window.minSize == screen.frame.size)
        #expect(window.maxSize == screen.frame.size)
        #expect(window.standardWindowButton(.zoomButton)?.isHidden == false)
        #expect(window.standardWindowButton(.zoomButton)?.isEnabled == true)
        #expect(window.hasShadow == false)
        #expect(window.isMovable == false)
        #expect(RealFullScreenState.shared.isMainWindowFullScreen == true)

        // Edge resize cursor lookup is suppressed while in full screen.
        let cursorSel = Selector(("_cursorForResizeDirection:"))
        if let method = class_getInstanceMethod(type(of: window), cursorSel) {
            typealias CursorIMP = @convention(c) (NSWindow, Selector, Int) -> NSCursor?
            let fn = unsafeBitCast(method_getImplementation(method), to: CursorIMP.self)
            #expect(fn(window, cursorSel, 1) == nil)
        }

        // Trying to resize from a screen edge or SwiftUI resetting minSize/maxSize stays locked.
        let attemptedShrink = NSRect(x: 100, y: 100, width: 600, height: 420)
        #expect(window.constrainFrameRect(attemptedShrink, to: screen) == screen.frame)
        window.minSize = NSSize(width: 600, height: 420)
        window.maxSize = NSSize(width: 900, height: 700)
        #expect(window.minSize == screen.frame.size)
        #expect(window.maxSize == screen.frame.size)

        // Exiting via green zoom button works and restores original frame and bounds.
        window.standardWindowButton(.zoomButton)?.performClick(nil)

        #expect(!RealFullScreen.isActive(on: window))
        #expect(exitCount == 1)
        #expect(window.styleMask.contains(.resizable))
        #expect(window.frame == originalFrame)
        #expect(window.minSize == originalMinSize)
        #expect(window.maxSize == originalMaxSize)
        #expect(window.hasShadow == true)
        #expect(window.isMovable == true)
        #expect(RealFullScreenState.shared.isMainWindowFullScreen == false)
    }

    @Test("Hiding titlebar strips .titled while keeping key/main focus and restores on exit")
    func hideTitlebarStripsAndRestores() throws {
        RealFullScreen.configure(RealFullScreenConfiguration(hideTitlebar: true))
        defer { RealFullScreen.configure(RealFullScreenConfiguration()) }

        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let originalFrame = NSRect(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.minY + 60, width: 640, height: 420)
        let window = NSWindow(
            contentRect: originalFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        defer { RealFullScreen.uninstall(from: window) }

        RealFullScreen.install(on: window)
        RealFullScreen.enter(window)

        #expect(!window.styleMask.contains(.titled))
        #expect(!window.styleMask.contains(.fullSizeContentView))
        #expect(window.canBecomeKey)
        #expect(window.canBecomeMain)

        RealFullScreen.exit(window)
        #expect(window.styleMask.contains(.titled))
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.frame == originalFrame)
    }

    @Test("Presentation options follow active full-screen windows and their child popovers")
    func presentationOptionsTrackFocusAndChildWindows() {
        RealFullScreen.configure(RealFullScreenConfiguration())
        let parent = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 640, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let popover = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 200, height: 150),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let other = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 500, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        parent.addChildWindow(popover, ordered: .above)
        defer {
            parent.removeChildWindow(popover)
            RealFullScreen.uninstall(from: parent)
        }

        RealFullScreen.install(on: parent)
        RealFullScreen.enter(parent)

        #expect(RealFullScreen.belongsToActiveWindow(parent))
        #expect(RealFullScreen.belongsToActiveWindow(popover))
        #expect(!RealFullScreen.belongsToActiveWindow(other))

        #expect(RealFullScreen.desiredPresentationOptions(appActive: true, keyWindow: parent, mainWindow: parent) == [.hideMenuBar, .hideDock])
        #expect(RealFullScreen.desiredPresentationOptions(appActive: true, keyWindow: popover, mainWindow: parent) == [.hideMenuBar, .hideDock])
        #expect(RealFullScreen.desiredPresentationOptions(appActive: true, keyWindow: other, mainWindow: other) == [])
        #expect(RealFullScreen.desiredPresentationOptions(appActive: false, keyWindow: parent, mainWindow: parent) == [])
    }

    @Test("Custom NSWindow subclasses overriding constrainFrameRect and toggleFullScreen are still intercepted")
    func customSubclassOverridesAreIntercepted() throws {
        RealFullScreen.configure(RealFullScreenConfiguration())
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let originalFrame = NSRect(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.minY + 60, width: 640, height: 420)
        let subclass = ClampingSubclassWindow(
            contentRect: originalFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let window: NSWindow = subclass
        defer { RealFullScreen.uninstall(from: window) }

        RealFullScreen.install(on: window)
        window.toggleFullScreen(nil)

        #expect(subclass.subclassToggleCalled == false)
        #expect(RealFullScreen.isActive(on: window))
        #expect(window.constrainFrameRect(screen.frame, to: screen) == screen.frame)
        #expect(window.frame == screen.frame)

        window.toggleFullScreen(nil)
        #expect(!RealFullScreen.isActive(on: window))
        #expect(window.frame == originalFrame)
    }

    @Test("Titled window disables rounded corners in real full screen and restores them on exit")
    func squareCornersInFullScreenAndRestoredOnExit() throws {
        RealFullScreen.configure(RealFullScreenConfiguration())
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let originalFrame = NSRect(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.minY + 60, width: 640, height: 420)
        let window = NSWindow(
            contentRect: originalFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        defer { RealFullScreen.uninstall(from: window) }

        let frameView = try #require(window.contentView?.superview)
        let callBool: (AnyObject, String) -> Bool? = { obj, selName in
            let sel = Selector((selName))
            guard let method = class_getInstanceMethod(type(of: obj), sel) else { return nil }
            typealias Fn = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(method_getImplementation(method), to: Fn.self)(obj, sel)
        }
        let isEffectiveRadiiZero: (NSWindow) -> Bool? = { win in
            let radiiSel = Selector(("_effectiveCornerRadii"))
            guard let method = class_getInstanceMethod(type(of: win), radiiSel) else { return nil }
            typealias ObjFn = @convention(c) (AnyObject, Selector) -> AnyObject?
            guard let radii = unsafeBitCast(method_getImplementation(method), to: ObjFn.self)(win, radiiSel) else {
                return nil
            }
            return callBool(radii, "isZero")
        }

        RealFullScreen.install(on: window)

        #expect(callBool(frameView, "topCornerRounded") == true)
        #expect(callBool(frameView, "bottomCornerRounded") == true)
        #expect(callBool(window, "bottomCornerRounded") == true)
        if let zeroBefore = isEffectiveRadiiZero(window) {
            #expect(zeroBefore == false)
        }

        RealFullScreen.enter(window)

        #expect(callBool(frameView, "topCornerRounded") == false)
        #expect(callBool(frameView, "bottomCornerRounded") == false)
        #expect(callBool(window, "bottomCornerRounded") == false)
        if let zeroDuring = isEffectiveRadiiZero(window) {
            #expect(zeroDuring == true)
        }

        RealFullScreen.exit(window)

        #expect(callBool(frameView, "topCornerRounded") == true)
        #expect(callBool(frameView, "bottomCornerRounded") == true)
        #expect(callBool(window, "bottomCornerRounded") == true)
        if let zeroAfter = isEffectiveRadiiZero(window) {
            #expect(zeroAfter == false)
        }
    }

    @Test("Borderless mode with RealFullScreenWindow uses public APIs, hides titlebar, and restores window chrome on exit")
    func borderlessModeWithPublicWindowSubclass() throws {
        RealFullScreen.configure(RealFullScreenConfiguration(mode: .borderless))
        defer { RealFullScreen.configure(RealFullScreenConfiguration()) }

        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let originalFrame = NSRect(x: screen.visibleFrame.minX + 70, y: screen.visibleFrame.minY + 70, width: 700, height: 480)
        let window = RealFullScreenWindow(
            contentRect: originalFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Board"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        defer { RealFullScreen.uninstall(from: window) }

        RealFullScreen.install(on: window)
        #expect(!RealFullScreen.isActive(on: window))
        #expect(!RealFullScreen.hidesTitlebar(on: window))

        window.toggleFullScreen(nil)

        #expect(RealFullScreen.isActive(on: window))
        #expect(RealFullScreen.activeMode(on: window) == .borderless)
        #expect(RealFullScreen.hidesTitlebar(on: window))
        #expect(RealFullScreenState.shared.isMainWindowFullScreen == true)
        #expect(RealFullScreenState.shared.isMainWindowTitlebarHidden == true)
        #expect(window.styleMask == [.borderless])
        #expect(window.frame == screen.frame)
        #expect(window.constrainFrameRect(screen.frame, to: screen) == screen.frame)
        #expect(window.canBecomeKey)
        #expect(window.canBecomeMain)
        #expect(window.hasShadow == false)
        #expect(window.isMovable == false)
        let toggleItem = NSMenuItem(title: "Toggle", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "")
        #expect(window.validateUserInterfaceItem(toggleItem) == true)

        window.toggleFullScreen(nil)

        #expect(!RealFullScreen.isActive(on: window))
        #expect(RealFullScreen.activeMode(on: window) == nil)
        #expect(!RealFullScreen.hidesTitlebar(on: window))
        #expect(RealFullScreenState.shared.isMainWindowFullScreen == false)
        #expect(RealFullScreenState.shared.isMainWindowTitlebarHidden == false)
        #expect(window.styleMask == [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        #expect(window.title == "Board")
        #expect(window.titleVisibility == .hidden)
        #expect(window.titlebarAppearsTransparent == true)
        #expect(window.toolbarStyle == .unified)
        #expect(window.frame == originalFrame)
        #expect(window.hasShadow == true)
        #expect(window.isMovable == true)
    }

    @Test("Switching between borderless and titled modes updates an already full-screen window in place")
    func liveModeSwitchWhileActive() throws {
        RealFullScreen.configure(RealFullScreenConfiguration(mode: .borderless))
        defer { RealFullScreen.configure(RealFullScreenConfiguration()) }

        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let originalFrame = NSRect(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.minY + 60, width: 640, height: 420)
        let window = RealFullScreenWindow(
            contentRect: originalFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        defer { RealFullScreen.uninstall(from: window) }

        RealFullScreen.install(on: window)
        RealFullScreen.enter(window)
        #expect(window.styleMask == [.borderless])
        #expect(RealFullScreen.activeMode(on: window) == .borderless)

        RealFullScreen.configure(RealFullScreenConfiguration(mode: .titled))
        #expect(RealFullScreen.isActive(on: window))
        #expect(RealFullScreen.activeMode(on: window) == .titled)
        #expect(window.styleMask.contains(.titled))
        #expect(window.styleMask.contains(.resizable))
        #expect(window.frame == screen.frame)

        RealFullScreen.configure(RealFullScreenConfiguration(mode: .borderless))
        #expect(RealFullScreen.isActive(on: window))
        #expect(RealFullScreen.activeMode(on: window) == .borderless)
        #expect(window.styleMask == [.borderless])
        #expect(window.frame == screen.frame)

        RealFullScreen.exit(window)
        #expect(window.frame == originalFrame)
        #expect(window.styleMask.contains(.titled))
    }
}

private final class ClampingSubclassWindow: NSWindow {
    var subclassToggleCalled = false

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        let limit = (screen ?? self.screen ?? NSScreen.main)?.visibleFrame ?? frameRect
        return frameRect.intersection(limit)
    }

    override func toggleFullScreen(_ sender: Any?) {
        subclassToggleCalled = true
    }
}
