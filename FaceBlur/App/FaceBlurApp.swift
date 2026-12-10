import SwiftUI

@main
struct FaceBlurApp: App {
    @StateObject private var store = EditorStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}
