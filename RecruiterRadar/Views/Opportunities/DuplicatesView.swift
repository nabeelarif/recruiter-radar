import SwiftUI
import RecruiterRadarCore

struct DuplicatesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("Different recruiters pitching what looks like the same job. Merging combines their timelines; either choice is remembered.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(model.duplicateGroups) { group in
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                ConfidenceBadge(group: group)
                                Text(group.reasons.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("These Are Different") { Task { await model.markDifferent(group) } }
                                Button("Merge") { Task { await model.merge(group) } }.buttonStyle(.borderedProminent)
                            }
                            ForEach(group.members) { o in
                                HStack(spacing: 10) {
                                    Avatar(name: o.recruiters.first?.displayName ?? o.displayCompany, size: 26)
                                    StageBadge(stage: model.displayStage(o))
                                        .frame(width: 104, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(o.displayCompany) — \(o.displayTitle)").font(.headline)
                                        Text(o.recruiters.map { [$0.displayName, $0.agency].compactMap { $0 }.joined(separator: ", ") }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        if let pay = o.compensation { Text(pay).font(.caption) }
                                        Text(o.firstSeen.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 980, alignment: .leading)
        }
        .overlay {
            if model.duplicateGroups.isEmpty {
                ContentUnavailableView("No possible duplicates", systemImage: "square.on.square",
                                       description: Text("When different recruiters pitch what looks like the same job, they'll show up here."))
            }
        }
    }
}

struct ConfidenceBadge: View {
    let group: DuplicateGroup
    var body: some View {
        let (text, color): (String, Color) = switch group.level {
        case .high: ("High confidence", .green)
        case .medium: ("Medium confidence", .orange)
        case .low: ("Low confidence", .gray)
        }
        Text("\(text) · \(Int(group.confidence * 100))%")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}
