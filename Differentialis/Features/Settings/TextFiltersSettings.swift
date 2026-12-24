import SwiftUI

/// Settings ▸ Text Filters: the named regular expressions whose matches text comparisons ignore.
/// Built-ins can only be turned on and off; custom filters can be renamed, edited, and removed.
/// The list is stored as JSON under `TextFilter.storageKey`, which the comparisons' line-matching
/// menu reads and toggles too. Every change to it re-diffs the open text comparisons, so a custom
/// filter's name and pattern are edited as a draft and saved on Return or when the field loses
/// focus, never per keystroke.
struct TextFiltersSettings: View {
    @AppStorage(TextFilter.storageKey) private var stored = ""

    var body: some View {
        let filters = TextFilter.decode(stored)
        Section {
            ForEach(filters) { filter in
                if filter.isBuiltIn {
                    builtInRow(filter)
                } else {
                    CustomTextFilterRow(filter: filter,
                                        commit: { edited in replace(edited) },
                                        remove: { update { $0.removeAll { $0.id == filter.id } } })
                }
            }
        } header: {
            Text("Ignore in Text Comparisons")
            Text("Text a filter matches doesn't count as a difference. Each pattern is a regular expression matched within one line.")
        } footer: {
            HStack(alignment: .top, spacing: 10) {
                Text("Lines that differ only in filtered text are drawn dimmed, and a line a filter leaves blank counts as a blank line. A comparison's line-matching menu turns filters on and off too.")
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Add Filter") {
                    // Off until its pattern is written, so a half-typed one never applies.
                    update { $0.append(TextFilter(name: "Custom filter", pattern: "", isEnabled: false)) }
                }
            }
        }
    }

    private func builtInRow(_ filter: TextFilter) -> some View {
        Toggle(isOn: Binding(
            get: { filter.isEnabled },
            set: { enabled in replace(with: filter.id) { $0.isEnabled = enabled } })) {
            // Built-in names are noun phrases ("ignoring memory addresses"); a row starts a line.
            Text(filter.name.prefix(1).uppercased() + filter.name.dropFirst())
            Text(filter.pattern)
                .monospaced()
                .lineLimit(1)
                .truncationMode(.tail)
                .help(filter.pattern)
        }
    }

    private func replace(_ filter: TextFilter) {
        replace(with: filter.id) { $0 = filter }
    }

    private func replace(with id: String, _ change: (inout TextFilter) -> Void) {
        update { list in
            guard let index = list.firstIndex(where: { $0.id == id }) else { return }
            change(&list[index])
        }
    }

    private func update(_ change: (inout [TextFilter]) -> Void) {
        var list = TextFilter.decode(stored)
        change(&list)
        let encoded = TextFilter.encode(list)
        if encoded != stored { stored = encoded }
    }
}

/// One custom filter: on/off, name and pattern drafts, and Remove.
private struct CustomTextFilterRow: View {
    let filter: TextFilter
    let commit: (TextFilter) -> Void
    let remove: () -> Void

    @State private var name = ""
    @State private var pattern = ""
    @FocusState private var focused: Field?
    @Environment(\.controlActiveState) private var controlActiveState

    private enum Field { case name, pattern }

    private var draftError: String? { TextFilter.validationError(for: pattern) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    TextField("Name", text: $name, prompt: Text("Name"))
                        .frame(width: 150)
                        .focused($focused, equals: .name)
                        .accessibilityLabel("Filter name")
                    TextField("Regular expression", text: $pattern, prompt: Text("Regular expression"))
                        .font(.system(size: 12, design: .monospaced))
                        .autocorrectionDisabled()
                        .focused($focused, equals: .pattern)
                        .accessibilityLabel("Filter pattern")
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .onSubmit { commit(drafted) }
                if let draftError {
                    Text(filter.isEnabled ? "\(draftError) The filter is skipped until it is fixed." : draftError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.removed)
                }
            }
            Button(action: remove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove Filter")
            .accessibilityLabel("Remove \(filter.displayName)")
            Toggle(filter.displayName, isOn: Binding(
                get: { filter.isEnabled },
                set: { enabled in
                    var edited = drafted
                    edited.isEnabled = enabled
                    commit(edited)
                }))
                .labelsHidden()
        }
        .onAppear { name = filter.name; pattern = filter.pattern }
        // Closing Settings, or going back to a comparison while a field is focused, doesn't
        // move focus within this window, so save then too. A commit after Remove finds no row
        // and writes nothing.
        .onDisappear { commit(drafted) }
        .onChange(of: controlActiveState) { _, state in
            if state != .key { commit(drafted) }
        }
        .onChange(of: focused) { old, _ in
            if old != nil { commit(drafted) }
        }
        // A change made elsewhere (a toggle in the menu) leaves the drafts alone; one to the
        // stored name or pattern while not editing is picked up.
        .onChange(of: filter) { _, new in
            guard focused == nil else { return }
            name = new.name
            pattern = new.pattern
        }
    }

    private var drafted: TextFilter {
        var edited = filter
        edited.name = name
        edited.pattern = pattern
        return edited
    }
}
