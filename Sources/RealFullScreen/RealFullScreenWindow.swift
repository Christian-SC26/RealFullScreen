import AppKit

/// Public-API `NSWindow` subclass for App Store–safe `.borderless` real full screen.
///
/// Overrides only public `NSWindow` methods so `RealFullScreen` needs zero method swizzling
/// and zero private AppKit selectors when `RealFullScreenConfiguration.mode == .borderless`.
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
