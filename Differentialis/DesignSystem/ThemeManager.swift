import SwiftUI
import AppKit

/// How the app decides between light and dark chrome.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "Auto"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var systemImage: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

/// A named color scheme for the diff canvas and semantic diff colors — one is
/// active per appearance (light/dark), Sublime Text–style.
struct ColorTheme: Identifiable, Hashable {
    let id: String
    let name: String
    let isDark: Bool

    let canvasTop: Color
    let canvasBottom: Color
    let added: Color
    let removed: Color
    let modified: Color
    let conflict: Color
    let brand: Color
    let brandAlt: Color
    /// Text drawn on top of solid semantic-color badges.
    let badgeForeground: Color
    /// True for imported / user-created themes (removable, backed by a file).
    var isCustom: Bool = false
    /// Code colors; nil uses `SyntaxPalette.defaultPalette(isDark:)`.
    var syntax: SyntaxPalette? = nil
    /// Moved-line color; nil uses `defaultMoved(isDark:)`. For themes where that violet would be
    /// hard to tell from another change color.
    var moved: Color? = nil

    var resolvedMoved: Color { moved ?? Self.defaultMoved(isDark: isDark) }

    /// One violet for every theme that doesn't set its own: a hue apart from the usual added,
    /// removed, and modified colors, a little deeper on light canvases.
    static func defaultMoved(isDark: Bool) -> Color {
        isDark ? Color(red: 0.72, green: 0.56, blue: 1.00) : Color(red: 0.50, green: 0.30, blue: 0.86)
    }

    var resolvedSyntax: SyntaxPalette { syntax ?? .defaultPalette(isDark: isDark) }

    // Row fills and intra-line highlights are stronger on dark canvases.
    var fillOpacity: Double { isDark ? 0.16 : 0.13 }
    var highlightOpacity: Double { isDark ? 0.38 : 0.28 }

    static let defaultDark = ColorTheme(
        id: "differentialis-dark", name: "Differentialis", isDark: true,
        canvasTop: Color(red: 0.06, green: 0.07, blue: 0.11),
        canvasBottom: Color(red: 0.02, green: 0.02, blue: 0.04),
        added: Color(red: 0.30, green: 0.82, blue: 0.50),
        removed: Color(red: 0.96, green: 0.40, blue: 0.50),
        modified: Color(red: 0.42, green: 0.66, blue: 1.00),
        conflict: Color(red: 1.00, green: 0.70, blue: 0.28),
        brand: Color(red: 0.62, green: 0.45, blue: 0.96),
        brandAlt: Color(red: 0.36, green: 0.78, blue: 0.98),
        badgeForeground: Color(red: 0.035, green: 0.035, blue: 0.055))

    static let defaultLight = ColorTheme(
        id: "differentialis-light", name: "Differentialis", isDark: false,
        canvasTop: Color(red: 0.995, green: 0.995, blue: 1.00),
        canvasBottom: Color(red: 0.962, green: 0.962, blue: 0.978),
        added: Color(red: 0.11, green: 0.55, blue: 0.28),
        removed: Color(red: 0.80, green: 0.18, blue: 0.30),
        modified: Color(red: 0.08, green: 0.42, blue: 0.85),
        conflict: Color(red: 0.72, green: 0.47, blue: 0.03),
        brand: Color(red: 0.46, green: 0.30, blue: 0.85),
        brandAlt: Color(red: 0.02, green: 0.52, blue: 0.76),
        badgeForeground: Color(red: 0.99, green: 0.99, blue: 1.00))

    // The Colorblind pair avoids red vs. green: added is blue, removed vermilion, modified pink or
    // purple, conflicts yellow. People with red-green color blindness see little hue beyond blue
    // vs. yellow, so modified and moved lines (removed and moved on light) also differ in lightness.
    // Moved is near-white (navy on light) because violet looks like the added blue to them.
    // `ColorblindThemeTests` holds the change colors apart from each other, and the accents apart
    // from added and from plain and dimmed text, under simulated color blindness; run it after
    // changing a value.
    static let colorblindDark = ColorTheme(
        id: "colorblind-dark", name: "Colorblind", isDark: true,
        canvasTop: hex("#0F121C"),
        canvasBottom: hex("#06070B"),
        added: hex("#5B93FF"),
        removed: hex("#FA5A0F"),
        modified: hex("#F7A8CF"),
        conflict: hex("#F5E663"),
        brand: hex("#CB65D0"),
        brandAlt: hex("#A4C870"),
        badgeForeground: hex("#090910"),
        moved: hex("#E6EAF2"))

