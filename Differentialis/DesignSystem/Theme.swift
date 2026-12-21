import SwiftUI

/// Centralized colors, fonts, and spacing for Differentialis.
///
/// Every accessor reads through `ThemeManager.shared`, so views that use them
/// re-render automatically when the appearance, color theme, or font size changes.
@MainActor
enum Theme {
    private static var palette: ColorTheme { ThemeManager.shared.activeTheme }

    // Diff semantic colors (tuned per theme to read well over the canvas).
    static var added: Color { palette.added }
    static var removed: Color { palette.removed }
    static var modified: Color { palette.modified }
    static var conflict: Color { palette.conflict }

    static var addedFill: Color { added.opacity(palette.fillOpacity) }
    static var removedFill: Color { removed.opacity(palette.fillOpacity) }
    static var modifiedFill: Color { modified.opacity(palette.fillOpacity) }

    static var addedHighlight: Color { added.opacity(palette.highlightOpacity) }
    static var removedHighlight: Color { removed.opacity(palette.highlightOpacity) }
    static var modifiedHighlight: Color { modified.opacity(palette.highlightOpacity) }
    /// Characters of a conflict's Base that Left or Right changed (merge Review's Show Base). A
    /// neutral wash, since the card around it is already tinted with the conflict color.
    static var baseHighlight: Color { Color.primary.opacity(palette.isDark ? 0.28 : 0.16) }

    /// Moved lines (`DiffRow.move`): one violet for every theme, a hue apart from the added,
    /// removed, and modified colors, a little deeper on light canvases.
    static var moved: Color {
        palette.isDark ? Color(red: 0.72, green: 0.56, blue: 1.00) : Color(red: 0.50, green: 0.30, blue: 0.86)
    }
    static var movedFill: Color { moved.opacity(palette.fillOpacity) }

    /// Find matches, painted over the change tints and character highlights so they stay visible
    /// on any row. The current match is stronger than the rest.
    static var findMatch: Color { Color.yellow.opacity(palette.isDark ? 0.38 : 0.5) }
    static var findCurrentMatch: Color { Color.orange.opacity(palette.isDark ? 0.75 : 0.7) }

    // Recessed "well" backgrounds (tracks, panes, chips). A dark canvas can absorb a heavy
    // darkening; over a light canvas the same wash turns the whole surface gray and kills
    // text contrast, so wells fade to a hint of shade there.
    static var well: Color { .black.opacity(palette.isDark ? 0.18 : 0.02) }
    static var wellDeep: Color { .black.opacity(palette.isDark ? 0.22 : 0.035) }
    static var wellStrong: Color { .black.opacity(palette.isDark ? 0.40 : 0.10) }

    /// Foreground colors for syntax tokens in the active theme.
    static var syntax: SyntaxPalette { palette.resolvedSyntax }
    static var syntaxHighlighting: Bool { ThemeManager.shared.syntaxHighlighting }

    static var brand: Color { palette.brand }
    static var brandAlt: Color { palette.brandAlt }
    /// Semantic colors are intentionally saturated; the per-theme badge foreground
    /// keeps their compact badges legible.
    static var badgeForeground: Color { palette.badgeForeground }

    static var tabWidth: Int { ThemeManager.shared.tabWidth }
    static var showInvisibles: Bool { ThemeManager.shared.showInvisibles }
    static var wrapLines: Bool { ThemeManager.shared.wrapLines }
    /// Marks for spaces, tabs, and line endings with invisibles shown.
    static var invisibleMark: Color { .secondary.opacity(0.45) }
    /// Marks for whitespace at the end of a line, which is usually a mistake.
    static var trailingWhitespaceMark: Color { removed.opacity(0.75) }

    static var codeFontSize: CGFloat { ThemeManager.shared.codeFontSize }
    static var codeFont: Font { monospacedFont(size: codeFontSize) }
    static var gutterFont: Font { monospacedFont(size: max(8, codeFontSize - 1.5)) }

