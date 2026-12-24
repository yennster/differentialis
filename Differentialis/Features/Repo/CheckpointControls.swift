import SwiftUI

/// Which working-copy changes the Files list shows: a git layer, or everything since the checkpoint.
/// Separate from `WorkingScope`, which is saved with custom comparisons.
enum FilesScope: Hashable {
    case layer(WorkingScope)
    case checkpoint

    static var segments: [GlassSegmentedControl<FilesScope>.Option] {
        [.init(value: .layer(.all), title: "All"),
         .init(value: .layer(.staged), title: "Staged"),
         .init(value: .layer(.unstaged), title: "Unstaged"),
         .init(value: .checkpoint, title: "Checkpoint")]
    }
    /// Room for `segments` and the 12 points on either side.
    static let minimumListWidth: CGFloat = 300
}

/// Above the files changed since a checkpoint: when it was set, and what it couldn't keep.
struct CheckpointBar: View {
    let checkpoint: Checkpoint
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "flag.fill").font(.system(size: 10)).foregroundStyle(Theme.brand)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Since \(checkpoint.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 11, weight: .medium)).lineLimit(1)
                    .help("Checkpoint set \(checkpoint.date.formatted(date: .complete, time: .standard))")
                if !checkpoint.skipped.isEmpty {
                    Text(skippedNotice)
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(2)
                        .help(skippedHelp)
                }
            }
            Spacer(minLength: 4)
            Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .help("Remove the checkpoint")
                .accessibilityLabel("Remove Checkpoint")
        }
        .padding(.horizontal, 14).padding(.bottom, 8)
    }

    private var skippedNotice: String {
        let count = checkpoint.skipped.count
        let name = (checkpoint.skipped[0] as NSString).lastPathComponent
        return count == 1 ? "“\(name)” couldn’t be kept, so its changes aren’t listed"
                          : "\(count) files couldn’t be kept, so their changes aren’t listed"
    }

    /// The names, up to what a tooltip can hold.
    private var skippedHelp: String {
        let shown = checkpoint.skipped.prefix(20)
        let rest = checkpoint.skipped.count - shown.count
        return "Not in the checkpoint (too large, unreadable, or being written to):\n" + shown.joined(separator: "\n")
            + (rest > 0 ? "\nand \(rest) more" : "")
    }
}

/// The Files list when nothing changed since the checkpoint, or there is none.
struct CheckpointPlaceholder: View {
    let hasCheckpoint: Bool
    let isSetting: Bool
    let set: () -> Void

    var body: some View {
        if hasCheckpoint {
            ContentUnavailableView("Nothing new", systemImage: "checkmark.circle",
                                   description: Text("No files changed since the checkpoint."))
        } else {
            ContentUnavailableView {
                Label("No checkpoint", systemImage: "flag")
            } description: {
                Text("Set one after a review, and this list shows only what changes from then on.")
            } actions: {
                Button("Set Checkpoint", action: set).disabled(isSetting)
            }
        }
    }
}
