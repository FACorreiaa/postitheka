import AuthenticationServices
import PostithekaKit
import SwiftUI

/// In place of the tabs while there is nowhere to post (ONB-001). It leaves by itself when the
/// first account is connected: `FirstRun` derives it from the accounts list.
struct FirstRunView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var opening: Platform?
    @State private var failure: String?
    @State private var connectingDiscord = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 8) {
                        Image("Mascot")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 112)
                            .accessibilityHidden(true)
                        Text("Where should your posts go?")
                            .font(.title2.bold())
                            .foregroundStyle(Brand.cream)
                            .accessibilityAddTraits(.isHeader)
                        Text("Connect a destination, or skip: WhatsApp and Reddit need no account.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                if let failure {
                    Section { Text(failure).foregroundStyle(.red) }.brandRow()
                }

                ConnectDestinations(opening: opening, connectingDiscord: $connectingDiscord) { await connect($0) }

                Section {
                    // Below the connect rows in weight: secondary, not the gold tint. The line at
                    // the top says why skipping works: an assisted stamp is always in the composer.
                    Button("Skip for now") { model.firstRun.skip() }
                        .foregroundStyle(.secondary)
                }
                .brandRow()
            }
            .brandBackdrop()
            .sheet(isPresented: $connectingDiscord) { ConnectDiscordView() }
        }
    }

    /// Success needs no message here: the refreshed accounts list replaces this screen with the
    /// tabs. A failure stays on screen.
    private func connect(_ platform: Platform) async {
        opening = platform
        failure = nil
        if case .failed(let message) = await model.connect(platform, in: webAuthentication) {
            failure = message
        }
        opening = nil
    }
}
