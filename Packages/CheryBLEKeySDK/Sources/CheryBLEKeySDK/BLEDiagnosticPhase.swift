import Foundation

public enum BLEDiagnosticPhase: String, Sendable {
    case idle, connecting, discovering, subscribing, sending, waiting, authenticating, finished
    public var title: String {
        switch self {
        case .idle:return "尚未开始"
        case .connecting:return "连接候选设备"
        case .discovering:return "发现蓝牙服务"
        case .subscribing:return "订阅响应通知"
        case .sending:return "发送信息查询"
        case .waiting:return "等待车辆响应"
        case .authenticating:return "验证钥匙会话"
        case .finished:return "本次诊断已结束"
        }
    }
    public var timeoutMessage: String {
        switch self {
        case .connecting:return "连接超时：设备可能暂不可连接或被其他 App 占用。请靠近车辆后重新扫描。"
        case .discovering:return "服务发现超时：已连接，但尚未完成服务或特征发现。"
        case .subscribing:return "通知订阅超时：尚未收到 FFF2 订阅确认，未发送查询。"
        case .sending:return "写入等待超时：信息请求未全部发出，不会自动重发。"
        case .waiting:return "响应超时：请求已发出，但未收到完整的本次协议信息。"
        default:return "诊断已停止，请重新扫描后再试。"
        }
    }
}
