//
//  RootView.swift
//  CheryCarApp
//
//  根据登录状态切换界面，并统一处理提示弹窗。
//

import SwiftUI

struct RootView: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        Group {
            switch app.phase {
            case .loading:
                ProgressView("正在启动…")
            case .loggedOut:
                LoginView()
            case .loggedIn:
                VehicleView()
            }
        }
        .animation(.default, value: app.phase)
        .alert("提示", isPresented: Binding(
            get: { app.notice != nil },
            set: { if !$0 { app.notice = nil } }
        )) {
            Button("好", role: .cancel) { app.notice = nil }
        } message: {
            Text(app.notice ?? "")
        }
    }
}
