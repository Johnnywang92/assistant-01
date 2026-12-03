import Foundation
import Security
import SwiftUI

/// Mac 端无线续签服务返回的状态快照。
public struct RemoteRenewStatus: Decodable, Equatable, Sendable {
    public var state: String          // idle | running | succeeded | failed
    public var running: Bool
    public var startedAt: String?
    public var finishedAt: String?
    public var exitCode: Int?
    public var message: String
    public var host: String?
    public var profileExpiryISO: String?
    public var logTail: String
}

private struct RemoteRenewTriggerResponse: Decodable {
    var accepted: Bool
    var state: String
    var message: String
}

private struct RemoteRenewErrorResponse: Decodable {
    var error: String
}

/// 手机端一键触发 Mac 无线续签服务管理器。
///
/// - Mac 地址存 UserDefaults（如 `http://100.x.y.z:18765` 或 `http://192.168.x.x:18765`）
/// - 鉴权 Token 安全存放在本机 iOS Keychain
/// - 触发续签后自动轮询 `/status` 展示实时进度与日志
@MainActor
public final class AppRenewService: ObservableObject {
    public static let shared = AppRenewService()

    private static let serverURLKey = "app_renew_server_url_v1"
    private static let keychainService = "com.yifanwang.assistant01.renew"
    private static let keychainAccount = "renew_server_token"

    @Published public var serverURLString: String {
        didSet {
            UserDefaults.standard.set(serverURLString.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.serverURLKey)
        }
    }

    @Published public var token: String {
        didSet {
            Self.saveTokenToKeychain(token.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @Published public private(set) var isRequesting = false
    @Published public private(set) var remoteStatus: RemoteRenewStatus? = nil
    @Published public private(set) var lastFeedback: String? = nil
    @Published public private(set) var lastError: String? = nil

    private var pollingTask: Task<Void, Never>?

    private init() {
        self.serverURLString = UserDefaults.standard.string(forKey: Self.serverURLKey) ?? ""
        self.token = Self.loadTokenFromKeychain() ?? ""
    }

    public var isConfigured: Bool {
        normalizedBaseURL() != nil && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isRenewRunning: Bool {
        remoteStatus?.running == true
    }

    /// 将用户输入规范化为合法 Base URL（支持省略 `http://`）。
    public func normalizedBaseURL() -> URL? {
        var raw = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if !raw.contains("://") {
            raw = "http://\(raw)"
        }
        while raw.hasSuffix("/") {
            raw.removeLast()
        }
        return URL(string: raw)
    }

    // MARK: - 网络请求

    /// 测试连接并刷新 Mac 端当前状态与日志。
    public func fetchStatus(silent: Bool = false) async {
        guard let baseURL = normalizedBaseURL() else {
            if !silent { lastError = "请先填写有效的 Mac 服务地址（如 http://100.x.y.z:18765）" }
            return
        }
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            if !silent { lastError = "请先填写鉴权 Token" }
            return
        }

        if !silent {
            isRequesting = true
            lastError = nil
            lastFeedback = nil
        }
        defer {
            if !silent { isRequesting = false }
        }

        let endpoint = baseURL.appendingPathComponent("status")
        var req = URLRequest(url: endpoint)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                lastError = "未收到有效的 HTTP 响应"
                return
            }
            if http.statusCode == 200 {
                let decoded = try JSONDecoder().decode(RemoteRenewStatus.self, from: data)
                remoteStatus = decoded
                lastError = nil
                if !silent {
                    let hostText = decoded.host.map { "（\($0)）" } ?? ""
                    lastFeedback = "已连接 Mac 续签服务\(hostText)"
                    Haptic.success()
                }
                if decoded.running {
                    startPollingIfNeeded()
                }
            } else {
                let errMsg = (try? JSONDecoder().decode(RemoteRenewErrorResponse.self, from: data))?.error
                lastError = errMsg ?? "服务返回错误状态码 \(http.statusCode)"
                if !silent { Haptic.error() }
            }
        } catch {
            if !silent {
                lastError = "连接失败：\(error.localizedDescription)"
                Haptic.error()
            }
        }
    }

    /// 触发 Mac 后台执行无线续签，并自动开始轮询进度。
    public func triggerRenew() async {
        guard let baseURL = normalizedBaseURL() else {
            lastError = "请先填写 Mac 服务地址"
            return
        }
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            lastError = "请先填写鉴权 Token"
            return
        }

        isRequesting = true
        lastError = nil
        lastFeedback = nil
        defer { isRequesting = false }

        let endpoint = baseURL.appendingPathComponent("renew")
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                lastError = "未收到有效的 HTTP 响应"
                return
            }
            if http.statusCode == 202 || http.statusCode == 409 {
                let decoded = try? JSONDecoder().decode(RemoteRenewTriggerResponse.self, from: data)
                lastFeedback = decoded?.message ?? "已触发无线续签，正在执行…"
                Haptic.success()
                await fetchStatus(silent: true)
                startPollingIfNeeded()
            } else {
                let errMsg = (try? JSONDecoder().decode(RemoteRenewErrorResponse.self, from: data))?.error
                lastError = errMsg ?? "触发失败（HTTP \(http.statusCode)）"
                Haptic.error()
            }
        } catch {
            lastError = "触发失败：\(error.localizedDescription)"
            Haptic.error()
        }
    }

    public func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    private func startPollingIfNeeded() {
        guard pollingTask == nil else { return }
        pollingTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.pollingTask = nil
                }
            }
            for _ in 0..<80 { // 最多轮询约 4 分钟
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                await self.fetchStatus(silent: true)
                if let status = self.remoteStatus, !status.running {
                    if status.state == "succeeded" {
                        self.lastFeedback = status.message
                        Haptic.success()
                    } else if status.state == "failed" {
                        self.lastError = status.message
                        Haptic.error()
                    }
                    return
                }
            }
        }
    }

    // MARK: - Keychain 读写

    private static func saveTokenToKeychain(_ value: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(insert as CFDictionary, nil)
    }

    private static func loadTokenFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
