import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject var store: NotificationStore
    @State private var patInput: String = ""
    @State private var advancedOpen: Bool = false
    @State private var testMessage: String?
    @State private var testInFlight: Bool = false
    @State private var showClearConfirm: Bool = false

    var body: some View {
        TabView {
            authTab
                .tabItem { Label("Authentication", systemImage: "key.fill") }
            mutedTab
                .tabItem { Label("Muted Repos", systemImage: "bell.slash") }
        }
        .padding()
        .frame(width: 520, height: 460)
    }

    // MARK: - Auth

    private var authTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("GitHub Connection")
                .font(.headline)

            connectionStatusView
            oauthFlowView
            advancedSection
            autoDoneHiddenSection
            clearAllSection

            Spacer()

            Divider()
            Text("Polling every \(Int(store.currentPollInterval))s (per GitHub's `X-Poll-Interval`).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var autoDoneHiddenSection: some View {
        if store.hasPAT {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Mark hidden notifications done on GitHub", isOn: Binding(
                    get: { store.autoDoneHidden },
                    set: { store.setAutoDoneHidden($0) }
                ))
                Text("Anything that doesn't reach this app's list — muted repos, plus reasons it never shows such as `subscribed`, `state_change` and `ci_activity` — is marked done on GitHub too. Turning this on clears the existing backlog right away.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var clearAllSection: some View {
        if store.hasPAT {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Start fresh").font(.subheadline.weight(.semibold))
                Text("Marks everything currently in your inbox as done on GitHub and clears the app. New notifications still arrive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let progress = store.clearProgress {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Marking done on GitHub… \(progress.done)/\(progress.total)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button("Clear all notifications", role: .destructive) {
                        showClearConfirm = true
                    }
                    .confirmationDialog("Mark everything done and clear?",
                                        isPresented: $showClearConfirm,
                                        titleVisibility: .visible) {
                        Button("Mark all done", role: .destructive) { store.clearAll() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Marks every current notification as done on GitHub and empties the app list. New notifications will still appear.")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var connectionStatusView: some View {
        if store.hasPAT {
            HStack {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                Text("Connected to GitHub.")
                Spacer()
                Button("Disconnect", role: .destructive) {
                    try? store.clearPAT()
                    testMessage = nil
                }
            }
        } else {
            Text("Sign in with your GitHub account. You'll be sent to github.com to authorize — no token to copy-paste.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var oauthFlowView: some View {
        switch store.oauthState {
        case .idle:
            if !store.hasPAT {
                Button {
                    store.connectToGitHub()
                } label: {
                    Label("Connect to GitHub", systemImage: "arrow.up.forward.app")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

        case .starting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Contacting GitHub…").font(.caption).foregroundStyle(.secondary)
            }

        case .waiting(let code, let url):
            VStack(alignment: .leading, spacing: 8) {
                Text("1. Enter this code on GitHub:").font(.subheadline)
                HStack {
                    Text(code)
                        .font(.system(.title2, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                        .padding(.vertical, 6).padding(.horizontal, 12)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy code")
                    Spacer()
                }
                Text("2. Open GitHub and paste it:").font(.subheadline)
                HStack {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("Open \(url.absoluteString)", systemImage: "safari")
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) { store.cancelOAuth() }
                }
                Text("Waiting for you to authorize…")
                    .font(.caption).foregroundStyle(.secondary)
            }

        case .authorized:
            HStack {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Authorized. Notifications will start arriving shortly.")
                Spacer()
                Button("OK") { store.dismissOAuthResult() }
            }

        case .failed(let msg):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Authorization failed.")
                }
                Text(msg).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Try again") { store.connectToGitHub() }
                    Button("Dismiss") { store.dismissOAuthResult() }
                }
            }
        }
    }

    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $advancedOpen) {
            VStack(alignment: .leading, spacing: 8) {
                Text("For environments where OAuth apps are blocked by your GitHub org, paste a Personal Access Token instead. Scopes: `notifications` (read).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                SecureField(store.hasPAT ? "•••••••••• (already set)" : "ghp_… or gho_…",
                            text: $patInput)
                    .textFieldStyle(.roundedBorder)

                HStack {
                    Button("Save PAT") {
                        do {
                            try store.setPAT(patInput)
                            patInput = ""
                            testMessage = "Saved."
                        } catch {
                            testMessage = "Save failed: \(error.localizedDescription)"
                        }
                    }
                    .disabled(patInput.isEmpty)

                    Button("Test connection") {
                        Task { await test() }
                    }
                    .disabled(patInput.isEmpty || testInFlight)
                }

                if let msg = testMessage {
                    Text(msg).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 6)
        } label: {
            Text("Advanced: use a Personal Access Token").font(.caption)
        }
    }

    // MARK: - Muted repos

    private var mutedTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Muted repositories")
                .font(.headline)
            Text("Team-wide activity from these repos is hidden — review requests to a team, team mentions, security alerts. Threads you're personally part of still break through: @mentions, PRs and issues you opened, anything assigned to you, and threads you've commented on. Your GitHub watch/subscription state is untouched.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if store.muteRules.isEmpty {
                Spacer()
                Text("No muted repos yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List {
                    ForEach(store.muteRules) { rule in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.repoFullName)
                                Text("Muted \(rule.mutedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Unmute") {
                                store.unmute(repoFullName: rule.repoFullName)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func test() async {
        testInFlight = true
        defer { testInFlight = false }
        do {
            let login = try await store.testPAT(patInput)
            testMessage = "Connected as \(login)."
        } catch {
            testMessage = "Failed: \(error.localizedDescription)"
        }
    }
}
