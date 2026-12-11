import SwiftUI

/// Always-visible compatibility banner. It makes the fail-closed gate
/// obvious instead of hiding it in a log.
struct StatusBanner: View {
    private var supported: Bool { WQCompatibility.isSupported }
    private var isExperimental: Bool { WQCompatibility.usesIOS16DirectAccess }
    private var statusColor: Color { isExperimental ? .orange : (supported ? .green : .red) }
    private var statusSymbol: String {
        isExperimental ? "exclamationmark.shield" : (supported ? "checkmark.shield" : "xmark.shield")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: statusSymbol)
                .foregroundStyle(statusColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(WQCompatibility.backendTitle)
                    .font(.footnote.weight(.semibold))
                Text(WQCompatibility.supportSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(10)
        .background(statusColor.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
