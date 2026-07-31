import SwiftUI
import AppKit

struct MenuContentView: View {
    @EnvironmentObject var store: NotificationStore
    @Environment(\.openWindow) private var openWindow

    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            header
            if let error = store.lastError {
                errorBanner(error)
            }
            Divider()
            body(for: store)
            if isSelecting {
                Divider()
                selectionBar
            }
        }
    }

    @ViewBuilder
    private func body(for store: NotificationStore) -> some View {
        if !store.hasPAT {
            emptyState(
                title: "No GitHub token",
                subtitle: "Add a Personal Access Token in Settings to get started."
            )
        } else if store.visibleNotifications.isEmpty && !store.isBackfilling {
            emptyState(
                title: "No notifications",
                subtitle: store.lastError ?? "You're all caught up."
            )
        } else {
            List {
                ForEach(store.visibleNotifications) { n in
                    NotificationRow(
                        notification: n,
                        prStatus: store.prStatuses[n.id],
                        onMute: { store.mute(repoFullName: n.repository.fullName) },
                        onMarkRead: { store.markRead(n.id) },
                        onMarkDone: { store.markDone(n.id) },
                        isSelecting: isSelecting,
                        isSelected: selectedIDs.contains(n.id),
                        onToggleSelect: { toggleSelection(n.id) }
                    )
                    .listRowInsets(EdgeInsets())
                }
                if store.isBackfilling {
                    loadingRow
                        .listRowInsets(EdgeInsets())
                }
            }
            .listStyle(.plain)
        }
    }

    /// Errors used to render only as the empty-state subtitle, so a failure while
    /// the list had content was completely silent.
    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Loading more…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 10)
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Button("Cancel") { endSelection() }
                .buttonStyle(.borderless)
            Button(allVisibleSelected ? "Deselect all" : "Select all") { toggleSelectAll() }
                .buttonStyle(.borderless)
            Spacer()
            Button(selectedIDs.isEmpty ? "Mark selected done"
                                       : "Mark \(selectedIDs.count) done") {
                store.markDone(Array(selectedIDs))
                endSelection()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(selectedIDs.isEmpty)
        }
        .padding(12)
    }

    private var visibleIDs: [String] { store.visibleNotifications.map(\.id) }

    private var allVisibleSelected: Bool {
        !visibleIDs.isEmpty && visibleIDs.allSatisfy(selectedIDs.contains)
    }

    private func toggleSelectAll() {
        selectedIDs = allVisibleSelected ? [] : Set(visibleIDs)
    }

    private func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    private func endSelection() {
        isSelecting = false
        selectedIDs.removeAll()
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("GitHub — \(store.unreadCount) unread")
                .font(.headline)
            Spacer()
            Button {
                if isSelecting { endSelection() } else { isSelecting = true }
            } label: {
                Image(systemName: "checklist")
                    .foregroundStyle(isSelecting ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.borderless)
            .help(isSelecting ? "Exit selection" : "Select multiple")
            .disabled(!store.hasPAT || store.visibleNotifications.isEmpty)

            Button {
                store.refreshNow()
            } label: {
                if store.isRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .help("Refresh now")

            Button {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings")

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.borderless)
            .help("Quit")
        }
        .padding(12)
    }

    private func emptyState(title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Text(title).font(.headline)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