    static let colorblindLight = ColorTheme(
        id: "colorblind-light", name: "Colorblind", isDark: false,
        canvasTop: hex("#FEFEFF"),
        canvasBottom: hex("#F8F8FC"),
        added: hex("#0D4FE8"),
        removed: hex("#7F2800"),
        modified: hex("#AE2A8C"),
        conflict: hex("#736100"),
        brand: hex("#3D2F8F"),
        brandAlt: hex("#5A1471"),
        badgeForeground: hex("#FFFFFF"),
        moved: hex("#182040"))

    /// A color from a `#RRGGBB` literal, for the built-in tables (gray if mistyped).
    private static func hex(_ value: String) -> Color {
        (RGB(hex: value) ?? RGB(r: 0.5, g: 0.5, b: 0.5)).color
    }

    static let darkThemes: [ColorTheme] = [
        .defaultDark,
        ColorTheme(
            id: "mariana", name: "Mariana", isDark: true,
            canvasTop: Color(red: 0.22, green: 0.26, blue: 0.29),
            canvasBottom: Color(red: 0.15, green: 0.18, blue: 0.21),
            added: Color(red: 0.60, green: 0.78, blue: 0.58),
            removed: Color(red: 0.93, green: 0.37, blue: 0.40),
            modified: Color(red: 0.40, green: 0.60, blue: 0.80),
            conflict: Color(red: 0.98, green: 0.68, blue: 0.35),
            brand: Color(red: 0.78, green: 0.58, blue: 0.78),
            brandAlt: Color(red: 0.37, green: 0.71, blue: 0.71),
            badgeForeground: Color(red: 0.10, green: 0.13, blue: 0.15),
            syntax: .mariana),
        ColorTheme(
            id: "monokai", name: "Monokai", isDark: true,
            canvasTop: Color(red: 0.18, green: 0.19, blue: 0.16),
            canvasBottom: Color(red: 0.12, green: 0.125, blue: 0.10),
            added: Color(red: 0.65, green: 0.89, blue: 0.18),
            removed: Color(red: 0.98, green: 0.15, blue: 0.45),
            modified: Color(red: 0.40, green: 0.85, blue: 0.94),
            conflict: Color(red: 0.99, green: 0.59, blue: 0.12),
            brand: Color(red: 0.68, green: 0.51, blue: 1.00),
            brandAlt: Color(red: 0.90, green: 0.86, blue: 0.45),
            badgeForeground: Color(red: 0.11, green: 0.11, blue: 0.09),
            syntax: .monokai),
        ColorTheme(
            id: "one-dark", name: "One Dark", isDark: true,
            canvasTop: Color(red: 0.18, green: 0.20, blue: 0.24),
            canvasBottom: Color(red: 0.12, green: 0.14, blue: 0.17),
            added: Color(red: 0.60, green: 0.76, blue: 0.47),
            removed: Color(red: 0.88, green: 0.42, blue: 0.46),
            modified: Color(red: 0.38, green: 0.69, blue: 0.94),
            conflict: Color(red: 0.90, green: 0.75, blue: 0.48),
            brand: Color(red: 0.78, green: 0.47, blue: 0.87),
            brandAlt: Color(red: 0.34, green: 0.71, blue: 0.76),
            badgeForeground: Color(red: 0.10, green: 0.11, blue: 0.13),
            syntax: .oneDark),
        ColorTheme(
            id: "solarized-dark", name: "Solarized", isDark: true,
            canvasTop: Color(red: 0.03, green: 0.24, blue: 0.30),
            canvasBottom: Color(red: 0.00, green: 0.13, blue: 0.16),
            added: Color(red: 0.55, green: 0.63, blue: 0.00),
            removed: Color(red: 0.86, green: 0.20, blue: 0.18),
            modified: Color(red: 0.15, green: 0.55, blue: 0.82),
            conflict: Color(red: 0.71, green: 0.54, blue: 0.00),
            brand: Color(red: 0.42, green: 0.44, blue: 0.77),
            brandAlt: Color(red: 0.16, green: 0.63, blue: 0.60),
            badgeForeground: Color(red: 0.00, green: 0.10, blue: 0.12),
            syntax: .solarizedDark),
        .colorblindDark,
    ]

