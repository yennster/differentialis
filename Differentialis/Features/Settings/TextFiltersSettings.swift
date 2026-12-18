import SwiftUI

/// Settings ▸ Text Filters: the named regular expressions whose matches text comparisons ignore.
/// Built-ins can only be turned on and off; custom filters can be renamed, edited, and removed.
/// The list is stored as JSON under `TextFilter.storageKey`, which the comparisons' line-matching
/// menu reads and toggles too.
struct TextFiltersSettings: View {
    @AppStorage(TextFilter.storageKey) private var stored = ""

    private var filters: [TextFilter] { TextFilter.decode(stored) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                ForEach(Array(filters.enumerated()), id: \.element.id) { index, filter in
                    if index > 0 { Divider() }
                    row(filter)
                }
            }
            .padding(.vertical, 2)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08)))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Text a filter matches doesn't count as a difference: lines that differ only there match and are drawn dimmed, and a line left blank by a filter (such as a comment-only line) is treated like a blank line. Each pattern is a regular expression matched within one line; turn filters on and off from a comparison's line-matching menu too.")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Add Filter") {
                    update { $0.append(TextFilter(name: "Custom filter", pattern: "")) }
                }
                .controlSize(.small)
            }
        }
    }

    private func row(_ filter: TextFilter) -> some View {
        let error = TextFilter.validationError(for: filter.pattern)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Toggle(filter.name, isOn: binding(filter.id, \.isEnabled))
                .labelsHidden()
                .toggleStyle(.checkbox)
            if filter.isBuiltIn {
                VStack(alignment: .leading, spacing: 2) {
                    Text(filter.name)
                    Text(filter.pattern)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(filter.pattern)
                }
                Spacer()
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        TextField("Name", text: binding(filter.id, \.name))
                            .frame(width: 150)
                            .accessibilityLabel("Filter name")
                        TextField("Regular expression", text: binding(filter.id, \.pattern))
                            .font(.system(size: 12, design: .monospaced))
                            .autocorrectionDisabled()
                            .accessibilityLabel("Filter pattern")
                    }
                    .textFieldStyle(.roundedBorder)
                    if let error {
                        Text(error)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.removed)
                    }
                }
                Button {
                    update { $0.removeAll { $0.id == filter.id } }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help("Remove Filter")
                .accessibilityLabel("Remove \(filter.name)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func binding<Value>(_ id: String, _ keyPath: WritableKeyPath<TextFilter, Value>) -> Binding<Value> {
        Binding(
            get: {
                let filter = filters.first { $0.id == id }
                // A row only asks while it is listed; the fallback covers a removal mid-update.
                return (filter ?? TextFilter(id: id, name: "", pattern: ""))[keyPath: keyPath]
            },
            set: { value in
                update { list in
                    guard let index = list.firstIndex(where: { $0.id == id }) else { return }
                    list[index][keyPath: keyPath] = value
                }
            })
    }

    private func update(_ change: (inout [TextFilter]) -> Void) {
        var list = filters
        change(&list)
        stored = TextFilter.encode(list)
    }
}
