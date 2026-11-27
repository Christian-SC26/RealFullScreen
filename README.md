# RealFullScreen

Borderless full screen for macOS (`AppKit` and `SwiftUI`).

macOS native full screen opens a separate Space and draws a black bar across the MacBook camera notch row. `RealFullScreen` keeps your window on the active desktop and fills `screen.frame`, including the menu bar regions on both sides of the notch.

## Behavior

- You register an `NSWindow` with `RealFullScreen.install(on:)`. Clicking the green zoom button, pressing `Ctrl+Cmd+F`, or choosing View > Enter Full Screen toggles full screen on that window.
- Unregistered windows (Settings, auxiliary panels) keep standard macOS behavior.
- You can pick `hide`, `hover`, or `show` for the menu bar and Dock via `RealFullScreenConfiguration`.
- Setting `hideTitlebar` to `true` removes `.titled` and `.fullSizeContentView` while full screen stays active, preserving `firstResponder` and key/main focus.
- While full screen is active, `RealFullScreen` locks `minSize` and `maxSize` to `screen.frame.size` and blocks AppKit edge-resize cursors without removing `.resizable` from `styleMask`.
- `RealFullScreenState.shared` publishes `isMainWindowFullScreen` and `avoidsNotchInToolbar` via Observation so SwiftUI toolbars can move `.principal` items clear of the camera housing.
- SwiftUI views can attach via `.realFullScreen()` or `RealFullScreenInstaller`.
- Injection hosts can call `RealFullScreen.enableAutomaticInstall(autoEnter:)` to attach to eligible windows as they open.

## Installation

Add the package in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/Christian-SC26/RealFullScreen.git", branch: "main"),
]
```

Set `NSPrefersDisplaySafeAreaCompatibilityMode` to `false` in your `Info.plist` so macOS lets your window render into the top notch area.

## Usage

### SwiftUI

```swift
import RealFullScreen
import SwiftUI

struct ContentView: View {
    var body: some View {
        MainContent()
            .realFullScreen()
    }
}
```

### AppKit

```swift
import RealFullScreen

RealFullScreen.configure(
    RealFullScreenConfiguration(
        menuBar: .hide,
        dock: .hide,
        menuItemTitles: .english
    )
)
RealFullScreen.install(on: window)
```