    static let lightThemes: [ColorTheme] = [
        .defaultLight,
        ColorTheme(
            id: "solarized-light", name: "Solarized", isDark: false,
            canvasTop: Color(red: 0.99, green: 0.96, blue: 0.89),
            canvasBottom: Color(red: 0.93, green: 0.91, blue: 0.84),
            added: Color(red: 0.45, green: 0.52, blue: 0.00),
            removed: Color(red: 0.86, green: 0.20, blue: 0.18),
            modified: Color(red: 0.15, green: 0.55, blue: 0.82),
            conflict: Color(red: 0.71, green: 0.54, blue: 0.00),
            brand: Color(red: 0.42, green: 0.44, blue: 0.77),
            brandAlt: Color(red: 0.16, green: 0.63, blue: 0.60),
            badgeForeground: Color(red: 0.99, green: 0.96, blue: 0.89),
            syntax: .solarizedLight),
        ColorTheme(
            id: "github-light", name: "GitHub", isDark: false,
            canvasTop: Color(red: 1.00, green: 1.00, blue: 1.00),
            canvasBottom: Color(red: 0.95, green: 0.96, blue: 0.97),
            added: Color(red: 0.10, green: 0.50, blue: 0.22),
            removed: Color(red: 0.81, green: 0.13, blue: 0.18),
            modified: Color(red: 0.04, green: 0.41, blue: 0.85),
            conflict: Color(red: 0.60, green: 0.40, blue: 0.00),
            brand: Color(red: 0.51, green: 0.31, blue: 0.87),
            brandAlt: Color(red: 0.04, green: 0.41, blue: 0.85),
            badgeForeground: Color(red: 1.00, green: 1.00, blue: 1.00),
            syntax: .gitHubLight),
        .colorblindLight,
    ]

}

/// App-wide appearance, color theme, and code-font settings. Persisted to
/// UserDefaults; observed by every view through the `Theme` accessors.
@MainActor
@Observable
final class ThemeManager {
    static let shared = ThemeManager()

    static let minFontSize: CGFloat = 9
    static let maxFontSize: CGFloat = 24
    static let defaultFontSize: CGFloat = 12

    var appearance: AppearanceMode {
        didSet {
            defaults.set(appearance.rawValue, forKey: "appearanceMode")
            applyAppearance()
        }
    }
    var darkThemeID: String {
        didSet { defaults.set(darkThemeID, forKey: "darkThemeID") }
    }
    var lightThemeID: String {
        didSet { defaults.set(lightThemeID, forKey: "lightThemeID") }
    }
    // Corrective writes inside these observers must be conditional: under @Observable,
    // assigning to the property from its own didSet re-enters the observer through the
    // macro-generated accessor, so an unconditional self-assignment recurses until the
    // stack overflows. Reassign only when clamping changes the value, and return — the
    // re-entrant call persists the corrected value.
    var codeFontSize: CGFloat {
        didSet {
            let clamped = codeFontSize.isFinite
                ? codeFontSize.clamped(to: Self.minFontSize...Self.maxFontSize)
                : Self.defaultFontSize
            if codeFontSize != clamped {
                codeFontSize = clamped
                return
            }
            defaults.set(Double(codeFontSize), forKey: "codeFontSize")
        }
    }

    /// Font family for code text; nil means the system monospaced font (SF Mono).
    var codeFontName: String? {
        didSet { defaults.set(codeFontName, forKey: "codeFontName") }
    }

    /// Colors code by language in text comparisons (recognized file types only).
    var syntaxHighlighting: Bool {
        didSet { defaults.set(syntaxHighlighting, forKey: "syntaxHighlighting") }
    }

    /// Spaces per tab stop in text diffs and code editors: one of `DisplayLine.tabWidths`.
    var tabWidth: Int {
        didSet {
            let valid = DisplayLine.tabWidths.contains(tabWidth) ? tabWidth : DisplayLine.defaultTabWidth
            if tabWidth != valid {
                tabWidth = valid
                return
            }
            defaults.set(tabWidth, forKey: "tabWidth")
        }
    }

