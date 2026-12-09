//
//  CheryCarApp.swift
//  CheryCarApp
//
//  App 入口。
//

import SwiftUI

@main
struct CheryCarApp: App {
    @StateObject private var app = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .task { await app.start() }
        }
    }
}
