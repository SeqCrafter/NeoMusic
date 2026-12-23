#if DEBUG
import SwiftUI

struct AccountPreviewRoot: View {
    let state: String
    @State private var isPresented = false

    var body: some View {
        Color(.systemBackground)
            .ignoresSafeArea()
            .sheet(isPresented: $isPresented) {
                AccountPage(initialRoute: state == "sources" ? .sources : nil)
                    .environment(LxSourceStore.shared)
                    .presentationSizing(.page)
            }
            .task { isPresented = true }
    }
}

#Preview("设置") {
    AccountPreviewRoot(state: "settings").environment(PlaylistLibrary(playlists: []))
}
#Preview("音乐源") {
    AccountPreviewRoot(state: "sources").environment(PlaylistLibrary(playlists: []))
}
#endif
