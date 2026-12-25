import SwiftUI

struct ContentView: View {
    @State private var store = AppStore()
    @State private var bookLibrary = BookLibrary()
    @State private var opdsCatalogs = OPDSCatalogStore()
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let scheme = ReadingTheme.effectiveColorScheme(
            appearance: store.appearanceMode,
            systemScheme: systemColorScheme
        )
        let readingTheme = store.colorTheme
        let tokens = readingTheme.tokens(for: scheme)
        TabView {
            Tab("订阅", systemImage: "newspaper") {
                FeedsListView()
            }
            Tab("对话", systemImage: "bubble.left.and.bubble.right") {
                AIChatView()
            }
            Tab("书籍", systemImage: "books.vertical") {
                BookshelfView()
            }
            Tab("设置", systemImage: "gearshape") {
                SettingsView()
            }
        }
        .tint(tokens.accent)
        .environment(store)
        .environment(bookLibrary)
        .environment(opdsCatalogs)
        .onReceive(NotificationCenter.default.publisher(for: .harborBookDataDidImport)) { _ in
            bookLibrary.load()
            opdsCatalogs.load()
        }
        .environment(\.theme, tokens)
        .environment(\.readingTheme, readingTheme.colors(for: scheme))
        .environment(\.appFontFamily, store.appFontFamily)
        .preferredColorScheme(store.appearanceMode.preferredColorScheme)
        .onChange(of: scenePhase) { _, phase in
            // 进入后台立即刷盘，缩短防抖崩溃窗口
            if phase == .background || phase == .inactive {
                store.flushPendingFeedsPersist()
            }
        }
        .onAppear {
            // 预热网络监视，供书籍 TTS 离线策略使用（不影响 RSS）
            _ = NetworkReachability.shared
        }
        .safeAreaInset(edge: .top) {
            if let msg = store.loadFailureMessage, !msg.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("数据加载问题")
                        .font(.headline)
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Button("知道了") {
                        store.loadFailureMessage = nil
                    }
                    .font(.caption.weight(.semibold))
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.4))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("数据加载失败提示")
            }
        }
    }
}
