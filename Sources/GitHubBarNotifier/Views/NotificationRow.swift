import SwiftUI
import AppKit

struct NotificationRow: View {
    let notification: GitHubNotification
    let prStatus: PullRequestStatus?
    let onMute: () -> Void
    let onMarkRead: () -> Void
    let onMarkDone: () -> Void

    /// Multi-select mode: show a checkbox instead of the swipe-to-done affordance,
    /// and make a tap toggle selection rather than open the thread.
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelect: () -> Void = {}

    @State private var rowWidth: CGFloat = 0
    @State private var revealAmount: CGFloat = 0

    private let doneButtonWidth: CGFloat = 64
    private let peekAmount: CGFloat = 18
    private let proximityZone: CGFloat = 150
    private let revealAnimation = Animation.easeOut(duration: 0.12)

    var body: some View {
        if isSelecting {
            rowContent
                .opacity(notification.unread ? 1 : 0.55)
                .background(Color(nsColor: .windowBackgroundColor))
        } else {
            ZStack(alignment: .trailing) {
                doneButton

                rowContent
                    .opacity(notification.unread ? 1 : 0.55)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .background(widthReader)
                    .offset(x: -revealAmount)
                    .animation(revealAnimation, value: revealAmount)
            }
            .clipped()
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    revealAmount = reveal(forCursorX: location.x)
                case .ended:
                    revealAmount = 0
                }
            }
        }
    }

    private var doneButton: some View {
        Button(action: onMarkDone) {
            VStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                Text("Done").font(.caption2)
            }
            .foregroundStyle(.white)
            .frame(width: doneButtonWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.green)
    }

    private var widthReader: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { rowWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { rowWidth = $0 }
        }
    }

    private func reveal(forCursorX cursorX: CGFloat) -> CGFloat {
        guard rowWidth > 0 else { return 0 }
        let proximityStart = rowWidth - proximityZone
        guard cursorX >= proximityStart else { return peekAmount }
        let fraction = min(1, (cursorX - proximityStart) / proximityZone)
        return peekAmount + fraction * (doneButtonWidth - peekAmount)
    }

    private var rowContent: some View {
        HStack(alignment: .top, spacing: 10) {
            leadingIndicator

            subjectIcon
                .frame(width: 20)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(notification.repository.fullName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(notification.subject.title)
                    .font(.body)
                    .lineLimit(2)
                Text(reasonLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !isSelecting {
                Button(action: onMute) {
                    Image(systemName: "bell.slash")
                }
                .buttonStyle(.borderless)
                .help("Mute this repo locally (does not unsubscribe on GitHub)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelecting {
                onToggleSelect()
            } else {
                if let url = notification.webURL {
                    NSWorkspace.shared.open(url)
                }
                onMarkRead()
            }
        }
    }

    /// A selection checkbox in multi-select mode, otherwise the unread dot.
    @ViewBuilder
    private var leadingIndicator: some View {
        if isSelecting {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .frame(width: 16)
                .padding(.top, 2)
        } else {
            Circle()
                .fill(Color.accentColor)
                .frame(width: 7, height: 7)
                .frame(width: 16, alignment: .leading)
                .padding(.top, 6)
                .opacity(notification.unread ? 1 : 0)
        }
    }

    @ViewBuilder
    private var subjectIcon: some View {
        if let prOcticon {
            OcticonView(octicon: prOcticon)
        } else {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
        }
    }

    private var prOcticon: Octicon? {
        guard notification.subject.type == "PullRequest" else { return nil }
        switch prStatus {
        case .merged:        return .merged
        case .closed:        return .pullRequestClosed
        case .draft:         return .pullRequestDraft
        case .open, .none:   return .pullRequestOpen
        }
    }

    private var icon: String {
        switch notification.subject.type {
        case "Issue":       return "exclamationmark.circle"
        case "Release":     return "tag"
        case "Discussion":  return "text.bubble"
        case "Commit":      return "checkmark.seal"
        // Dependabot / advisory alerts arrive under this subject type.
        case "RepositoryVulnerabilityAlert": return "exclamationmark.shield"
        default:            return "bell"
        }
    }

    private var reasonLabel: String {
        switch notification.reason {
        case "mention":          return "Mentioned"
        case "review_requested": return "Review requested"
        case "assign":           return "Assigned"
        case "author":           return "Author"
        case "comment":          return "Commented"
        case "subscribed":       return "Subscribed"
        case "team_mention":     return "Team mentioned"
        case "state_change":     return "State changed"
        case "security_alert":   return "Security alert"
        default: return notification.reason
                    .replacingOccurrences(of: "_", with: " ")
                    .capitalized
        }
    }
}
