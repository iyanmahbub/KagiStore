// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import SwiftUI

/// Canvas treatments make structural theme changes visible beyond individual cards.
struct ThemeCanvasBackground: View {
    @AppStorage(AppTheme.surfaceThemeStorageKey)
    private var surfaceThemeRawValue = AppTheme.SurfaceTheme.crystalLiquidGlass.rawValue
    @AppStorage(AppTheme.presetStorageKey)
    private var accentPresetRawValue = AppTheme.Preset.storeBlue.rawValue
    @AppStorage("useCustomAccent") private var useCustomAccent = false
    @AppStorage("customAccentHex") private var customAccentHex = ""
    @AppStorage(AppTheme.pureBlackDarkThemeStorageKey) private var pureBlackDarkTheme = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var theme: AppTheme.SurfaceTheme {
        AppTheme.SurfaceTheme(rawValue: surfaceThemeRawValue) ?? .crystalLiquidGlass
    }

    private var accent: Color {
        if useCustomAccent, let color = AppTheme.color(hex: customAccentHex) { return color }
        return AppTheme.Preset(rawValue: accentPresetRawValue)?.accent ?? AppTheme.accent
    }

    private var baseColor: Color {
        if let token = AppearanceSurfaceToken.primarySurface(
            pureBlack: pureBlackDarkTheme,
            darkMode: colorScheme == .dark,
            reduceTransparency: reduceTransparency,
            increasedContrast: contrast == .increased
        ) {
            return Color(red: token.red, green: token.green, blue: token.blue)
        }
        guard colorScheme == .dark else { return Color(uiColor: .systemGroupedBackground) }
        return theme.canvasTint
    }

    var body: some View {
        GeometryReader { proxy in
            let middleColor = pureBlackDarkTheme && colorScheme == .dark
                ? baseColor
                : accent.opacity(colorScheme == .dark ? 0.055 : 0.035)
            Group {
                if reduceTransparency || contrast == .increased {
                    baseColor
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [baseColor, middleColor, baseColor],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        if theme == .oledMatrixGrid {
                            matrixGrid(size: proxy.size)
                        }
                        if theme == .crystalLiquidGlass || theme == .royalVelvet || theme == .midnight {
                            ambientBloom(size: proxy.size)
                        }
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func matrixGrid(size: CGSize) -> some View {
        Canvas { context, canvasSize in
            var grid = Path()
            stride(from: CGFloat.zero, through: canvasSize.width, by: 24).forEach { x in
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: canvasSize.height))
            }
            stride(from: CGFloat.zero, through: canvasSize.height, by: 24).forEach { y in
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: canvasSize.width, y: y))
            }
            context.stroke(grid, with: .color(accent.opacity(0.075)), lineWidth: 0.5)
            for x in stride(from: CGFloat(24), through: canvasSize.width, by: 48) {
                for y in stride(from: CGFloat(24), through: canvasSize.height, by: 48) {
                    let dot = CGRect(x: x - 1, y: y - 1, width: 2, height: 2)
                    context.fill(Path(ellipseIn: dot), with: .color(accent.opacity(0.11)))
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func ambientBloom(size: CGSize) -> some View {
        let color: Color = switch theme {
        case .royalVelvet: Color(red: 0.48, green: 0.22, blue: 0.72)
        case .midnight: Color(red: 0.23, green: 0.36, blue: 0.84)
        default: accent
        }
        return Circle()
            .fill(RadialGradient(colors: [color.opacity(0.16), .clear], center: .center,
                                 startRadius: 0, endRadius: 210))
            .frame(width: 420, height: 420)
            .position(x: size.width * 0.88, y: 100)
            .blur(radius: 18)
    }
}
