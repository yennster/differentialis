import SwiftUI

/// Asks, when a repository opens, whether the programs its own settings name may run, and whether downloads
/// may follow links out of its git directory. They stay off
/// unless the person picks Trust; Return and Escape both keep them off.
struct RepositoryTrustView: View {
    let request: RepositoryTrustRequest
    let answer: (_ trust: Bool) -> Void
    /// Trust waits a moment, so a click or key meant for the window behind can't press it.
    @State private var canTrust = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 34)).foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(request.question)
                .font(.system(size: 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(request.rows, id: \.self) { row in
                        if row != request.rows.first { Divider() }
                        RowView(row: row)
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.visible)
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 8) {
                Button { answer(true) } label: { Text("Trust").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .disabled(!canTrust)
                Button { answer(false) } label: { Text("Keep Off").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).tint(Theme.brand)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 440)
        .onExitCommand { answer(false) }
        .task {
            try? await Task.sleep(for: .seconds(1))
            canTrust = true
        }
    }

    /// What the program is for, and its command: beside it when it fits, else below, always in full.
    private struct RowView: View {
        let row: RepositoryTrustRequest.Row

        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    title.fixedSize()
                    Spacer(minLength: 0)
                    command.fixedSize()
                }
                VStack(alignment: .leading, spacing: 3) {
                    title.fixedSize(horizontal: false, vertical: true)
                    command.fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 9)
            .accessibilityElement(children: .combine)
        }

        private var title: some View { Text(row.title).font(.system(size: 12.5, weight: .semibold)) }
        private var command: some View {
            Text(row.command).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}
