//
//  LoginView.swift
//  CheryCarApp
//
//  登录页：支持密码登录与短信验证码登录。
//  密码与验证码只存在于输入框内存，不写入任何存储。
//

import SwiftUI
import CheryVehicleSDK

struct LoginView: View {
    @EnvironmentObject private var app: AppState

    @State private var phone = ""
    @State private var password = ""
    @State private var smsCode = ""
    @State private var mode: Mode = .password
    @State private var smsSent = false

    private enum Mode: String, CaseIterable {
        case password = "密码登录"
        case sms = "短信登录"
    }

    private var phoneValid: Bool {
        phone.range(of: "^[0-9]{11}$", options: .regularExpression) != nil
    }

    private var canSubmit: Bool {
        guard phoneValid, !app.busy else { return false }
        switch mode {
        case .password:
            return !password.isEmpty
        case .sms:
            return smsSent && smsCode.count >= 4
        }
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Picker("方式", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                }

                Section("奇瑞账号") {
                    TextField("手机号（11 位）", text: $phone)
                        .keyboardType(.numberPad)
                        .textContentType(.telephoneNumber)
                        .autocorrectionDisabled()
                }

                if mode == .password {
                    Section("密码") {
                        SecureField("登录密码", text: $password)
                            .textContentType(.password)
                    }
                } else {
                    Section("短信验证码") {
                        HStack {
                            TextField("4 位以上验证码", text: $smsCode)
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                            Button(smsSent ? "已发送" : "获取验证码") {
                                app.prepareSlider(phone: phone)
                            }
                            .disabled(!phoneValid || app.busy)
                        }
                        if smsSent {
                            Text("短信已发送，请查收后输入验证码。验证码不会自动重发。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        if app.busy {
                            HStack {
                                ProgressView()
                                Text(app.busyText.isEmpty ? "处理中…" : app.busyText)
                            }
                        } else {
                            Text(mode == .password ? "登录" : "用验证码登录")
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                    .disabled(!canSubmit)
                }

                Section {
                    Text("""
                    本 App 使用非官方的奇瑞云端协议，仅供车主本人使用自己的账号和车辆。
                    登录凭据只保存在本机钥匙串，不会上传到任何第三方服务器。
                    """)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("奇瑞车控")
            // 滑块安全验证：SDK 自带的 WKWebView 组件，通过后才会发送一条短信
            .sheet(isPresented: $app.showSlider) {
                if let session = app.sliderSession {
                    SliderCaptchaView(session: session, presentation: .lightweight) { result in
                        Task { @MainActor in
                            let sent = await app.handleSlider(result, phone: phone)
                            if sent { smsSent = true }
                        }
                    }
                    .ignoresSafeArea()
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func submit() async {
        switch mode {
        case .password:
            let secret = password
            await app.login(phone: phone, password: secret)
        case .sms:
            await app.loginWithSMS(phone: phone, code: smsCode)
        }
    }
}
