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

    @Test("Edge reveal hides hover bars until armed and never asks AppKit for hideMenuBar with a shown Dock")
    func edgeRevealOptions() {
        let both = RealFullScreenConfiguration(menuBar: .hover, dock: .hover, revealsAtScreenEdge: true)
        #expect(both.presentationOptions(menuBarArmed: false, dockArmed: false) == [.hideMenuBar, .hideDock])
        #expect(both.presentationOptions(menuBarArmed: true, dockArmed: false) == [.autoHideMenuBar, .autoHideDock])
        #expect(both.presentationOptions(menuBarArmed: false, dockArmed: true) == [.autoHideMenuBar, .autoHideDock])
        let dockOnly = RealFullScreenConfiguration(menuBar: .hide, dock: .hover, revealsAtScreenEdge: true)
        #expect(dockOnly.isValidMenuBarDockPair)
        #expect(dockOnly.presentationOptions(menuBarArmed: true, dockArmed: false) == [.hideMenuBar, .hideDock])
        #expect(dockOnly.presentationOptions(menuBarArmed: false, dockArmed: true) == [.autoHideMenuBar, .autoHideDock])
        let menuOnly = RealFullScreenConfiguration(menuBar: .hover, dock: .hide, revealsAtScreenEdge: true)
        #expect(menuOnly.presentationOptions(menuBarArmed: true, dockArmed: false) == [.autoHideMenuBar, .hideDock])
    }

    @Test("Edge reveal arms at the very edge and lets go below the menu bar or away from the Dock")
    func edgeRevealRules() {
        let screen = EdgeReveal.Screen(frame: CGRect(x: 0, y: 0, width: 1800, height: 1169), menuBarHeight: 37)
        func next(_ x: CGFloat, _ y: CGFloat, menu: Bool = false, dock: Bool = false, menuHover: Bool = true) -> (Bool, Bool) {
            let r = EdgeReveal.next(pointer: CGPoint(x: x, y: y), screen: screen, menuBarHover: menuHover, dockHover: true,
                                    menuBarArmed: menu, dockArmed: dock)
            return (r.menuBar, r.dock)
        }
        #expect(next(40, 1169 - 20) == (false, false)) // near the left edge but not at it: nothing
        #expect(next(400, 1169 - 20) == (false, false))
        #expect(next(400, 1169) == (true, false))
        #expect(next(400, 1169 - 20, menu: true) == (true, false))
        #expect(next(400, 1169 - 40, menu: true) == (false, false))
        #expect(next(900, 0) == (false, true))
        #expect(next(900, 100, dock: true) == (false, true))
        #expect(next(900, 300, dock: true) == (false, false))
        #expect(next(0, 1160, menuHover: false) == (false, false)) // top-left corner: no menu bar slipping out
        #expect(next(3000, 0, menu: true, dock: true) == (false, false)) // another display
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
