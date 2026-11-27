import AppKit
import SwiftUI

/// Zero-size background view that attaches `RealFullScreen` to its hosting SwiftUI `NSWindow`.
public struct RealFullScreenInstaller: NSViewRepresentable {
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
            RealFullScreen.install(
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
    /// Installs `RealFullScreen` on the hosting `NSWindow` of this SwiftUI view.
    func realFullScreen(
        managesMainToolbarState: Bool = true,
        onDidEnter: (@MainActor () -> Void)? = nil,
        onDidExit: (@MainActor () -> Void)? = nil
    ) -> some View {
        background(
            RealFullScreenInstaller(
                managesMainToolbarState: managesMainToolbarState,
                onDidEnter: onDidEnter,
                onDidExit: onDidExit
            )
        )
    }
}
