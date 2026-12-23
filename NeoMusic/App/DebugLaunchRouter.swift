#if DEBUG
import SwiftUI

@MainActor
enum DebugLaunchRouter {
    static func argument(_ key: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: key) else { return nil }
        return arguments.dropFirst(index + 1).first
    }

    static var isPreviewLaunch: Bool {
        accountPreviewState != nil
    }

    @ViewBuilder
    static func previewRoot() -> some View {
        if let state = accountPreviewState {
            AccountPreviewRoot(state: state)
        }
    }

    private static var accountPreviewState: String? {
        guard let state = argument("-accountPreview") else { return nil }
        return ["sources", "settings"].contains(state) ? state : nil
    }
}
#endif
