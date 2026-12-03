import SwiftUI

/// 证书签名状态与手机端一键触发 Mac 无线续签页面。
struct AppRenewSettingsView: View {
    @ObservedObject private var service = AppRenewService.shared
    @State private var showSetupGuide = false
    @State private var showLogs = false

    private var expiryDate: Date { ExpiryReminder.expiryDate }
    private var hasRealProfile: Bool { ExpiryReminder.actualExpiryDate != nil }
    private var daysLeft: Int { ExpiryReminder.daysLeft }

    private var remainingProgress: Double {
        let total: TimeInterval = 7 * 24 * 3600
        let remaining = max(0, expiryDate.timeIntervalSinceNow)
        return min(1.0, remaining / total)
    }

    private var statusColor: Color {
        if expiryDate <= .now || daysLeft <= 1 { return .red }
        if daysLeft <= 2 { return .orange }
        return .green
    }

    var body: some View {
        Form {
            // 1. 当前签名状态卡
            Section("当前签名有效期") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Label(ExpiryReminder.displayDescription, systemImage: "signature")
                            .font(.headline)
                            .foregroundStyle(statusColor)
                        Spacer()
                        Text(hasRealProfile ? "真机描述文件" : "调试/估算")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(.tertiarySystemFill)))
                            .foregroundStyle(.secondary)
                    }

                    ProgressView(value: remainingProgress)
                        .tint(statusColor)

                    Text("到期时间：\(expiryDate.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            // 2. 一键无线续签操作区
            Section {
                Button {
                    Task { await service.triggerRenew() }
                } label: {
                    HStack(spacing: 10) {
                        if service.isRenewRunning || service.isRequesting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                .font(.title3)
                        }
                        Text(service.isRenewRunning ? "正在无线续签中…" : "立即无线续签（7 天）")
                            .font(.headline)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .disabled(!service.isConfigured || service.isRenewRunning || service.isRequesting)

                if let status = service.remoteStatus {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Mac 状态：\(status.message)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(status.state == "failed" ? .red : (status.state == "succeeded" ? .green : .secondary))
                            Spacer()
                            if !status.logTail.isEmpty {
                                Button(showLogs ? "收起日志" : "查看日志") {
                                    withAnimation { showLogs.toggle() }
                                }
                                .font(.caption2.bold())
                                .buttonStyle(.borderless)
                            }
                        }

                        if showLogs && !status.logTail.isEmpty {
                            ScrollView {
                                Text(status.logTail)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 180)
                            .padding(8)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: AppRadius.small, style: .continuous))
                        }
                    }
                }

                if let feedback = service.lastFeedback {
                    Label(feedback, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                if let error = service.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("远程触发续签")
            } footer: {
                Text("点击后将通知 Mac 后台执行无线重签与覆盖安装（约 30~90 秒，安装完成时 App 会自动闪退重启并刷新为 7 天有效期，所有数据完整保留）。需确保 iPhone 与 Mac 在同一局域网 Wi-Fi 下。")
            }

            // 3. Mac 服务连接配置
            Section("Mac 续签服务配置") {
                TextField("Mac 地址（如 http://100.x.y.z:18765）", text: $service.serverURLString)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                SecureField("鉴权 Token（自动安全存入钥匙串）", text: $service.token)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                Button {
                    Task { await service.fetchStatus(silent: false) }
                } label: {
                    HStack {
                        Label("测试连接并同步状态", systemImage: "antenna.radiowaves.left.and.right")
                        Spacer()
                        if service.isRequesting {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(!service.isConfigured || service.isRequesting)
            }

            // 4. Mac 端一键部署指南
            Section {
                DisclosureGroup("如何在 Mac 上开启续签服务？", isExpanded: $showSetupGuide) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. 在 Mac 项目根目录终端执行一次安装命令（自动生成 Token 并设为开机自启）：")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text("./scripts/install_renew_server_agent.sh")
                            .font(.system(.caption, design: .monospaced))
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: AppRadius.small, style: .continuous))
                            .textSelection(.enabled)

                        Text("2. 将终端输出的 Tailscale 地址（或局域网地址）与 Token 填到上方即可。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text("3. 如需卸载后台服务，运行 ./scripts/install_renew_server_agent.sh --uninstall。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .themedScrollContentBackground()
        .themedAppBackground()
        .themedRow()
        .navigationTitle("无线续签")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if service.isConfigured {
                Task { await service.fetchStatus(silent: true) }
            }
        }
        .onDisappear {
            service.stopPolling()
        }
    }
}