    /// Draws spaces, tabs, and line endings visibly in text diffs and the paste editors.
    var showInvisibles: Bool {
        didSet { defaults.set(showInvisibles, forKey: "showInvisibles") }
    }

    /// Breaks long lines to fit the pane in text diffs, merge Review, and the code editors (View ▸
    /// Wrap Lines). Off, each line stays on one row and the views scroll sideways.
    var wrapLines: Bool {
        didSet { defaults.set(wrapLines, forKey: "wrapLines") }
    }

    /// Installed fixed-pitch font families, for the Settings font picker.
    static let monospaceFontFamilies: [String] = {
        NSFontManager.shared.availableFontFamilies.filter { family in
            guard let members = NSFontManager.shared.availableMembers(ofFontFamily: family),
                  let name = members.first?.first as? String,
                  let font = NSFont(name: name, size: 12) else { return false }
            return font.isFixedPitch
        }
        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }()

    /// How much of the theme's top-to-bottom canvas shading to apply, per appearance:
    /// 0 is a flat canvas (the theme's top color everywhere), 1 the authored gradient,
    /// up to 2 for double the authored shading (extrapolated past the bottom color).
    static let maxCanvasGradient: Double = 2

    var lightCanvasGradient: Double {
        didSet {
            let clamped = lightCanvasGradient.isFinite
                ? min(max(lightCanvasGradient, 0), Self.maxCanvasGradient)
                : 1
            if lightCanvasGradient != clamped {
                lightCanvasGradient = clamped
                return
            }
            defaults.set(lightCanvasGradient, forKey: "lightCanvasGradient")
        }
    }
    var darkCanvasGradient: Double {
        didSet {
            let clamped = darkCanvasGradient.isFinite
                ? min(max(darkCanvasGradient, 0), Self.maxCanvasGradient)
                : 1
            if darkCanvasGradient != clamped {
                darkCanvasGradient = clamped
                return
            }
            defaults.set(darkCanvasGradient, forKey: "darkCanvasGradient")
        }
    }

    var activeCanvasGradient: Double {
        isDarkResolved ? darkCanvasGradient : lightCanvasGradient
    }

    /// Whether the app is effectively dark right now — follows `NSApp.effectiveAppearance`,
    /// which reflects both a forced appearance and (in Auto) the OS setting.
    private(set) var isDarkResolved: Bool = true

    /// Imported and user-created themes, loaded from the themes folder.
    private(set) var customThemes: [ColorTheme] = []

    var activeTheme: ColorTheme {
        isDarkResolved ? resolveTheme(id: darkThemeID, isDark: true)
                       : resolveTheme(id: lightThemeID, isDark: false)
    }

    /// Built-in themes for one appearance followed by the custom ones.
    func themes(isDark: Bool) -> [ColorTheme] {
        (isDark ? ColorTheme.darkThemes : ColorTheme.lightThemes)
            + customThemes.filter { $0.isDark == isDark }
    }

    private func resolveTheme(id: String, isDark: Bool) -> ColorTheme {
        themes(isDark: isDark).first { $0.id == id } ?? (isDark ? .defaultDark : .defaultLight)
    }

    /// The theme currently chosen for one appearance, whether or not it's active.
    func selectedTheme(isDark: Bool) -> ColorTheme {
        resolveTheme(id: isDark ? darkThemeID : lightThemeID, isDark: isDark)
    }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?

