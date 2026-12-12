import SwiftUI

@main
struct CrossfadeApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var player = AudioPlayerManager()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(library)
                .environmentObject(player)
                .preferredColorScheme(.dark)
                .tint(library.accent.primary)
                .onAppear {
                    player.library = library
                    if ProcessInfo.processInfo.arguments.contains("-ui-testing-screenshots") {
                        player.seedUITestPreview()
                    }
                }
        }
    }
}
