import AppKit
import RealFullScreenPublic
import Testing

@Suite("RealFullScreenPublic", .serialized)
@MainActor
struct RealFullScreenPublicTests {
    @Test("Presentation options mapping stays valid and never mixes hide with autoHide")
    func presentationOptionsMapping() {
        #expect(RealFullScreenConfiguration(menuBar: .hide, dock: .hide).presentationOptions == [.hideMenuBar, .hideDock])
        #expect(RealFullScreenConfiguration(menuBar: .hover, dock: .hide).presentationOptions == [.autoHideMenuBar, .hideDock])
        #expect(RealFullScreenConfiguration(menuBar: .hover, dock: .hover).presentationOptions == [.autoHideMenuBar, .autoHideDock])
        #expect(RealFullScreenConfiguration(menuBar: .hide, dock: .hover).presentationOptions == [.hideMenuBar, .hideDock])
    }

    @Test("RealFullScreenWindow enters borderless full screen and restores titlebar chrome on exit")
    func enterAndExitBorderless() throws {
        RealFullScreen.configure(RealFullScreenConfiguration())
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let originalFrame = NSRect(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.minY + 60, width: 700, height: 480)
        let window = RealFullScreenWindow(
            contentRect: originalFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Veld"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        defer { RealFullScreen.uninstall(from: window) }

        var enters = 0
        var exits = 0
        RealFullScreen.install(on: window, onDidEnter: { enters += 1 }, onDidExit: { exits += 1 })

        window.toggleFullScreen(nil)

        #expect(enters == 1)
        #expect(RealFullScreen.isActive(on: window))
        #expect(RealFullScreen.hidesTitlebar(on: window))
        #expect(RealFullScreenState.shared.isMainWindowFullScreen)
        #expect(RealFullScreenState.shared.isMainWindowTitlebarHidden)
        #expect(window.styleMask == [.borderless])
        #expect(window.frame == screen.frame)
        #expect(window.canBecomeKey)
        #expect(window.canBecomeMain)
        #expect(window.hasShadow == false)
        #expect(window.isMovable == false)
        let item = NSMenuItem(title: "Toggle", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "")
        #expect(window.validateUserInterfaceItem(item))

        window.toggleFullScreen(nil)

        #expect(exits == 1)
        #expect(!RealFullScreen.isActive(on: window))
        #expect(!RealFullScreen.hidesTitlebar(on: window))
        #expect(!RealFullScreenState.shared.isMainWindowFullScreen)
        #expect(!RealFullScreenState.shared.isMainWindowTitlebarHidden)
        #expect(window.styleMask == [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        #expect(window.title == "Veld")
        #expect(window.titleVisibility == .hidden)
        #expect(window.titlebarAppearsTransparent == true)
        #expect(window.toolbarStyle == .unified)
        #expect(window.frame == originalFrame)
        #expect(window.hasShadow == true)
        #expect(window.isMovable == true)
    }

    @Test("Auxiliary windows inherit full-screen presentation options while a full-screen window stays visible")
    func auxiliaryWindowKeepsFullScreenPresentationOptions() throws {
        RealFullScreen.configure(RealFullScreenConfiguration(menuBar: .hide, dock: .hide))
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let frame = NSRect(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.minY + 40, width: 640, height: 420)

        let fullScreenWindow = RealFullScreenWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        let secondWindow = RealFullScreenWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        let settingsWindow = NSWindow(
            contentRect: NSRect(x: frame.minX + 40, y: frame.minY + 40, width: 480, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        defer {
            fullScreenWindow.orderOut(nil)
            secondWindow.orderOut(nil)
            settingsWindow.orderOut(nil)
            RealFullScreen.uninstall(from: fullScreenWindow)
            RealFullScreen.uninstall(from: secondWindow)
        }

        RealFullScreen.install(on: fullScreenWindow)
        RealFullScreen.install(on: secondWindow)
        fullScreenWindow.orderFront(nil)
        RealFullScreen.enter(fullScreenWindow)

        // Opening Settings (an unregistered auxiliary window) keeps the full-screen presentation options.
        #expect(RealFullScreen.desiredPresentationOptions(
            appActive: true,
            keyWindow: settingsWindow,
            mainWindow: settingsWindow
        ) == [.hideMenuBar, .hideDock])

        // Focusing another managed window that is NOT in full screen restores normal presentation options.
        #expect(RealFullScreen.desiredPresentationOptions(
            appActive: true,
            keyWindow: secondWindow,
            mainWindow: secondWindow
        ) == [])

        // Switching to another app always restores normal presentation options.
        #expect(RealFullScreen.desiredPresentationOptions(
            appActive: false,
            keyWindow: settingsWindow,
            mainWindow: settingsWindow
        ) == [])

        // Exiting full screen restores normal presentation options even while Settings is open.
        RealFullScreen.exit(fullScreenWindow)
        #expect(RealFullScreen.desiredPresentationOptions(
            appActive: true,
            keyWindow: settingsWindow,
            mainWindow: settingsWindow
        ) == [])
    }
}
