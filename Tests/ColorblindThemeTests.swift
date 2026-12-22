import Testing
import Foundation
import SwiftUI
@testable import Differentialis

/// The Colorblind presets keep every kind of change apart without relying on red vs. green,
/// checked by simulating color blindness and measuring how far apart the colors still look.
@Suite("Colorblind themes")
@MainActor
struct ColorblindThemeTests {
    enum Vision: String, CaseIterable {
        case typical, protanopia, deuteranopia, tritanopia

        /// Rows of the linear-RGB simulation matrix (Machado, Oliveira & Fernandes 2009,
        /// severity 1.0).
        var matrix: [[Double]] {
            switch self {
            case .typical:
                return [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
            case .protanopia:
                return [[0.152286, 1.052583, -0.204868],
                        [0.114503, 0.786281, 0.099216],
                        [-0.003882, -0.048116, 1.051998]]
            case .deuteranopia:
                return [[0.367322, 0.860646, -0.227968],
                        [0.280085, 0.672501, 0.047413],
                        [-0.011820, 0.042940, 0.968881]]
            case .tritanopia:
                return [[1.255528, -0.076749, -0.178779],
                        [-0.078411, 0.930809, 0.147602],
                        [0.004733, 0.691367, 0.303900]]
            }
        }
    }

    private static let presets: [ColorTheme] = [.colorblindDark, .colorblindLight]

    // MARK: - Color math

