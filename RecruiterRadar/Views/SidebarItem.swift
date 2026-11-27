import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case dashboard, actions, all, followUp, interviews, duplicates, closed, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .actions: "Needs Your Action"
        case .all: "All Opportunities"
        case .followUp: "Needs Follow-up"
        case .interviews: "Interviews"
        case .duplicates: "Possible Duplicates"
        case .closed: "Closed"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.67percent"
        case .actions: "exclamationmark.circle"
        case .all: "tray.full"
        case .followUp: "arrowshape.turn.up.left.badge.clock"
        case .interviews: "calendar"
        case .duplicates: "square.on.square"
        case .closed: "archivebox"
        case .settings: "gearshape"
        }
    }

    static let pipeline: [SidebarItem] = [.dashboard, .actions, .all, .followUp, .interviews, .duplicates, .closed]
}
