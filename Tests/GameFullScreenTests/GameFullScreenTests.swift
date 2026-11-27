import AppKit
import GameFullScreen
import Testing

@Suite("GameFullScreen", .serialized)
@MainActor
struct GameFullScreenTests {
    @Test("Active presentation options hide menu bar and dock without mutually exclusive flags")
    func activePresentationOptionsAreValid() {
        GameFullScreen.configure(GameFullScreenConfiguration())
        let options = GameFullScreen.activePresentationOptions
        #expect(options.contains(.hideMenuBar))
        #expect(options.contains(.hideDock))
        #expect(!options.contains(.autoHideMenuBar))
        #expect(!options.contains(.autoHideDock))
        #expect(!options.contains(.autoHideToolbar))
        #expect(!options.contains(.disableProcessSwitching))
    }

    @Test("Configuration maps BarDisplayMode pairs to valid AppKit presentation options")
    func configurationPresentationOptionsMapping() {
        #expect(GameFullScreenConfiguration(menuBar: .hide, dock: .hide).presentationOptions == [.hideMenuBar, .hideDock])
        #expect(GameFullScreenConfiguration(menuBar: .hover, dock: .hide).presentationOptions == [.autoHideMenuBar, .hideDock])
        #expect(GameFullScreenConfiguration(menuBar: .hover, dock: .hover).presentationOptions == [.autoHideMenuBar, .autoHideDock])
        #expect(GameFullScreenConfiguration(menuBar: .hover, dock: .show).presentationOptions == [.autoHideMenuBar])
        #expect(GameFullScreenConfiguration(menuBar: .show, dock: .hide).presentationOptions == [.hideDock])
        #expect(GameFullScreenConfiguration(menuBar: .show, dock: .hover).presentationOptions == [.autoHideDock])
        #expect(GameFullScreenConfiguration(menuBar: .show, dock: .show).presentationOptions == [])
        // Invalid hideMenuBar + non-hideDock is normalized to [.hideMenuBar, .hideDock] so AppKit never throws.
        #expect(!GameFullScreenConfiguration(menuBar: .hide, dock: .hover).isValidMenuBarDockPair)
        #expect(GameFullScreenConfiguration(menuBar: .hide, dock: .hover).presentationOptions == [.hideMenuBar, .hideDock])
    }

    @Test("Toggle full screen shortcut matches Control-Command-F regardless of layout or caps lock")
    func toggleShortcutMatching() {
        #expect(GameFullScreen.isToggleFullScreenShortcut(keyCode: 3, modifiers: [.control, .command]))
        #expect(GameFullScreen.isToggleFullScreenShortcut(keyCode: 3, modifiers: [.control, .command, .capsLock]))
        #expect(!GameFullScreen.isToggleFullScreenShortcut(keyCode: 3, modifiers: [.command]))
        #expect(!GameFullScreen.isToggleFullScreenShortcut(keyCode: 3, modifiers: [.control, .command, .shift]))
        #expect(!GameFullScreen.isToggleFullScreenShortcut(keyCode: 0, modifiers: [.control, .command]))
    }

    @Test("Entering game full screen lets titled window span full physical screen without notch clamping and restores on exit")
    func enterAndExitPreservesFullDisplayFrame() throws {
        GameFullScreen.configure(GameFullScreenConfiguration())
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let originalFrame = NSRect(x: screen.visibleFrame.minX + 80, y: screen.visibleFrame.minY + 80, width: 720, height: 500)
        let window = NSWindow(
            contentRect: originalFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        defer { GameFullScreen.uninstall(from: window) }

        var enterCount = 0
        var exitCount = 0
        GameFullScreen.install(
            on: window,
            onDidEnter: { enterCount += 1 },
            onDidExit: { exitCount += 1 }
        )

        #expect(GameFullScreen.isInstalled(on: window))
        #expect(!GameFullScreen.isActive(on: window))
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))

        let originalMinSize = window.minSize
        let originalMaxSize = window.maxSize
        // Routing through standard NSWindow.toggleFullScreen enters game full screen.
        window.toggleFullScreen(nil)

        #expect(GameFullScreen.isActive(on: window))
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
        #expect(GameFullScreenState.shared.isMainWindowFullScreen == true)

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

        #expect(!GameFullScreen.isActive(on: window))
        #expect(exitCount == 1)
        #expect(window.styleMask.contains(.resizable))
        #expect(window.frame == originalFrame)
        #expect(window.minSize == originalMinSize)
        #expect(window.maxSize == originalMaxSize)
        #expect(window.hasShadow == true)
        #expect(window.isMovable == true)
        #expect(GameFullScreenState.shared.isMainWindowFullScreen == false)
    }

    @Test("Hiding titlebar strips .titled while keeping key/main focus and restores on exit")
    func hideTitlebarStripsAndRestores() throws {
        GameFullScreen.configure(GameFullScreenConfiguration(hideTitlebar: true))
        defer { GameFullScreen.configure(GameFullScreenConfiguration()) }

        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let originalFrame = NSRect(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.minY + 60, width: 640, height: 420)
        let window = NSWindow(
            contentRect: originalFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        defer { GameFullScreen.uninstall(from: window) }

        GameFullScreen.install(on: window)
        GameFullScreen.enter(window)

        #expect(!window.styleMask.contains(.titled))
        #expect(!window.styleMask.contains(.fullSizeContentView))
        #expect(window.canBecomeKey)
        #expect(window.canBecomeMain)

        GameFullScreen.exit(window)
        #expect(window.styleMask.contains(.titled))
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.frame == originalFrame)
    }

    @Test("Presentation options follow active full-screen windows and their child popovers")
    func presentationOptionsTrackFocusAndChildWindows() {
        GameFullScreen.configure(GameFullScreenConfiguration())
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
            GameFullScreen.uninstall(from: parent)
        }

        GameFullScreen.install(on: parent)
        GameFullScreen.enter(parent)

        #expect(GameFullScreen.belongsToActiveWindow(parent))
        #expect(GameFullScreen.belongsToActiveWindow(popover))
        #expect(!GameFullScreen.belongsToActiveWindow(other))

        #expect(GameFullScreen.desiredPresentationOptions(appActive: true, keyWindow: parent, mainWindow: parent) == [.hideMenuBar, .hideDock])
        #expect(GameFullScreen.desiredPresentationOptions(appActive: true, keyWindow: popover, mainWindow: parent) == [.hideMenuBar, .hideDock])
        #expect(GameFullScreen.desiredPresentationOptions(appActive: true, keyWindow: other, mainWindow: other) == [])
        #expect(GameFullScreen.desiredPresentationOptions(appActive: false, keyWindow: parent, mainWindow: parent) == [])
    }

    @Test("Custom NSWindow subclasses overriding constrainFrameRect and toggleFullScreen are still intercepted")
    func customSubclassOverridesAreIntercepted() throws {
        GameFullScreen.configure(GameFullScreenConfiguration())
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let originalFrame = NSRect(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.minY + 60, width: 640, height: 420)
        let subclass = ClampingSubclassWindow(
            contentRect: originalFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let window: NSWindow = subclass
        defer { GameFullScreen.uninstall(from: window) }

        GameFullScreen.install(on: window)
        window.toggleFullScreen(nil)

        #expect(subclass.subclassToggleCalled == false)
        #expect(GameFullScreen.isActive(on: window))
        #expect(window.constrainFrameRect(screen.frame, to: screen) == screen.frame)
        #expect(window.frame == screen.frame)

        window.toggleFullScreen(nil)
        #expect(!GameFullScreen.isActive(on: window))
        #expect(window.frame == originalFrame)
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
