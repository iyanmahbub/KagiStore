//
//  AppIcons.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// SF Symbol names used across the app, in one place.
enum AppIcons {
    static let store = "bag"
    static let library = "square.stack"
    static let tools = "wrench.and.screwdriver"
    static let certificates = "lock.doc"
    static let settings = "gearshape"
    static let search = "magnifyingglass"
    static let importPackage = "square.and.arrow.down"
    /// The Games tab. `rocket.fill` is the glyph Apple's own App Store uses for
    /// Games, so the tab reads as the same destination rather than as a rocket
    /// someone drew.
    static let games = "rocket.fill"

    static func category(_ category: AppCategory) -> String {
        switch category {
        case .games: return "gamecontroller.fill"
        case .entertainment: return "play.rectangle.fill"
        case .utilities: return "wrench.and.screwdriver.fill"
        case .productivity: return "checklist"
        case .development: return "chevron.left.forwardslash.chevron.right"
        case .social: return "person.2.fill"
        case .media: return "play.square.stack.fill"
        case .customization: return "slider.horizontal.3"
        case .education: return "book.closed.fill"
        case .other: return "square.grid.3x3.fill"
        }
    }
}
