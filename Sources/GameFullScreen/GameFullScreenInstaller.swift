import AppKit
import SwiftUI

/// Zero-size background view that attaches `GameFullScreen` to its hosting SwiftUI `NSWindow`.
public struct GameFullScreenInstaller: NSViewRepresentable {
    public let managesMainToolbarState: Bool
    public let onDidEnter: (@MainActor () -> Void)?
    public let onDidExit: (@MainActor () -> Void)?

    public init(
        managesMainToolbarState: Bool = true,
        onDidEnter: (@MainActor () -> Void)? = nil,
        onDidExit: (@MainActor () -> Void)? = nil
    ) {
        self.managesMainToolbarState = managesMainToolbarState
        self.onDidEnter = onDidEnter
        self.onDidExit = onDidExit
    }

    public func makeNSView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.managesMainToolbarState = managesMainToolbarState
        view.onDidEnter = onDidEnter
        view.onDidExit = onDidExit
        return view
    }

    public func updateNSView(_ nsView: InstallerView, context: Context) {
        nsView.managesMainToolbarState = managesMainToolbarState
        nsView.onDidEnter = onDidEnter
        nsView.onDidExit = onDidExit
        nsView.installIfPossible()
    }

    public final class InstallerView: NSView {
        var managesMainToolbarState = true
        var onDidEnter: (@MainActor () -> Void)?
        var onDidExit: (@MainActor () -> Void)?

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installIfPossible()
            DispatchQueue.main.async { [weak self] in
                self?.installIfPossible()
            }
        }

        func installIfPossible() {
            guard let window else { return }
            GameFullScreen.install(
                on: window,
                managesMainToolbarState: managesMainToolbarState,
                onDidEnter: onDidEnter,
                onDidExit: onDidExit
            )
        }

        public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

public extension View {
    /// Installs `GameFullScreen` on the hosting `NSWindow` of this SwiftUI view.
    func gameFullScreen(
        managesMainToolbarState: Bool = true,
        onDidEnter: (@MainActor () -> Void)? = nil,
        onDidExit: (@MainActor () -> Void)? = nil
    ) -> some View {
        background(
            GameFullScreenInstaller(
                managesMainToolbarState: managesMainToolbarState,
                onDidEnter: onDidEnter,
                onDidExit: onDidExit
            )
        )
    }
}
