import SwiftUI

/// What comparing a pair over Difference's limit would take, against what this Mac has.
struct MemoryNeed: Equatable {
    /// Bytes the comparison may take.
    let needed: Double
    /// Bytes of memory in this Mac.
    let installed: Double

    init(needed: Double, installed: Double = Double(ProcessInfo.processInfo.physicalMemory)) {
        self.needed = needed
        self.installed = installed
    }

    /// Whether the user may compare the pair anyway. Past this it would run almost entirely from disk,
    /// and far past it there is no memory to be had, which would end the app.
    var canBeAllowed: Bool { needed <= installed * 4 }

    /// The bar's parts, as shares of its length: memory needed that this Mac has, and needed beyond that.
    var shares: (covered: Double, missing: Double) {
        guard needed > installed else { return (needed / installed, 0) }
        return (installed / needed, 1 - installed / needed)
    }

    /// "5.3 GB" or "48 GB", rounded up so a need just over the limit never reads as the limit.
    static func text(_ bytes: Double, locale: Locale = .current) -> String {
        let gigabytes = bytes / Double(1 << 30)
        let style = FloatingPointFormatStyle<Double>.number.locale(locale)
        return gigabytes < 10
            ? "\(gigabytes.formatted(style.precision(.fractionLength(0...1)).rounded(rule: .up))) GB"
            : "\(gigabytes.formatted(style.precision(.fractionLength(0)).rounded(rule: .up))) GB"
    }
}

/// The message for a pair over Difference's limit, with the way past it.
struct TooLargeView: View {
    let need: MemoryNeed
    let allow: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Images too large to compare", systemImage: "photo.badge.exclamationmark")
        } description: {
            MemoryBar(need: need).frame(maxWidth: 330).padding(.top, 4)
        } actions: {
            if need.canBeAllowed {
                Button("Compare Anyway", action: allow)
                    .buttonStyle(.glassProminent).tint(Theme.brand)
                    .help("Your Mac may slow down, and Differentialis may quit if memory runs out")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MemoryBar: View {
    let need: MemoryNeed

    var body: some View {
        VStack(spacing: 7) {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Theme.modified.frame(width: geo.size.width * need.shares.covered)
                    Theme.conflict.frame(width: geo.size.width * need.shares.missing)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 8)
            .background(.primary.opacity(0.18))
            .clipShape(Capsule())
            HStack {
                // Each label stands at the end of the bar where its amount is.
                if need.needed > need.installed { mac } else { needs }
                Spacer(minLength: 12)
                if need.needed > need.installed { needs } else { mac }
            }
            .font(.callout)
            .monospacedDigit()
            .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("Needs up to \(MemoryNeed.text(need.needed)) of memory. This Mac has \(MemoryNeed.text(need.installed)).")
    }

    private var mac: Text {
        Text("This Mac \(Text(MemoryNeed.text(need.installed)).fontWeight(.semibold).foregroundStyle(.primary))")
    }

    private var needs: Text {
        Text("Needs up to \(Text(MemoryNeed.text(need.needed)).fontWeight(.semibold).foregroundStyle(.primary))")
    }
}
