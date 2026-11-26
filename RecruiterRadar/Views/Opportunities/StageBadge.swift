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
        Text(stage.title)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(stage.color.opacity(0.18), in: Capsule())
            .foregroundStyle(stage.color)
            .lineLimit(1)
    }
}
