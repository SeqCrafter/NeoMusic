import FrontAMNavigation
import SwiftUI

struct AccountAvatar: View {
    let size: CGFloat
    var enabledCount: Int = 0

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(red: 0.89, green: 0.23, blue: 0.35),
                                         Color(red: 0.69, green: 0.12, blue: 0.45)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

struct OpenAccountPageAction {
    var handler: (() -> Void)?

    func callAsFunction() -> Bool {
        guard let handler else { return false }
        handler()
        return true
    }
}

extension EnvironmentValues {
    @Entry var openAccountPage = OpenAccountPageAction()
}

struct AccountButton: View {
    @Environment(LxSourceStore.self) private var sources
    @Environment(\.openAccountPage) private var openAccountPage
    @Environment(\.colorScheme) private var colorScheme
    @State private var isPresented = false

    var body: some View {
        Button { if !openAccountPage() { isPresented = true } } label: {
            AccountAvatar(size: 36, enabledCount: sources.enabledScripts.count)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("设置")
        .accessibilityIdentifier("account.open")
        .sheet(isPresented: $isPresented) {
            AccountPage()
                .environment(sources)
                .preferredColorScheme(colorScheme)
                .presentationSizing(.page)
        }
    }
}

struct SidebarAccountFooter: View {
    @Environment(LxSourceStore.self) private var sources
    @Environment(\.openAccountPage) private var openAccountPage
    @Environment(\.colorScheme) private var colorScheme
    @State private var isPresented = false

    var body: some View {
        Button { if !openAccountPage() { isPresented = true } } label: {
            HStack(spacing: 10) {
                AccountAvatar(size: 32, enabledCount: sources.enabledScripts.count)
                VStack(alignment: .leading, spacing: 1) {
                    Text("音乐源")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(sources.enabledScripts.isEmpty ? "未导入脚本" : "\(sources.enabledScripts.count) 个已启用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 22)
            .padding(.trailing, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(.bar, ignoresSafeAreaEdges: .bottom)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Color(uiColor: .separator).opacity(0.35))
                    .frame(height: 0.5)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("设置")
        .accessibilityIdentifier("sidebar.account.open")
        .sheet(isPresented: $isPresented) {
            AccountPage()
                .environment(sources)
                .preferredColorScheme(colorScheme)
                .presentationSizing(.page)
        }
    }
}

struct AccountToolbar: ToolbarContent {
    @Environment(\.frontAMSidebarVisible) private var sidebarVisible

    var body: some ToolbarContent {
        if !sidebarVisible {
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) { AccountButton() }
        }
    }
}
