//
//  RootView.swift
//  CheryCarApp
//
//  根据登录状态切换界面，并统一处理提示弹窗。
//  登录后进入首页 / 车辆 / 我的 三 Tab 结构。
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
                MainTabView()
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

/// 登录后的主框架：三个 Tab 各自包一层 NavigationView，
/// 保证每个 Tab 都能独立推入子页面。
struct MainTabView: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch app.tab {
                case .home:
                    NavigationView { HomeView() }
                        .navigationViewStyle(.stack)
                case .vehicle:
                    NavigationView { VehicleDetailView() }
                        .navigationViewStyle(.stack)
                case .profile:
                    NavigationView { ProfileView() }
                        .navigationViewStyle(.stack)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            AppTabBar()
        }
        .background(Color.appBackground.ignoresSafeArea())
        // 主题强调色通过 Environment 下发，切换皮肤时所有组件自动跟随
        .environment(\.appAccent, app.theme.accent)
        .preferredColorScheme(.dark)
    }
}