    /// The user's chosen code font family at the given size, or the system mono font.
    private static func monospacedFont(size: CGFloat) -> Font {
        if let name = ThemeManager.shared.codeFontName,
           ThemeManager.monospaceFontFamilies.contains(name) {
            return .custom(name, fixedSize: size)
        }
        return .system(size: size, weight: .regular, design: .monospaced)
    }
    /// Placeholder height for the absent side of a one-sided diff row — tracks the
    /// code font so both halves keep matching heights at any size (17pt at 12pt).
    static var codeEmptyLineHeight: CGFloat { (17 * codeFontSize / 12).rounded() }

    static var canvasTop: Color { palette.canvasTop }
    /// The theme's bottom color scaled by the user's per-appearance gradient setting:
    /// 0 = flat canvas, 1 = the authored shading, up to 2 = double (extrapolated).
    static var canvasBottom: Color {
        canvasBottom(for: palette, strength: ThemeManager.shared.activeCanvasGradient)
    }

    static func canvasBottom(for theme: ColorTheme, strength: Double) -> Color {
        RGB(theme.canvasTop).interpolated(to: RGB(theme.canvasBottom), amount: strength).color
    }

    static var canvas: LinearGradient {
        LinearGradient(colors: [canvasTop, canvasBottom], startPoint: .top, endPoint: .bottom)
    }

    static func color(for kind: DiffRow.Kind) -> Color {
        switch kind {
        case .equal: return .clear
        case .inserted: return added
        case .deleted: return removed
        case .modified: return modified
        }
    }

    /// A line's change bar color: violet when it belongs to a moved block.
    static func color(for kind: DiffRow.Kind, moved: Bool) -> Color {
        moved && kind.isChange ? Theme.moved : color(for: kind)
    }

    /// A line's background: violet when it belongs to a moved block.
    static func fill(for kind: DiffRow.Kind, moved: Bool) -> Color {
        moved && kind.isChange ? movedFill : fill(for: kind)
    }

    static func fill(for kind: DiffRow.Kind) -> Color {
        switch kind {
        case .equal: return .clear
        case .inserted: return addedFill
        case .deleted: return removedFill
        case .modified: return modifiedFill
        }
    }
}

extension MergeResolution {
    @MainActor var tint: Color {
        switch self {
        case .unchanged: return .secondary
        case .takeLeft: return Theme.removed
        case .takeRight: return Theme.modified
        case .takeBoth, .takeBothRightFirst: return Theme.added
        case .takeBase: return .secondary
        case .autoMerged: return Theme.brand
        case .conflict: return Theme.conflict
        }
    }

    var label: String {
        switch self {
        case .unchanged: return "Unchanged"
        case .takeLeft: return "Left"
        case .takeRight: return "Right"
        case .takeBoth: return "Both"
        case .takeBothRightFirst: return "Both (Right then Left)"
        case .takeBase: return "Base"
        case .autoMerged: return "Auto-Merged"
        case .conflict: return "Conflict"
        }
    }

    /// The choices a conflict or change offers, in the order of their ⌃⌘1…⌃⌘5 shortcuts.
    static let choices: [MergeResolution] = [.takeLeft, .takeRight, .takeBoth, .takeBothRightFirst, .takeBase]

    /// A choice as menus name it, with the order Both puts the sides in.
    var choiceTitle: String {
        switch self {
        case .takeBoth: return "Both (Left then Right)"
        case .autoMerged: return "Auto-Merged (Both Sides’ Edits)"
        default: return label
        }
    }
}

extension GitFileStatus {
    @MainActor var tint: Color {
        switch self {
        case .added, .untracked: return Theme.added
        case .deleted: return Theme.removed
        case .modified, .typeChanged: return Theme.modified
        case .renamed, .copied: return Theme.brandAlt
        case .conflicted: return Theme.conflict
        }
    }
}
