import XCTest
import SwiftUI
@testable import Harbor

/// WCAG 对比度计算：(L1 + 0.05) / (L2 + 0.05)，取浅色/深色较大值
private func relativeLuminance(_ color: Color) -> Double {
    // UIColor → sRGB 分量，再线性化
    let ui = UIColor(color)
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    ui.getRed(&r, green: &g, blue: &b, alpha: &a)
    func linear(_ c: CGFloat) -> Double {
        let cc = Double(c)
        return cc <= 0.03928 ? cc / 12.92 : pow((cc + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
}

private func contrastRatio(_ fore: Color, _ back: Color) -> Double {
    let l1 = relativeLuminance(fore)
    let l2 = relativeLuminance(back)
    let lighter = max(l1, l2), darker = min(l1, l2)
    return (lighter + 0.05) / (darker + 0.05)
}

@MainActor
final class ThemeContrastTests: XCTestCase {

    /// 所有主题：正文文本与背景对比度 ≥ 4.5:1（WCAG AA 正文要求）
    func testAllThemesPrimaryTextContrast() {
        for theme in ReadingTheme.allCases {
            let c = theme.colors
            let ratio = contrastRatio(c.primaryText, c.background)
            XCTAssertGreaterThanOrEqual(
                ratio, 4.5,
                "\(theme.displayName) primaryText/background 对比度 \(String(format: "%.2f", ratio)) < 4.5"
            )
        }
    }

    /// 纸感主题：次要文字与背景对比度 ≥ 4.5:1（原 8A7860/F6F0E4 ≈ 3.75，已修复）
    func testSepiaSecondaryTextContrast() {
        let c = ReadingTheme.sepiaPaper.colors
        let ratio = contrastRatio(c.secondaryText, c.background)
        XCTAssertGreaterThanOrEqual(ratio, 4.5, "纸感 secondaryText/background 对比度 \(String(format: "%.2f", ratio)) < 4.5")
    }

    /// 所有主题：次要文字与背景对比度 ≥ 4.5:1（次要文本也应满足可读性）
    func testAllThemesSecondaryTextContrast() {
        for theme in ReadingTheme.allCases {
            let c = theme.colors
            let ratio = contrastRatio(c.secondaryText, c.background)
            XCTAssertGreaterThanOrEqual(
                ratio, 4.5,
                "\(theme.displayName) secondaryText/background 对比度 \(String(format: "%.2f", ratio)) < 4.5"
            )
        }
    }

    /// 对比度计算工具自身 sanity check：纯黑对纯白应为 21:1
    func testContrastRatioSanity() {
        XCTAssertEqual(contrastRatio(.black, .white), 21, accuracy: 0.01)
        XCTAssertEqual(contrastRatio(.white, .white), 1, accuracy: 0.01)
    }
}
