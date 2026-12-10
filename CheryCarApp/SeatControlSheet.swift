//
//  SeatControlSheet.swift
//  CheryCarApp
//
//  座椅加热 / 通风的座位与档位选择。
//  选完只回传参数，真正的指令仍由调用方走二次确认后发送。
//
//  兼容性：全部 API 限制在 iOS 15 可用。
//

import SwiftUI

struct SeatControlSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.appAccent) private var accent

    let mode: AppState.SeatMode
    /// 选好座位与档位后回调。
    let confirm: (AppState.SeatOption, Int) -> Void
    let cancel: () -> Void

    @State private var selectedSeat: AppState.SeatOption?
    @State private var grade = 0

    private var options: [AppState.SeatOption] { app.seatOptions(for: mode) }

    /// 当前座位的最大档位。切换座位时如果档位超出上限要回落。
    private var maxGrade: Int {
        guard let selectedSeat else { return 3 }
        return app.seatMaxGrade(for: selectedSeat)
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if options.isEmpty {
                        emptyState
                    } else {
                        seatSection
                        gradeSection
                        noticeSection
                    }
                }
                .padding(16)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("座椅\(mode.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消", action: cancel)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("确定") {
                        guard let selectedSeat else { return }
                        confirm(selectedSeat, min(grade, maxGrade))
                    }
                    .disabled(selectedSeat == nil)
                }
            }
            .onAppear {
                // 默认选中第一个座位（主驾驶），省一次点击。
                if selectedSeat == nil { selectedSeat = options.first }
            }
            .onChange(of: selectedSeat) { _ in
                // 三排座椅多一档，普通座椅少一档；换座位后把档位夹回合法范围。
                if grade > maxGrade { grade = maxGrade }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - 座位

    private var seatSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选择座位")
                .font(.subheadline.bold())

            VStack(spacing: 0) {
                // SeatOption 本身是 Identifiable，直接用 ForEach(options) 即可。
                //
                // 不要写 ForEach(Array(options.enumerated()), id: \.element.id) { index, seat in }：
                // Swift 不支持指向元组元素的 KeyPath（报 key path cannot refer to tuple
                // element），而且 ForEach 的 content 闭包只接收一个元组参数，
                // 拆成 { index, seat in } 两个形参在 Swift 3 之后也不再合法。
                // 所以「除第一项外都加分割线」改用座位自身判断。
                ForEach(options) { seat in
                    if seat.id != options.first?.id {
                        Divider().overlay(Color.appStroke)
                    }
                    Button {
                        selectedSeat = seat
                    } label: {
                        HStack {
                            Text(seat.label)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                            Spacer()
                            if selectedSeat == seat {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(accent)
                            }
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    // MARK: - 档位

    private var gradeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("档位")
                .font(.subheadline.bold())

            // 0 档是关闭，所以档位按钮是「关闭 / 低档 / 中档 / 高档（/ 最高档）」。
            HStack(spacing: 8) {
                ForEach(0...maxGrade, id: \.self) { value in
                    Button {
                        grade = value
                    } label: {
                        VStack(spacing: 4) {
                            Text("\(value)")
                                .font(.headline)
                            Text(app.seatGradeText(value))
                                .font(.caption2)
                        }
                        .foregroundStyle(grade == value ? accent : Color.appSubtle)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(grade == value ? accent.opacity(0.16) : Color.appCard)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 说明

    private var noticeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("功能需车辆硬件支持，以最终回执为准。")
            if app.platformName == "STSP" {
                Text("STSP 平台不设置运行时长，不承诺自动关闭；后排通风和三排座椅暂不支持。")
            } else {
                Text("按所选座位单独设置。")
            }
            Text("该指令未经本 SDK 实车验证。")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 无可用座位

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title2)
                .foregroundStyle(Color.appWarn)
            Text("当前平台不支持座椅\(mode.rawValue)")
                .font(.subheadline.bold())
            Text("可在「我的 → 关于本 App」查看当前平台。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(14)
        .background(Color.appCard, in: RoundedRectangle(cornerRadius: 14))
    }
}
