import SwiftUI
import RecruiterRadarCore

extension Stage {
    var color: Color {
        switch self {
        case .outreach: .blue
        case .discussing: .cyan
        case .rtr: .purple
        case .submitted: .teal
        case .interview1, .interview2, .interview3Plus: .orange
        case .offer: .green
        case .rejected: .red
        case .withdrawn: .gray
        case .goneQuiet: .brown
        }
    }
}

struct StageBadge: View {
    let stage: Stage
    var body: some View {
        TintedBadge(text: stage.title, color: stage.color)
    }
}

/// What a single email did. Its colours are deliberately not `Stage.color` (e.g. shared job details are blue here).
struct EventBadge: View {
    let type: EventType
    var round: Int? = nil

    var body: some View {
        TintedBadge(text: label, color: color, weight: .medium)
    }

    private var label: String {
        if let round, [.interviewScheduled, .interviewCompleted].contains(type) {
            return type == .interviewScheduled ? "Interview \(round) scheduled" : "Interview \(round) done"
        }
        return type.title
    }

    private var color: Color {
        switch type {
        case .initialOutreach, .jobDetailsShared: .blue
        case .rtrRequested, .rtrSigned: .purple
        case .submittedToClient: .teal
        case .interviewInvitation, .interviewScheduled, .interviewCompleted: .orange
        case .offer, .rejectionRetracted: .green
        case .rejection: .red
        case .other: .gray
        }
    }
}
