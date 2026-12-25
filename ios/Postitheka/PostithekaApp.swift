import GoogleSignIn
import PostithekaKit
import SwiftUI

@main
struct PostithekaApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                // Google's sign-in returns through the app's URL scheme (AUTH-002).
                .onOpenURL { GIDSignIn.sharedInstance.handle($0) }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Navigation titles are drawn by UIKit, out of reach of SwiftUI's styles. Here and
    /// not in `App.init`: touching UIKit that early loses the catalog's accent colour,
    /// and every control in the app comes out system blue.
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let cream = UIColor(named: "Cream") ?? .label
        UINavigationBar.appearance().largeTitleTextAttributes = [.foregroundColor: cream]
        UINavigationBar.appearance().titleTextAttributes = [.foregroundColor: cream]
        // What an earlier run left: its draft is gone, and these were for it (IOS-004).
        BackgroundUploader.shared.cancelLeftovers()
        MediaImport.clear()
        return true
    }

    /// iOS woke the app because uploads finished while it was off screen (IOS-004).
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == BackgroundUploader.identifier else { return completionHandler() }
        nonisolated(unsafe) let done = completionHandler
        BackgroundUploader.shared.deliverEvents { DispatchQueue.main.async { done() } }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if model.baseURL == nil {
            ContentUnavailableView(
                "No server",
                systemImage: "network.slash",
                description: Text("This build has no server address. Set API_BASE_URL in its configuration.")
            )
        } else if model.signedIn {
            // On the container, not on the tabs: the first run replaces them, and a task on the
            // tabs would not run for someone who starts there, then run again on the way back.
            SignedInView()
                .task {
                    await model.refresh()
                    await model.takeShared()
                }
                .onChange(of: phase) { _, now in
                    if now == .active { Task { await model.takeShared() } }
                }
        } else {
            SignInView()
        }
    }
}

/// The tabs, or the first run while there is nowhere to post (ONB-001). Until the first accounts
/// list arrives neither shows: the tabs would flash before the first run replaced them. A failed
/// load falls back to the tabs, so the first run is only ever shown for a list that came back empty.
private struct SignedInView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        if model.firstRun.isPending {
            // Neutral: no copy that would be wrong for someone who turns out to have accounts.
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Brand.night)
        } else if model.firstRun.isShown {
            FirstRunView()
        } else {
            TabView(selection: $model.tab) {
                Tab("Compose", systemImage: "square.and.pencil", value: .compose) { ComposerView() }
                Tab("Sent", systemImage: "tray.full", value: .sent) { SentView() }
                Tab("Accounts", systemImage: "person.2", value: .accounts) { AccountsView() }
            }
        }
    }
}
