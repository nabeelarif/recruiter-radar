import SwiftUI
import RecruiterRadarCore

/// Compact per-account sync indicator for the sidebar footer.
struct AccountStatusFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.settings.accounts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.settings.accounts) { account in
                    AccountStatusLine(email: account.email, status: model.accountStatus[account.email] ?? .idle)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
        }
    }
}

struct AccountStatusLine: View {
    let email: String
    let status: AccountStatus

    var body: some View {
        HStack(spacing: 8) {
            indicator.frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(email).font(.caption).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .help(detail)
    }

    @ViewBuilder private var indicator: some View {
        switch status {
        case .syncing: ProgressView().controlSize(.mini)
        case .ok: Circle().fill(.green)
        case .error: Circle().fill(.red)
        case .needsSignIn: Circle().fill(.orange)
        case .idle: Circle().fill(.secondary.opacity(0.4))
        }
    }

    private var detail: String {
        switch status {
        case .idle: "Not synced yet"
        case .syncing(let s): s
        case .ok(let d): "Synced \(d.formatted(.relative(presentation: .named)))"
        case .error(let e): e
        case .needsSignIn: "Sign in again in Settings"
        }
    }
}
