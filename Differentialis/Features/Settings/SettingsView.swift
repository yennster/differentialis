import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The panes of the Settings window.
enum SettingsTab: String {
    case general, appearance, text, filters, folders

    /// Where the open pane is kept, so the window reopens on it and `EditInSettingsButton` can pick it.
    static let storageKey = "settingsTab"
}

/// Opens Settings on the pane that holds what a view elsewhere shows.
struct EditInSettingsButton: View {
    let title: String
    let tab: SettingsTab
    @AppStorage(SettingsTab.storageKey) private var openTab = SettingsTab.general
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button(title) {
            openTab = tab
            openSettings()
        }
    }
}

/// The app's Settings window (⌘,), one pane per toolbar tab: refreshing and updates; appearance and
/// color themes (built-in, imported, and user-created); how text comparisons look; the text filters
/// they can ignore; and what folder comparisons ignore.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var theme = ThemeManager.shared
    @State private var themeError: String?
    @State private var editorContext: ThemeEditorContext?
    @AppStorage(SettingsTab.storageKey) private var tab = SettingsTab.general
    @AppStorage(FolderScanOptions.ignorePatternsKey)
    private var ignorePatternsText = FolderScanOptions.defaultIgnorePatternsText
    @AppStorage(FolderScanOptions.honorGitignoreKey)
    private var honorGitignore = FolderScanOptions.defaultHonorGitignore
    @AppStorage(AutoRefresh.key) private var autoRefresh = AutoRefresh.defaultEnabled
    @AppStorage(MovedLines.storageKey) private var detectMoves = true
    @AppStorage(MarkdownPreviewStyle.storageKey) private var markdownStyle = MarkdownPreviewStyle.tinted

    @AppStorage(MarkdownPreviewLayout.storageKey) private var markdownLayout = MarkdownPreviewLayout.page

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) {
                pane(height: 380) { generalPane }
            }
            Tab("Appearance", systemImage: "paintpalette", value: SettingsTab.appearance) {
                pane(height: 690) { appearancePane }
            }
            Tab("Text", systemImage: "textformat", value: SettingsTab.text) {
                pane(height: 610) { textPane }
            }
            Tab("Text Filters", systemImage: "line.3.horizontal.decrease", value: SettingsTab.filters) {
                pane(height: 500) { TextFiltersSettings() }
            }
            Tab("Folders", systemImage: "folder", value: SettingsTab.folders) {
                pane(height: 370) { foldersPane }
            }
        }
        .sheet(item: $editorContext) { context in
            ThemeEditorView(seed: context.seed, editingID: context.editingID)
        }
        .alert("Something went wrong",
               isPresented: Binding(get: { themeError != nil },
                                    set: { if !$0 { themeError = nil } })) {
            Button("OK", role: .cancel) { themeError = nil }
        } message: {
            Text(themeError ?? "")
        }
    }

    /// The window takes each pane's size, or what the screen has room for below its title and tabs
    /// (it can't be resized). A pane that outgrows it (many themes or filters) scrolls.
    private func pane(height: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        let room = (NSScreen.main?.visibleFrame.height ?? .infinity) - 100
        return Form(content: content)
            .formStyle(.grouped)
            .frame(width: 620, height: min(height, max(room, 300)))
    }

    // MARK: General

    /// Sparkle's own preferences (it persists them), a manual check, and the version the update
    /// banner's Skip recorded.
    @ViewBuilder
    private var generalPane: some View {
        @Bindable var updater = model.updater
        Section("Files") {
            Toggle(isOn: $autoRefresh) {
                Text("Refresh automatically when files change")
                Text("Open comparisons and repositories reload after a save in your editor or a git command. A merge with unsaved choices or edits shows a Reload button instead.")
            }
        }
        Section("Updates") {
            Toggle("Check for updates automatically", isOn: $updater.automaticallyChecksForUpdates)
            Toggle(isOn: $updater.automaticallyDownloadsUpdates) {
                Text("Download and install updates automatically")
                Text("Installs when you quit. Otherwise a banner offers each new version.")
            }
            .disabled(!updater.automaticallyChecksForUpdates || !updater.allowsAutomaticUpdates)
            LabeledContent {
                Button("Check Now") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            } label: {
                // Re-rendered every minute so "5 minutes ago" doesn't go stale while open.
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    if let last = updater.lastUpdateCheckDate {
                        Text("Last checked \(last.formatted(.relative(presentation: .named)))")
                    } else {
                        Text("Not checked yet")
                    }
                }
            }
            if let skipped = updater.skippedVersionLabel {
                LabeledContent {
                    Button("Clear Skipped Version") { updater.clearSkippedVersion() }
                } label: {
                    Text("Skipped: \(skipped)")
                    Text("Automatic checks won't offer it. Check Now also clears it.")
                }
            }
        }
        .onAppear { updater.refreshSkippedVersion() }
    }

    // MARK: Appearance

    @ViewBuilder
    private var appearancePane: some View {
        @Bindable var theme = theme
        Section {
            Picker("Appearance", selection: $theme.appearance) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
        Section {
            themeRow(title: "Light", isDark: false,
                     selection: $theme.lightThemeID, active: !theme.isDarkResolved)
            themeRow(title: "Dark", isDark: true,
                     selection: $theme.darkThemeID, active: theme.isDarkResolved)
        } header: {
            Text("Themes")
            Text("Auto uses the light or dark one to match the system. You can import Differentialis JSON themes and .tmTheme color schemes.")
        } footer: {
            HStack(spacing: 10) {
                Spacer()
                Button("Import…") { importTheme() }
                Button("Export Current…") { exportCurrentTheme() }
                    .help("Save the current theme as JSON")
                Button("New Theme…") {
                    editorContext = ThemeEditorContext(seed: theme.activeTheme, editingID: nil)
                }
            }
        }
        Section {
            gradientRow("Light", isDark: false, strength: $theme.lightCanvasGradient)
            gradientRow("Dark", isDark: true, strength: $theme.darkCanvasGradient)
        } header: {
            Text("Background Gradient")
            Text("Left is flat, the middle is the theme's own shading, and right doubles it.")
        }
    }

    private func gradientRow(_ title: String, isDark: Bool, strength: Binding<Double>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: strength, in: 0...ThemeManager.maxCanvasGradient)
                    .labelsHidden()
                    .frame(width: 200)
                    .accessibilityLabel("\(title) background gradient")
                gradientSwatch(isDark: isDark, strength: strength.wrappedValue)
            }
        }
    }

    // MARK: Text

    @ViewBuilder
    private var textPane: some View {
        @Bindable var theme = theme
        Section("Code Font") {
            Picker("Font", selection: Binding(
                get: { theme.codeFontName ?? "" },
                set: { theme.codeFontName = $0.isEmpty ? nil : $0 })) {
                Text("System (SF Mono)").tag("")
                if let missing = theme.codeFontName,
                   !ThemeManager.monospaceFontFamilies.contains(missing) {
                    Text("\(missing) (Unavailable)").tag(missing)
                }
                Divider()
                ForEach(ThemeManager.monospaceFontFamilies, id: \.self) { family in
                    Text(family).tag(family)
                }
            }
            LabeledContent {
                HStack(spacing: 10) {
                    Button("Reset") { theme.resetFontSize() }
                        .disabled(theme.codeFontSize == ThemeManager.defaultFontSize)
                    Stepper(value: $theme.codeFontSize,
                            in: ThemeManager.minFontSize...ThemeManager.maxFontSize, step: 1) {
                        Text("\(Int(theme.codeFontSize)) pt").monospacedDigit()
                    }
                    .accessibilityLabel("Code font size")
                    .accessibilityValue("\(Int(theme.codeFontSize)) points")
                }
            } label: {
                Text("Size")
                Text("Also ⌘+, ⌘−, and ⌘0, or pinch on a comparison.")
            }
            Text(highlightedLine(Self.codeSample, ranges: [], color: .clear,
                                 tokens: theme.syntaxHighlighting ? Self.codeSampleTokens : [],
                                 palette: Theme.syntax))
                .font(Theme.codeFont)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Preview")
        }
        Section("Display") {
            Picker("Tab width", selection: $theme.tabWidth) {
                ForEach(DisplayLine.tabWidths, id: \.self) { width in
                    Text("\(width) spaces").tag(width)
                }
            }
            Toggle("Show invisibles", isOn: $theme.showInvisibles)
            Toggle(isOn: $theme.wrapLines) {
                Text("Wrap long lines")
                Text("When off, long lines scroll sideways. Also View ▸ Wrap Lines (⌥⌘L).")
            }
            Toggle(isOn: $theme.syntaxHighlighting) {
                Text("Syntax highlighting")
                Text("Colors keywords, strings, and comments to suit the file's language.")
            }
            Toggle(isOn: $detectMoves) {
                Text("Highlight moved lines")
                Text("Gives code that moved its own color, with a link to where it went. Also in a comparison's line-matching menu.")
            }
            Picker("Markdown preview layout", selection: $markdownLayout) {
                ForEach(MarkdownPreviewLayout.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Changes in Markdown preview", selection: $markdownStyle) {
                ForEach(MarkdownPreviewStyle.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        }
    }

    // MARK: Folders

    @ViewBuilder
    private var foldersPane: some View {
        Section {
            PlainCodeEditor(text: $ignorePatternsText,
                            font: .monospacedSystemFont(ofSize: 12, weight: .regular),
                            accessibilityLabel: "Folder ignore patterns")
                // A text view, so the Edit ▸ Find items stay on for it (they're off
                // where nothing publishes Find).
                .focusedSceneValue(\.diffCommands, DiffCommandActions(findInTextView: true))
                .frame(height: 110)
        } header: {
            Text("Ignore When Comparing Folders")
            Text("One pattern per line. .git folders are always skipped.")
        } footer: {
            HStack(alignment: .top, spacing: 10) {
                Text("* and ? are wildcards. A name such as node_modules matches at any depth, a pattern with / matches a path from the folder's top, and a trailing / matches folders only. ** and ! aren't supported.")
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Restore Defaults") {
                    ignorePatternsText = FolderScanOptions.defaultIgnorePatternsText
                }
                .disabled(ignorePatternsText == FolderScanOptions.defaultIgnorePatternsText)
            }
        }
        Section {
            Toggle(isOn: $honorGitignore) {
                Text("Honor .gitignore")
                Text("Also leaves out files git ignores. A file is still compared when the other folder has it and doesn't ignore it.")
            }
        }
    }

    /// Indented with a tab, so the sample shows the Tab Width setting.
    private static let codeSample = "\tfunc compare(a: Line, b: Line) -> Diff { \"same\" }"
    private static let codeSampleTokens =
        SyntaxHighlighter.tokenize(lines: [codeSample], language: .swift)[0]

    /// Live preview of one appearance's canvas at the given gradient strength — feedback
    /// even for the appearance that isn't currently active.
    private func gradientSwatch(isDark: Bool, strength: Double) -> some View {
        let swatchTheme = theme.selectedTheme(isDark: isDark)
        return RoundedRectangle(cornerRadius: 6)
            .fill(LinearGradient(
                colors: [swatchTheme.canvasTop,
                         Theme.canvasBottom(for: swatchTheme, strength: strength)],
                startPoint: .top, endPoint: .bottom))
            .frame(width: 36, height: 24)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.15)))
    }

    private func themeRow(title: String, isDark: Bool,
                          selection: Binding<String>, active: Bool) -> some View {
        let selectedCustom = theme.themes(isDark: isDark)
            .first { $0.id == selection.wrappedValue && $0.isCustom }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title)
                if active {
                    StatChip(text: "Active", color: Theme.brand)
                }
                // Visible actions for the selected custom theme (the context menu on each
                // card offers the same, but these are discoverable without right-clicking).
                if let selectedCustom {
                    Spacer()
                    HStack(spacing: 8) {
                        Button("Edit…") {
                            editorContext = ThemeEditorContext(seed: selectedCustom,
                                                               editingID: selectedCustom.id)
                        }
                        Button(isDark ? "Convert to Light" : "Convert to Dark") {
                            do { try theme.convertAppearance(of: selectedCustom) }
                            catch { themeError = error.localizedDescription }
                        }
                        Button("Remove", role: .destructive) { theme.removeTheme(selectedCustom) }
                    }
                    .controlSize(.small)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)],
                      alignment: .leading, spacing: 12) {
                ForEach(theme.themes(isDark: isDark)) { option in
                    ThemeSwatchCard(theme: option, selected: option.id == selection.wrappedValue) {
                        selection.wrappedValue = option.id
                        // When a fixed appearance is active, picking a theme for the other
                        // appearance switches so it's immediately visible; preserve Auto mode.
                        if theme.appearance != .system, theme.isDarkResolved != isDark {
                            theme.appearance = isDark ? .dark : .light
                        }
                    }
                    .contextMenu {
                        Button("New Theme Based on This…") {
                            editorContext = ThemeEditorContext(seed: option, editingID: nil)
                        }
                        if option.isCustom {
                            Button("Edit Theme…") {
                                editorContext = ThemeEditorContext(seed: option, editingID: option.id)
                            }
                            Button(option.isDark ? "Convert to Light Theme" : "Convert to Dark Theme") {
                                do { try theme.convertAppearance(of: option) }
                                catch { themeError = error.localizedDescription }
                            }
                            Divider()
                            Button("Remove Theme", role: .destructive) { theme.removeTheme(option) }
                        }
                    }
                }
            }
        }
    }

    private func importTheme() {
        let panel = NSOpenPanel()
        var types: [UTType] = [.json]
        if let tmTheme = UTType(filenameExtension: "tmtheme") { types.append(tmTheme) }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        panel.message = "Choose a theme file (.json or .tmTheme)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try ThemeManager.shared.importTheme(from: url) }
        catch { themeError = error.localizedDescription }
    }

    private func exportCurrentTheme() {
        let active = ThemeManager.shared.activeTheme
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(active.name).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try ThemeManager.shared.exportTheme(active, to: url) }
        catch { themeError = error.localizedDescription }
    }
}

/// A small preview card for one color theme: its canvas with mock diff rows.
struct ThemeSwatchCard: View {
    let theme: ColorTheme
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                preview
                Text(theme.name)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(theme.isCustom ? "\(theme.name) (custom)" : theme.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 4) {
            bar(theme.added, width: 40)
            bar(theme.removed, width: 52)
            bar(theme.modified, width: 32)
        }
        .padding(10)
        .frame(width: 96, height: 58, alignment: .topLeading)
        .background(
            LinearGradient(colors: [theme.canvasTop, theme.canvasBottom],
                           startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? theme.brand : Color.primary.opacity(0.12),
                              lineWidth: selected ? 2 : 1))
    }

    private func bar(_ color: Color, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: width, height: 5)
    }
}
