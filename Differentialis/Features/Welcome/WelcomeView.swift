import SwiftUI
struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    private let actions: [(title: String, subtitle: String, symbol: String, tint: Color, mode: AppModel.PickMode)] = [
        ("Text", "Compare two text or code files", "text.alignleft", Theme.modified, .text),
        ("Paste Text", "Paste snippets side by side — no files needed", "doc.on.clipboard", Theme.modified, .pastedText),
        ("Image", "Spot pixel-level differences", "photo", Theme.added, .image),
        ("Folder", "Diff entire directory trees", "folder", Theme.brandAlt, .folder),
        ("3-Way Merge", "Resolve conflicts with a base", "arrow.triangle.merge", Theme.conflict, .merge),
        ("Repository", "Browse a git project's history", "point.3.connected.trianglepath.dotted", Theme.brand, .repository),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                header
                GlassEffectContainer(spacing: 18) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 16)], spacing: 16) {
                        ForEach(actions, id: \.title) { action in
                            actionCard(action)
                        }
                    }
                }
                .frame(maxWidth: 760)
                dropHint
            }
            .padding(40)
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            DiffMarkView(size: 78)
            Text("Differentialis")
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
            Text("Compare and merge text, images, and folders — beautifully.")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 20)
    }

    private func actionCard(_ action: (title: String, subtitle: String, symbol: String, tint: Color, mode: AppModel.PickMode)) -> some View {
        Button {
            model.chooseFiles(mode: action.mode)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: action.symbol)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(action.tint)
                    .frame(height: 32)
                Text(action.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(action.subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
            .padding(18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassCard(cornerRadius: 20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(action.tint.opacity(0.25), lineWidth: 1)
        )
    }

    private var dropHint: some View {
        Label("Drag files or folders anywhere to compare", systemImage: "arrow.down.doc")
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassCard(cornerRadius: 12)
    }
}
