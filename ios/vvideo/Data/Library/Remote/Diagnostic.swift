import Foundation
import MediaEngine

enum Diagnostic {
    static func message(_ error: any Error) -> String {
        if let error = error as? ServiceError {
            let title: String
            switch error.code {
            case "unauthenticated": title = String(localized: "访问令牌无效")
            case "revision_changed": title = String(localized: "文件版本已变化，请刷新")
            case "invalid_argument": title = String(localized: "请求参数无效，请刷新后重试")
            case "method_not_allowed": title = String(localized: "服务器不支持此操作")
            case "thumbnail_unavailable": title = String(localized: "此版本没有可用封面")
            case "internal": title = String(localized: "服务器处理失败")
            case "not_found": title = String(localized: "目录或媒体已不存在")
            case "media_busy", "thumbnail_pending": title = String(localized: "服务器繁忙，请稍后重试")
            default: title = String(localized: "服务器返回错误（HTTP \(error.status)）")
            }
            return error.requestID.isEmpty ? title : "\(title) · \(error.requestID)"
        }
        if let error = error as? SettingsError {
            switch error {
            case .invalidHost: return String(localized: "请输入主机名或 IP 地址")
            case .invalidPort: return String(localized: "端口范围为 1–65535")
            case .invalidToken: return String(localized: "令牌须为 1–4096 个无空格的可见 ASCII 字符")
            case .keychain: return String(localized: "无法访问钥匙串，请解锁后重试")
            case .offline: return String(localized: "媒体库离线")
            case .incompatible: return String(localized: "服务端缺少所需能力")
            }
        }
        if let error = error as? APIResponseError { return String(localized: "响应格式异常（\(error.requestID)）") }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace { return String(localized: "可用空间不足，无法下载原图") }
        if (error as? URLError)?.code == .timedOut { return String(localized: "连接超时") }
        return String(localized: "读取失败，请检查网络和媒体后重试")
    }
}