    private func linear(_ color: Color) -> [Double] {
        let rgb = RGB(color)
        return [rgb.r, rgb.g, rgb.b].map { channel in
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
    }

    private func dot(_ a: [Double], _ b: [Double]) -> Double {
        zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// OKLab coordinates of a color as someone with `vision` sees it.
    private func perceived(_ color: Color, _ vision: Vision) -> [Double] {
        let source = linear(color)
        let seen: [Double] = vision.matrix.map { min(1, max(0, dot($0, source))) }
        let l = cbrt(dot([0.4122214708, 0.5363325363, 0.0514459929], seen))
        let m = cbrt(dot([0.2119034982, 0.6806995451, 0.1073969566], seen))
        let s = cbrt(dot([0.0883024619, 0.2817188376, 0.6299787005], seen))
        let lms: [Double] = [l, m, s]
        return [dot([0.2104542553, 0.7936177850, -0.0040720468], lms),
                dot([1.9779984951, -2.4285922050, 0.4505937099], lms),
                dot([0.0259040371, 0.7827717662, -0.8086757660], lms)]
    }

    /// OKLab distance: 0 is the same color, black to white is 1.
    private func distance(_ a: Color, _ b: Color, _ vision: Vision) -> Double {
        let first = perceived(a, vision)
        let second = perceived(b, vision)
        let squares: [Double] = zip(first, second).map { ($0 - $1) * ($0 - $1) }
        return squares.reduce(0, +).squareRoot()
    }

    /// WCAG 2 contrast ratio.
    private func contrast(_ a: Color, _ b: Color) -> Double {
        let weights: [Double] = [0.2126, 0.7152, 0.0722]
        let first = dot(linear(a), weights) + 0.05
        let second = dot(linear(b), weights) + 0.05
        return max(first, second) / min(first, second)
    }

    private func blend(_ color: Color, over canvas: Color, opacity: Double) -> Color {
        RGB(canvas).interpolated(to: RGB(color), amount: opacity).color
    }

    // MARK: - Tests

    @Test func offeredForEachAppearanceWithoutReplacingTheDefault() {
        #expect(ColorTheme.darkThemes.contains(.colorblindDark))
        #expect(ColorTheme.lightThemes.contains(.colorblindLight))
        #expect(ColorTheme.darkThemes.first == .defaultDark)
        #expect(ColorTheme.lightThemes.first == .defaultLight)
        let all = ColorTheme.darkThemes + ColorTheme.lightThemes
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(ColorTheme.darkThemes.allSatisfy { $0.isDark })
        #expect(ColorTheme.lightThemes.allSatisfy { !$0.isDark })
    }

    /// The measure has to flag what these themes exist to fix, or passing it would mean nothing.
    @Test func simulationCatchesRedVersusGreen() {
        for theme in [ColorTheme.defaultDark, .defaultLight] {
            #expect(distance(theme.added, theme.removed, .typical) > 0.25)
            #expect(distance(theme.added, theme.removed, .deuteranopia) < 0.08)
        }
    }

    @Test(arguments: Vision.allCases)
    func changeColorsStayApart(vision: Vision) {
        for theme in Self.presets {
            let changes: [(name: String, color: Color)] = [
                ("added", theme.added), ("removed", theme.removed),
                ("modified", theme.modified), ("moved", theme.resolvedMoved),
            ]
            for (index, a) in changes.enumerated() {
                for b in changes.dropFirst(index + 1) {
                    let gap = distance(a.color, b.color, vision)
                    #expect(gap >= 0.10, "\(theme.id), \(vision): \(a.name) vs \(b.name) is \(gap)")
                }
            }
            // Moved is left out: merge views, the only place conflicts appear, never draw moved lines.
            // Conflict cards also carry an icon and a title, so a little less is enough.
            for change in changes.dropLast() {
                let gap = distance(theme.conflict, change.color, vision)
                #expect(gap >= 0.08, "\(theme.id), \(vision): conflict vs \(change.name) is \(gap)")
            }
            // Added vs. removed is the pair that matters most; it stays about as far apart as
            // the default themes keep it for typical vision.
            let main = distance(theme.added, theme.removed, vision)
            #expect(main >= 0.25, "\(theme.id), \(vision): added vs removed is \(main)")
        }
    }

    /// Accents mark enabled buttons, active toggles, the current change, and differing values, often
    /// against the same symbol in gray or the same text in the plain color.
    @Test(arguments: Vision.allCases)
    func accentsStayApartFromTextAndAdded(vision: Vision) {
        for theme in Self.presets {
            let ink: Color = theme.isDark ? .white : .black
            // Approximations of the system's primary, secondary, and gray over the canvas.
            let primary = blend(ink, over: theme.canvasTop, opacity: 0.85)
            let secondary = blend(ink, over: theme.canvasTop, opacity: theme.isDark ? 0.55 : 0.5)
            let gray = RGB(hex: theme.isDark ? "#98989D" : "#8E8E93")!.color
            let accents: [(name: String, color: Color)] = [("brand", theme.brand), ("brandAlt", theme.brandAlt)]
            let others: [(name: String, color: Color)] = [
                ("primary", primary), ("secondary", secondary), ("gray", gray), ("added", theme.added),
            ]
            for accent in accents {
                for other in others {
                    let gap = distance(accent.color, other.color, vision)
                    #expect(gap >= 0.08, "\(theme.id), \(vision): \(accent.name) vs \(other.name) is \(gap)")
                }
            }
        }
    }

    /// A moved color rescaled for the other canvas could land on another change color.
    @Test func convertingAppearanceDropsTheMovedColor() {
        for theme in Self.presets {
            let converted = theme.converted(toDark: !theme.isDark)
            #expect(converted.moved == nil)
            #expect(converted.resolvedMoved == ColorTheme.defaultMoved(isDark: !theme.isDark))
        }
    }

    @Test func textMeetsWCAGContrast() {
        for theme in Self.presets {
            let accents: [(name: String, color: Color)] = [
                ("added", theme.added), ("removed", theme.removed),
                ("modified", theme.modified), ("conflict", theme.conflict),
                ("brand", theme.brand), ("brandAlt", theme.brandAlt),
                ("moved", theme.resolvedMoved),
            ]
            for accent in accents {
                let badge = contrast(theme.badgeForeground, accent.color)
                #expect(badge >= 4.5, "\(theme.id): badge text on \(accent.name) is \(badge)")
                for canvas in [theme.canvasTop, theme.canvasBottom] {
                    let plain = contrast(accent.color, canvas)
                    #expect(plain >= 4.5, "\(theme.id): \(accent.name) on the canvas is \(plain)")
                    // Count chips draw the color over a light wash of itself.
                    let chip = contrast(accent.color, blend(accent.color, over: canvas, opacity: 0.14))
                    #expect(chip >= 4.5, "\(theme.id): \(accent.name) chip is \(chip)")
                }
            }
            for kind in SyntaxTokenKind.allCases {
                for canvas in [theme.canvasTop, theme.canvasBottom] {
                    let code = contrast(theme.resolvedSyntax.color(for: kind), canvas)
                    #expect(code >= 4.5, "\(theme.id): \(kind) code is \(code)")
                }
            }
        }
    }

    @Test func surviveExportAndImport() throws {
        for theme in Self.presets {
            let encoded = try JSONEncoder().encode(ThemeFile(theme))
            let imported = try ThemeFile.decode(encoded).colorTheme()
            #expect(imported.isCustom)
            #expect(imported.isDark == theme.isDark)
            #expect(imported.name == theme.name)
            #expect(imported.canvasTop == theme.canvasTop)
            #expect(imported.canvasBottom == theme.canvasBottom)
            #expect(imported.added == theme.added)
            #expect(imported.removed == theme.removed)
            #expect(imported.modified == theme.modified)
            #expect(imported.conflict == theme.conflict)
            #expect(imported.brand == theme.brand)
            #expect(imported.brandAlt == theme.brandAlt)
            #expect(imported.badgeForeground == theme.badgeForeground)
            #expect(imported.moved == theme.moved)
            #expect(imported.resolvedSyntax == theme.resolvedSyntax)
        }
    }

    @Test func otherThemesKeepTheVioletMovedColor() throws {
        let others = (ColorTheme.darkThemes + ColorTheme.lightThemes)
            .filter { !Self.presets.contains($0) }
        for theme in others {
            #expect(theme.moved == nil)
            #expect(theme.resolvedMoved == ColorTheme.defaultMoved(isDark: theme.isDark))
            #expect(ThemeFile(theme).moved == nil)
        }
        let file = Data("""
        {"name": "M", "appearance": "dark", "background": "#101218",
         "added": "#4DD17F", "removed": "#F56680", "modified": "#6BA8FF", "moved": "violet"}
        """.utf8)
        let error = #expect(throws: ThemeFile.ThemeFileError.self) {
            try ThemeFile.decode(file).colorTheme()
        }
        guard case .badColor(let key, _) = error else {
            Issue.record("expected a badColor error, got \(String(describing: error))")
            return
        }
        #expect(key == "moved")
    }
}