    private init() {
        let defaults = UserDefaults.standard
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "appearanceMode") ?? "") ?? .system
        darkThemeID = defaults.string(forKey: "darkThemeID") ?? ColorTheme.defaultDark.id
        lightThemeID = defaults.string(forKey: "lightThemeID") ?? ColorTheme.defaultLight.id
        let stored = defaults.double(forKey: "codeFontSize")
        codeFontSize = stored == 0 || !stored.isFinite ? Self.defaultFontSize
                                   : CGFloat(stored).clamped(to: Self.minFontSize...Self.maxFontSize)
        codeFontName = defaults.string(forKey: "codeFontName")
        syntaxHighlighting = defaults.object(forKey: "syntaxHighlighting") as? Bool ?? true
        let storedTabWidth = defaults.integer(forKey: "tabWidth")
        tabWidth = DisplayLine.tabWidths.contains(storedTabWidth) ? storedTabWidth : DisplayLine.defaultTabWidth
        showInvisibles = defaults.bool(forKey: "showInvisibles")
        wrapLines = defaults.object(forKey: "wrapLines") as? Bool ?? true
        let storedLightGradient = defaults.object(forKey: "lightCanvasGradient") as? Double ?? 1
        lightCanvasGradient = storedLightGradient.isFinite
            ? min(max(storedLightGradient, 0), Self.maxCanvasGradient) : 1
        let storedDarkGradient = defaults.object(forKey: "darkCanvasGradient") as? Double ?? 1
        darkCanvasGradient = storedDarkGradient.isFinite
            ? min(max(storedDarkGradient, 0), Self.maxCanvasGradient) : 1
        applyAppearance()
        refreshResolvedAppearance()
        loadCustomThemes()
        // effectiveAppearance is KVO-observable; changes land on the main thread.
        appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance) { _, _ in
            Task { @MainActor in ThemeManager.shared.refreshResolvedAppearance() }
        }
    }

    /// Forces (or, for Auto, un-forces) the appearance at the application level so that
    /// AppKit-hosted chrome — popovers, menus, alerts — matches the SwiftUI windows.
    private func applyAppearance() {
        switch appearance {
        case .system: NSApplication.shared.appearance = nil
        case .light: NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case .dark: NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        }
        refreshResolvedAppearance()
    }

    private func refreshResolvedAppearance() {
        let match = NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        isDarkResolved = match == .darkAqua
    }

    func adjustFontSize(by delta: CGFloat) {
        codeFontSize = (codeFontSize + delta).clamped(to: Self.minFontSize...Self.maxFontSize)
    }

    /// Absolute size, for continuous gestures (pinch zoom). The property's `didSet` clamps.
    func setFontSize(_ size: CGFloat) {
        codeFontSize = size
    }

    func resetFontSize() {
        codeFontSize = Self.defaultFontSize
    }

    // MARK: - Custom themes

    /// Imported and user-created themes live here as JSON files (see `ThemeFile`);
    /// files dropped into the folder by hand are picked up on the next launch.
    static var themesDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Differentialis/Themes", isDirectory: true)
    }

    private func loadCustomThemes() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: Self.themesDirectory, includingPropertiesForKeys: nil)) ?? []
        var byID: [String: (theme: ColorTheme, canonical: Bool)] = [:]
        for url in files where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let file = try? ThemeFile.decode(data),
                  let theme = try? file.colorTheme() else { continue }
            // Two files can resolve to one ID (a hand-dropped copy); keep one, preferring the
            // file the app itself writes (`<id>.json`), so the theme lists never hold duplicates.
            let canonical = url.deletingPathExtension().lastPathComponent == theme.id
            if let existing = byID[theme.id], existing.canonical || !canonical { continue }
            byID[theme.id] = (theme, canonical)
        }
        customThemes = byID.values.map(\.theme)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Validates and registers a theme file chosen by the user, then selects it.
    /// Accepts Differentialis JSON themes and Sublime Text `.tmTheme` color schemes
    /// (both are stored in the themes folder as our JSON format).
    func importTheme(from url: URL) throws {
        let data = try Data(contentsOf: url)
        if url.pathExtension.lowercased() == "tmtheme" {
            let theme = try TmThemeImporter.colorTheme(
                from: data, fallbackName: url.deletingPathExtension().lastPathComponent)
            try saveCustomTheme(ThemeFile(theme), replacing: nil)
        } else {
            try saveCustomTheme(try ThemeFile.decode(data), replacing: nil)
        }
    }

    /// Persists `file` to the themes folder, replacing `oldID`'s file when editing, and
    /// selects the result for its appearance.
    func saveCustomTheme(_ file: ThemeFile, replacing oldID: String?) throws {
        var file = file
        var theme = try file.colorTheme()
        try FileManager.default.createDirectory(at: Self.themesDirectory, withIntermediateDirectories: true)
        // A new theme (import) or a rename must not take an ID that is already in use, or it
        // would overwrite that theme's file (or sit beside it as a duplicate ID): number the
        // name instead ("Nord 2").
        if theme.id != oldID {
            let baseName = file.name
            var suffix = 2
            while isCustomThemeIDTaken(theme.id), suffix < 1000 {
                file.name = "\(baseName) \(suffix)"
                theme = try file.colorTheme()
                suffix += 1
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let destination = Self.themesDirectory.appendingPathComponent("\(theme.id).json")
        try encoder.encode(file).write(to: destination, options: .atomic)
        // Only remove old/duplicate files after the new file is safely on disk.
        if let oldID, oldID != theme.id {
            deleteThemeFiles(id: oldID)
            customThemes.removeAll { $0.id == oldID }
            if darkThemeID == oldID { darkThemeID = theme.isDark ? theme.id : ColorTheme.defaultDark.id }
            if lightThemeID == oldID { lightThemeID = theme.isDark ? ColorTheme.defaultLight.id : theme.id }
        }
        // Only when editing this very theme: an import (or a rename) that merely slugs to the
        // same ID must never delete an unrelated file someone dropped in the folder by hand.
        if oldID == theme.id {
            deleteDuplicateThemeFiles(id: theme.id, keeping: destination)
        }
        customThemes.removeAll { $0.id == theme.id }
        customThemes.append(theme)
        customThemes.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        select(theme)
    }

    private func isCustomThemeIDTaken(_ id: String) -> Bool {
        customThemes.contains { $0.id == id }
            || FileManager.default.fileExists(
                atPath: Self.themesDirectory.appendingPathComponent("\(id).json").path)
    }

    /// Removes any other `.json` file in the themes folder that resolves to `id` (e.g. a
    /// hand-dropped file edited in place) so reloading never produces duplicate theme IDs.
    private func deleteDuplicateThemeFiles(id: String, keeping keptURL: URL) {
        let kept = keptURL.standardizedFileURL
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: Self.themesDirectory, includingPropertiesForKeys: nil) else { return }
        for url in urls where url.pathExtension.lowercased() == "json"
            && url.standardizedFileURL != kept {
            if let data = try? Data(contentsOf: url),
               let file = try? ThemeFile.decode(data),
               (try? file.colorTheme().id) == id {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Re-derives a custom theme for the other appearance and re-registers it there —
    /// for themes whose authored appearance isn't what the user wants (a gallery preview
    /// can look light while the file itself is dark). Colors are converted, not just
    /// moved: the canvas becomes a surface for the target appearance and accents are
    /// rescaled for contrast against it.
    func convertAppearance(of theme: ColorTheme) throws {
        guard theme.isCustom else { return }
        let converted = theme.converted(toDark: !theme.isDark)
        try saveCustomTheme(ThemeFile(converted), replacing: theme.id)
    }

    func removeTheme(_ theme: ColorTheme) {
        guard theme.isCustom else { return }
        deleteThemeFiles(id: theme.id)
        customThemes.removeAll { $0.id == theme.id }
        if darkThemeID == theme.id { darkThemeID = ColorTheme.defaultDark.id }
        if lightThemeID == theme.id { lightThemeID = ColorTheme.defaultLight.id }
    }

    func select(_ theme: ColorTheme) {
        if theme.isDark { darkThemeID = theme.id } else { lightThemeID = theme.id }
    }

    func exportTheme(_ theme: ColorTheme, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(ThemeFile(theme)).write(to: url)
    }

    /// Removes every file in the themes folder whose contents resolve to `id` — files can
    /// be hand-renamed, so matching by decoded identity is the only reliable way.
    private func deleteThemeFiles(id: String) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: Self.themesDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let file = try? ThemeFile.decode(data),
                  let theme = try? file.colorTheme(), theme.id == id else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

/// Trackpad pinch-to-zoom for the code font, mirroring the image panes' magnification
/// gesture: the pinch scales from the size at gesture start (half-point steps while
/// pinching, snapped to a whole point on release).
private struct CodeFontZoomModifier: ViewModifier {
    @State private var baseSize: CGFloat?

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    let base = baseSize ?? ThemeManager.shared.codeFontSize
                    baseSize = base
                    ThemeManager.shared.setFontSize((base * value.magnification * 2).rounded() / 2)
                }
                .onEnded { _ in
                    baseSize = nil
                    ThemeManager.shared.setFontSize(ThemeManager.shared.codeFontSize.rounded())
                }
        )
    }
}

extension View {
    /// Lets a comparison surface resize the shared code font with a trackpad pinch.
    func codeFontZoomGesture() -> some View {
        modifier(CodeFontZoomModifier())
    }
}
