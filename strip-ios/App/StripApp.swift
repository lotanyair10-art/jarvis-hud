import SwiftUI

/// One app for both devices: on the iPhone it is the thin strip (trackpad, shortcuts, keyboard, second screen,
/// and the iPad's mirrored screen); on the iPad it is the workspace the strip drives, plus the screen broadcast.
@main
struct StripApp: App {
    var body: some Scene {
        WindowGroup {
            if UIDevice.current.userInterfaceIdiom == .pad {
                HostScreen().ignoresSafeArea()
            } else {
                PhoneRoot()
            }
        }
    }
}

struct HostScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> HostViewController { HostViewController() }
    func updateUIViewController(_ controller: HostViewController, context: Context) {}
}
