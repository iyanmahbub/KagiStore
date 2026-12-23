//
//  SampleStoreData.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

#if DEBUG
    /// Sample rows for previews and screenshots — no network, no disk.
    enum SampleStoreData {
        struct SampleApp: Identifiable, Hashable {
            let id: String
            let name: String
            let developer: String
            let version: String
        }

        static let apps: [SampleApp] = [
            SampleApp(
                id: "com.example.alpha", name: "Alpha",
                developer: "Example Studio", version: "2.1.0"),
            SampleApp(
                id: "com.example.beta", name: "Beta",
                developer: "Example Studio", version: "1.4.2"),
            SampleApp(
                id: "com.example.gamma", name: "Gamma",
                developer: "Sample Works", version: "3.0.1"),
        ]
    }
#endif
