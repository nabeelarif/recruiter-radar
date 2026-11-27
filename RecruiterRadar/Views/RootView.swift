import SwiftUI
import RecruiterRadarCore

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var sidebarSelection: SidebarItem? = .dashboard
    @State private var opportunitySelection: Opportunity.ID?

    var body: some View {
        NavigationSplitView {
            List(selection: $sidebarSelection) {
                Section("Pipeline") {
                    ForEach(SidebarItem.pipeline) { item in
                        Label(item.title, systemImage: item.systemImage)
                            .badge(badgeCount(item))
                            .tag(item)
                    }
                }
                Section {
                    Label(SidebarItem.settings.title, systemImage: SidebarItem.settings.systemImage)
                        .tag(SidebarItem.settings)
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
            .safeAreaInset(edge: .bottom, spacing: 0) { AccountStatusFooter() }
        } detail: {
            detail(for: sidebarSelection ?? .dashboard)
                .navigationTitle((sidebarSelection ?? .dashboard).title)
                .navigationSubtitle(subtitle)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.syncAll() }
                } label: {
                    if model.isSyncing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .help("Sync all Gmail accounts (⌘R)")
                .disabled(model.settings.accounts.isEmpty || model.isSyncing)
            }
        }
        .onChange(of: sidebarSelection) { _, _ in opportunitySelection = nil }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.lastError != nil },
            set: { if !$0 { model.lastError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.lastError ?? "")
        }
    }

    private var subtitle: String {
        switch sidebarSelection ?? .dashboard {
        case .dashboard:
            if model.isSyncing { return "Syncing…" }
            let dates = model.accountStatus.values.compactMap { if case .ok(let d) = $0 { return d } else { return nil } }
            return dates.max().map { "Updated \($0.formatted(.relative(presentation: .named)))" } ?? ""
        default: return ""
        }
    }

    private func badgeCount(_ item: SidebarItem) -> Int {
        switch item {
        case .actions: model.pendingActions.count
        case .all: model.activeOpportunities.count
        case .followUp: model.followUp.values.filter(\.needsFollowUp).count
        case .interviews: model.upcomingInterviews.count
        case .duplicates: model.duplicateGroups.count
        default: 0
        }
    }

    @ViewBuilder
    private func detail(for item: SidebarItem) -> some View {
        if item == .settings {
            SettingsView()
        } else if model.settings.accounts.isEmpty {
            ContentUnavailableView {
                Label("Welcome to Recruiter Radar", systemImage: "dot.radiowaves.left.and.right")
            } description: {
                Text("Connect your Gmail accounts and Recruiter Radar will track every recruiter conversation for you.")
            } actions: {
                Button("Open Settings") { sidebarSelection = .settings }.buttonStyle(.borderedProminent)
            }
        } else if model.opportunities.isEmpty && item != .dashboard {
            ContentUnavailableView(item.title, systemImage: item.systemImage,
                                   description: Text(model.isSyncing ? "Syncing and analysing your mail…" : "Nothing here yet."))
        } else {
            switch item {
            case .dashboard: DashboardView(sidebar: $sidebarSelection)
            case .actions: OpportunityBrowser(filter: .needsAction, selection: $opportunitySelection)
            case .all: OpportunityBrowser(filter: .all, selection: $opportunitySelection)
            case .followUp: OpportunityBrowser(filter: .needsFollowUp, selection: $opportunitySelection)
            case .interviews: InterviewsView(selection: $opportunitySelection)
            case .duplicates: DuplicatesView()
            case .closed: OpportunityBrowser(filter: .closed, selection: $opportunitySelection)
            case .settings: SettingsView()
            }
        }
    }
}

#Preview {
    RootView().environment(AppModel.preview())
}
