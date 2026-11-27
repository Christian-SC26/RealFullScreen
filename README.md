# GameFullScreen

Borderless / game-style full screen for macOS (`AppKit` and `SwiftUI`).

Instead of creating a separate macOS Space with a black bar across the camera-notch region, `GameFullScreen` stretches registered `NSWindow`s across the full physical `screen.frame` (occupying the menu-bar area on both sides of the notch) and manages `NSApp.presentationOptions` based on active window/popover focus.

## Features

- Intercepts the green traffic-light button, `⌃⌘F` (layout-independent), and `View → Enter/Exit Full Screen` (`NSWindow.toggleFullScreen(_:)`).
- Leaves unregistered windows (Settings, auxiliary panels) with standard macOS behavior.
- Configurable menu bar and Dock visibility (`hide`, `hover`, `show`) with AppKit constraint safety.
- Optional title bar / toolbar hiding (`hideTitlebar`) that preserves `firstResponder` and key/main focusability.
- Locks window bounds and suppresses edge-resize cursors/tracking while keeping the green button enabled.
- `@Observable` `GameFullScreenState.shared` (`isMainWindowFullScreen`, `avoidsNotchInToolbar`) for notch-aware SwiftUI toolbars.
- SwiftUI `.gameFullScreen()` modifier and `GameFullScreenInstaller` view.
- Opt-in automatic window discovery (`GameFullScreen.enableAutomaticInstall(autoEnter:)`) for runtime injection hosts.

## Installation

Add `GameFullScreen` via Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/Christian-SC26/GameFullScreen.git", branch: "main"),
]
```

> **Note:** To allow windows to cover the camera-notch top area on MacBooks with a notch, set `NSPrefersDisplaySafeAreaCompatibilityMode` to `false` in your app's `Info.plist`.

## Usage

### SwiftUI

```swift
import GameFullScreen
import SwiftUI

struct ContentView: View {
    var body: some View {
        MainContent()
            .gameFullScreen()
    }
}
```

### AppKit

```swift
import GameFullScreen

GameFullScreen.configure(
    GameFullScreenConfiguration(
        menuBar: .hide,
        dock: .hide,
        menuItemTitles: .english
    )
)
GameFullScreen.install(on: window)
```
