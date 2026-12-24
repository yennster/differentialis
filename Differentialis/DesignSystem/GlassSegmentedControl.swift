import SwiftUI

/// A pill segmented control with a sliding tinted-glass selection, matching the
/// purple toggles in the Custom Comparison popover and the image mode switcher.
struct GlassSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Option]
    var tint: Color = Theme.brand
    var compact: Bool = false
    /// Sizes each segment to its title instead of sharing the width equally, for titles of very
    /// different lengths in a narrow place.
    var fitsTitles: Bool = false

    struct Option: Identifiable {
        var value: Value
        var title: String
        var systemImage: String?
        var id: AnyHashable { value }
    }

    @Namespace private var namespace
    @Environment(\.showsSegmentTitles) private var showsTitles

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                segment(option)
            }
        }
        .padding(3)
        .background(Theme.well, in: Capsule())
        .glassEffect(.regular, in: .capsule)
    }

    @ViewBuilder
    private func segment(_ option: Option) -> some View {
        let isSelected = option.value == selection
        Button {
            withAnimation(.snappy(duration: 0.22)) { selection = option.value }
        } label: {
            HStack(spacing: 5) {
                if let image = option.systemImage {
                    Image(systemName: image).font(.system(size: 11, weight: .semibold))
                }
                if showsTitles || option.systemImage == nil {
                    Text(option.title)
                        .font(.system(size: compact ? 11.5 : 13, weight: .semibold))
                        .lineLimit(1).fixedSize(horizontal: fitsTitles, vertical: false)
                }
            }
            .padding(.horizontal, fitsTitles ? 8 : compact ? 10 : 14)
            .padding(.vertical, compact ? 5 : 7)
            .frame(maxWidth: fitsTitles ? nil : .infinity)
            .foregroundStyle(isSelected ? Theme.badgeForeground : Color.secondary)
            .accessibilityLabel(option.title)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .background {
                if isSelected {
                    Capsule()
                        .fill(tint)
                        .matchedGeometryEffect(id: "segment", in: namespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(TitleTooltip(title: showsTitles || option.systemImage == nil ? nil : option.title))
    }
}

/// Names a segment that shows only its symbol. No tooltip otherwise, so one on the whole control
/// still shows.
private struct TitleTooltip: ViewModifier {
    let title: String?

    func body(content: Content) -> some View {
        if let title { content.help(title) } else { content }
    }
}

extension EnvironmentValues {
    /// False where a bar is too narrow for them: segments with a symbol then show only that.
    @Entry var showsSegmentTitles = true
}
