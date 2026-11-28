import SwiftUI
import UIKit

/// Centralized design system tokens for MangaShelf on iOS 27.
/// Bridges tactile hierarchy, semantic states, and accessibility-aware motion.
enum DesignTokens {
    enum Spacing {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 6
        static let sm: CGFloat = 10
        static let md: CGFloat = 14
        static let lg: CGFloat = 18
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 22
        static let pill: CGFloat = 999
    }

    enum Elevation {
        static var hairlineBorder: Color { ShelfStyle.border.opacity(0.65) }
        static var cardShadow: Color { Color.black.opacity(0.22) }
    }

    enum Motion {
        static var prefersReducedMotion: Bool {
            UIAccessibility.isReduceMotionEnabled || ProcessInfo.processInfo.isLowPowerModeEnabled
        }

        static func snappy(reduceMotion: Bool) -> Animation? {
            guard !reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled else { return nil }
            return .spring(response: 0.28, dampingFraction: 0.84)
        }

        static func gentle(reduceMotion: Bool) -> Animation {
            if reduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled {
                return .linear(duration: 0.01)
            }
            return .easeInOut(duration: 0.24)
        }
    }

    enum StatusPalette {
        static let success = Color(red: 0.22, green: 0.72, blue: 0.45)
        static let info = Color(red: 0.31, green: 0.57, blue: 0.96)
        static let processing = Color(red: 0.45, green: 0.62, blue: 0.98)
        static let warning = Color(red: 0.92, green: 0.66, blue: 0.16)
        static let error = Color(red: 0.90, green: 0.30, blue: 0.32)
        static let offline = Color(red: 0.56, green: 0.59, blue: 0.66)
        static let action = Color(red: 0.62, green: 0.46, blue: 0.95)
    }
}
