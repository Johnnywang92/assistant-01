import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 离线密码管理、随机生成与轮换预警视图
struct PasswordVaultView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \PasswordVaultItem.lastRotatedAt) private var passwords: [PasswordVaultItem]
    @StateObject private var auth = BiometricAuthManager()

    @State private var showingAddSheet = false
    @State private var showingGeneratorSheet = false
    @State private var itemToEdit: PasswordVaultItem? = nil
    @State private var prefillFromGenerator: GeneratedPasswordResult? = nil
    @State private var vaultError: String?
    @State private var migrationReady = false
    @State private var toastMessage: String? = nil

    var body: some View {
        Group {
            if auth.isUnlocked && migrationReady {
                unlockedContent
            } else {
                lockedContent
            }
        }
        .navigationTitle("密码箱")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if auth.isUnlocked {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加密码")
                }
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            AddOrEditPasswordSheet(itemToEdit: nil)
        }
        .sheet(item: $itemToEdit) { item in
            AddOrEditPasswordSheet(itemToEdit: item)
        }
        .sheet(isPresented: $showingGeneratorSheet) {
            StandaloneGeneratorSheet(
                onSaveToVault: { result in
                    prefillFromGenerator = result
                }
            )
        }
        .sheet(item: $prefillFromGenerator) { result in
            AddOrEditPasswordSheet(
                itemToEdit: nil,
                initialPassword: result.password,
                initialMnemonicHint: result.mnemonicHint
            )
        }
        .alert("密码库操作失败", isPresented: Binding(get: { vaultError != nil }, set: { if !$0 { vaultError = nil } })) {
            Button("知道了", role: .cancel) { vaultError = nil }
        } message: { Text(vaultError ?? "") }
        .overlay(alignment: .bottom) {
            if let toast = toastMessage {
                Text(toast)
                    .font(.footnote.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.85)))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, 24)
            }
        }
        .onAppear {
            do {
                try PasswordVaultCrypto.migrateLegacyRecords(context: context)
                migrationReady = true
            } catch {
                vaultError = error.localizedDescription
            }
            if !auth.isUnlocked {
                auth.authenticate(reason: "使用 Face ID / Touch ID 解锁密码保险箱")
            }
        }
    }

    private var unlockedContent: some View {
        List {
            Section {
                Text("所有密码完全保存在本设备私有沙盒中，绝不上传云端。点击任意密码卡片可进入修改，支持生成高强度随机密码与轮换提醒。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            // 快速工具入口
            Section {
                Button {
                    showingGeneratorSheet = true
                } label: {
                    Label("逻辑记忆与强密码生成器", systemImage: "sparkles")
                }
            }

            // 密码项列表
            Section("我的密码档案 (\(passwords.count))") {
                if passwords.isEmpty {
                    ContentUnavailableView(
                        "暂无密码记录",
                        systemImage: "key",
                        description: Text("点击右上角 + 登记重要账号或生成强密码")
                    )
                } else {
                    ForEach(passwords) { item in
                        PasswordVaultRow(
                            item: item,
                            onEdit: {
                                Haptic.light()
                                itemToEdit = item
                            },
                            onFeedback: { msg in
                                showToast(msg)
                            }
                        )
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                Haptic.light()
                                itemToEdit = item
                            } label: {
                                Label("修改", systemImage: "pencil")
                            }
                            .tint(.indigo)
                        }
                    }
                    .onDelete(perform: deleteItems)
                }
            }
        }
        .listStyle(.insetGrouped)
        .themedScrollContentBackground()
        .themedAppBackground()
        .themedRow()
    }

    private var lockedContent: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 64))
                .foregroundStyle(.blue)

            Text("密码保险箱已锁定")
                .font(.title2.bold())

            Text("为了保护你的敏感账号与重要密码安全，\n请验证 Face ID 或锁屏密码以解锁。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                auth.authenticate(reason: "使用 Face ID / Touch ID 解锁密码保险箱")
            } label: {
                Label("点击进行身份验证", systemImage: "faceid")
                    .font(.headline)
                    .frame(maxWidth: 240)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedPageBackground()
        .themedAppBackground()
    }

    private func deleteItems(at offsets: IndexSet) {
        for idx in offsets { context.delete(passwords[idx]) }
        context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "保存") }
    }

    private func showToast(_ message: String) {
        AppMotion.animate { toastMessage = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            AppMotion.animate { toastMessage = nil }
        }
    }
}

// MARK: - 剪贴板安全复制工具

private enum VaultClipboard {
    /// 安全复制敏感密码（同时写入通用纯文本与 UTF-8 标识，60 秒后自动过期且仅限本机）。
    static func copySensitive(_ value: String) {
        let options: [UIPasteboard.OptionsKey: Any] = [
            .expirationDate: Date().addingTimeInterval(60),
            .localOnly: true
        ]
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: value, UTType.utf8PlainText.identifier: value]],
            options: options
        )
        // 极端系统环境下若 setItems 未生效，回落至标准 string 写入，确保用户能可靠粘贴
        if !UIPasteboard.general.hasStrings {
            UIPasteboard.general.string = value
        }
    }

    static func copyPlain(_ value: String) {
        UIPasteboard.general.string = value
    }
}

// MARK: - 密码行卡片

struct PasswordVaultRow: View {
    @Environment(\.modelContext) private var context
    @Bindable var item: PasswordVaultItem
    var onEdit: () -> Void
    var onFeedback: ((String) -> Void)? = nil

    @State private var isRevealed = false
    @State private var isCopied = false
    @State private var revealError: String?

    private var decryptedPassword: String? { try? PasswordVaultCrypto.decrypt(item.passwordEncrypted) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 1. 标题与分类（点击进入修改）
            Button {
                onEdit()
            } label: {
                HStack(spacing: 8) {
                    Label(L10n.tr(item.title), systemImage: "key.horizontal.fill")
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Text(L10n.tr(item.category))
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.secondary.opacity(0.15)))
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            // 2. 账号行
            let cleanAccount = item.account.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanAccount.isEmpty {
                Text("账号: \(cleanAccount)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            // 3. 密码行（清晰系统字体 + 显隐按钮 + 唯一「一键复制」账户和密码）
            HStack(spacing: 10) {
                if isRevealed {
                    Text(decryptedPassword ?? "无法解密")
                        .font(.system(.callout, design: .default).weight(.medium).monospacedDigit())
                        .tracking(0.3)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                } else {
                    Text("••••••••")
                        .font(.subheadline.weight(.semibold))
                        .tracking(2.5)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    Haptic.selection()
                    isRevealed.toggle()
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(isRevealed ? "隐藏密码" : "显示密码")

                Button {
                    guard let password = decryptedPassword, !password.isEmpty else {
                        revealError = "无法解密这条密码，请确认设备安全密钥可用。"
                        Haptic.error()
                        return
                    }
                    let combined = cleanAccount.isEmpty
                        ? password
                        : "账号：\(cleanAccount)\n密码：\(password)"
                    VaultClipboard.copySensitive(combined)
                    Haptic.success()
                    flashCopied()
                    onFeedback?(cleanAccount.isEmpty ? "已复制密码（60 秒后自动清除）" : "已一键复制账号与密码（60 秒后自动清除）")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.caption2.bold())
                        Text(isCopied ? "已复制" : "一键复制")
                            .font(.caption.bold())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(isCopied ? Color.green.opacity(0.16) : Color.accentColor.opacity(0.14))
                    )
                    .foregroundStyle(isCopied ? Color.green : Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("一键复制账号和密码")
                .accessibilityHint("复制到剪贴板，60 秒后自动失效且仅限本机使用")
            }

            // 4. 轮换状态
            HStack {
                Text("已使用 \(item.usedDays) 天")
                if item.isRotationDue {
                    Text("· 建议轮换更新")
                        .foregroundStyle(.red)
                        .bold()
                } else if item.rotateCycleDays > 0 {
                    Text("· 每 \(item.rotateCycleDays) 天轮换")
                }
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .themedRow()
        .alert("无法复制密码", isPresented: Binding(get: { revealError != nil }, set: { if !$0 { revealError = nil } })) {
            Button("知道了", role: .cancel) { revealError = nil }
        } message: { Text(revealError ?? "") }
    }

    private func flashCopied() {
        withAnimation(.easeInOut(duration: 0.2)) { isCopied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation(.easeInOut(duration: 0.2)) { isCopied = false }
        }
    }
}

// MARK: - 添加 / 编辑密码弹窗

struct AddOrEditPasswordSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    var itemToEdit: PasswordVaultItem? = nil
    var initialPassword: String = ""
    var initialMnemonicHint: String = ""

    @State private var title = ""
    @State private var account = ""
    @State private var password = ""
    @State private var originalDecryptedPassword = ""
    @State private var category = "日常账号"
    @State private var rotateDays = 90
    @State private var notes = ""
    @State private var mnemonicHint = ""
    @State private var showingGeneratorSheet = false
    @State private var showingDeleteConfirm = false
    @State private var hasInitialized = false
    @State private var saveError: String?

    let categories = ["日常账号", "工作企业", "银行资产", "路由器设备", "其他"]

    private var isEditing: Bool { itemToEdit != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("账号信息") {
                    TextField("服务/网站名称（如：企业邮箱、路由器管理后台）", text: $title)
                    TextField("账号/用户名/邮箱", text: $account)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Picker("分类", selection: $category) {
                        ForEach(categories, id: \.self) { c in Text(L10n.tr(c)).tag(c) }
                    }
                }

                Section("密码设置") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField("输入或生成密码", text: $password)
                                .font(.system(.callout, design: .default).weight(.medium).monospacedDigit())
                                .tracking(0.3)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)

                            Button {
                                showingGeneratorSheet = true
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "sparkles")
                                        .font(.caption.weight(.semibold))
                                    Text("智能生成")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(Color.accentColor))
                                .fixedSize()
                            }
                            .buttonStyle(.borderless)
                        }

                        if !password.isEmpty {
                            let strength = PasswordSecurityService.evaluateStrength(password: password)
                            let entropy = PasswordSecurityService.estimateEntropy(password: password)

                            HStack(spacing: 8) {
                                Text("强度: \(strength.label)")
                                    .font(.caption.bold())
                                    .foregroundStyle(strength.score >= 3 ? .green : .orange)

                                Text("· \(password.count) 位字符")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)

                                Text("· ~\(entropy) bits 熵")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            if !mnemonicHint.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Image(systemName: "lightbulb.fill")
                                            .foregroundStyle(.yellow)
                                        Text("记忆逻辑")
                                            .font(.caption.bold())
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Button("存入备忘") {
                                            if notes.isEmpty {
                                                notes = mnemonicHint
                                            } else if !notes.contains(mnemonicHint) {
                                                notes += "\n" + mnemonicHint
                                            }
                                            Haptic.light()
                                        }
                                        .font(.caption2)
                                        .buttonStyle(.borderless)
                                    }

                                    Text(mnemonicHint)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(10)
                                .background(Color(.secondarySystemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: AppRadius.chip, style: .continuous))
                            }
                        }
                    }
                }

                Section("安全轮换提醒") {
                    Stepper("每 \(rotateDays) 天提醒更换", value: $rotateDays, in: 30...365, step: 30)
                    TextField("补充安全备忘（可选）", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                }

                if isEditing {
                    Section {
                        Button(role: .destructive) {
                            showingDeleteConfirm = true
                        } label: {
                            HStack {
                                Spacer()
                                Label("删除这条密码记录", systemImage: "trash")
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle(isEditing ? "修改密码" : "添加密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "保存修改" : "保存") {
                        savePassword()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                }
            }
            .onAppear {
                initFormIfNeeded()
            }
            .sheet(isPresented: $showingGeneratorSheet) {
                StandaloneGeneratorSheet(
                    onSelectPassword: { generatedResult in
                        self.password = generatedResult.password
                        self.mnemonicHint = generatedResult.mnemonicHint
                    }
                )
            }
            .alert("确认删除密码记录", isPresented: $showingDeleteConfirm) {
                Button("确认删除", role: .destructive) {
                    if let item = itemToEdit {
                        context.delete(item)
                        context.saveReportingFailure { SaveFailureCenter.shared.report($0, action: "删除密码") }
                        Haptic.warning()
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后无法恢复，确认移除这条密码档案吗？")
            }
            .alert("保存失败", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("知道了", role: .cancel) { saveError = nil }
            } message: { Text(saveError ?? "") }
        }
    }

    private func initFormIfNeeded() {
        guard !hasInitialized else { return }
        hasInitialized = true
        if let item = itemToEdit {
            title = item.title
            account = item.account
            let decrypted = (try? PasswordVaultCrypto.decrypt(item.passwordEncrypted)) ?? ""
            password = decrypted
            originalDecryptedPassword = decrypted
            category = categories.contains(item.category) ? item.category : "其他"
            rotateDays = max(30, min(365, item.rotateCycleDays > 0 ? item.rotateCycleDays : 90))
            notes = item.notes ?? ""
        } else {
            password = initialPassword
            mnemonicHint = initialMnemonicHint
        }
    }

    private func savePassword() {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let encrypted = try PasswordVaultCrypto.encrypt(password)
            if let item = itemToEdit {
                item.title = cleanTitle
                item.account = cleanAccount
                item.passwordEncrypted = encrypted
                item.category = category
                item.notes = cleanNotes.isEmpty ? nil : cleanNotes
                item.rotateCycleDays = rotateDays
                if password != originalDecryptedPassword {
                    item.lastRotatedAt = .now
                }
            } else {
                let item = PasswordVaultItem(
                    title: cleanTitle,
                    account: cleanAccount,
                    passwordEncrypted: encrypted,
                    category: category,
                    notes: cleanNotes.isEmpty ? nil : cleanNotes,
                    rotateCycleDays: rotateDays
                )
                context.insert(item)
            }
            try context.save()
            Haptic.success()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

typealias AddPasswordSheet = AddOrEditPasswordSheet

// MARK: - 逻辑记忆与高熵强密码生成器独立弹窗

struct StandaloneGeneratorSheet: View {
    @Environment(\.dismiss) private var dismiss

    /// 从添加/编辑密码弹窗进入时，用于直接回填密码。
    var onSelectPassword: ((GeneratedPasswordResult) -> Void)? = nil
    /// 从主列表独立进入时，支持一键「存入保险箱」。
    var onSaveToVault: ((GeneratedPasswordResult) -> Void)? = nil

    @State private var selectedMode: PasswordGenerationMode = .memorablePhrase
    @State private var wordCount: Int = 3
    @State private var separator: String = "-"
    @State private var includeDigits: Bool = true
    @State private var includeSymbols: Bool = true
    @State private var classicLength: Int = 16
    @State private var isCopied: Bool = false

    @State private var currentResult: GeneratedPasswordResult = PasswordSecurityService.generateSmartPassword()
    @State private var editablePassword: String = ""

    let separatorOptions = ["-", "_", ".", "!", "#", "@"]

    private var activePassword: String {
        editablePassword
    }

    private var liveResult: GeneratedPasswordResult {
        let pwd = activePassword
        let strength = PasswordSecurityService.evaluateStrength(password: pwd)
        let entropy = PasswordSecurityService.estimateEntropy(password: pwd)
        return GeneratedPasswordResult(
            password: pwd,
            mode: selectedMode,
            mnemonicHint: pwd == currentResult.password ? currentResult.mnemonicHint : "已手动微调，请按你的习惯记忆",
            strengthScore: strength.score,
            strengthLabel: strength.label,
            entropyBits: entropy
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. 生成结果（可直接点击编辑微调）与记忆口诀展示
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("生成的密码（可直接点击修改）", text: $editablePassword)
                                .font(.system(size: 19, weight: .semibold, design: .default).monospacedDigit())
                                .tracking(0.4)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color(.secondarySystemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous))

                            Text("可直接点击上方输入框微调任意字符")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }

                        // 记忆逻辑卡片
                        let result = liveResult
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "brain.head.profile")
                                    .foregroundStyle(.indigo)
                                Text("记忆逻辑与口诀")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.indigo)
                                Spacer()
                                Text("不易破解 · 好记")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Text(result.mnemonicHint)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .background(Color.indigo.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous))

                        // 密码安全指标
                        HStack(spacing: 12) {
                            Label("强度: \(result.strengthLabel)", systemImage: "shield.lefthalf.filled")
                                .font(.caption.bold())
                                .foregroundStyle(result.strengthScore >= 3 ? .green : .orange)

                            Text("· \(result.password.count) 位字符")
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                            Text("· 约 \(result.entropyBits) 位熵")
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                            Spacer()
                        }

                        Divider()

                        // 操作按钮组
                        HStack(spacing: 10) {
                            Button {
                                regenerate()
                                Haptic.light()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.clockwise")
                                    Text("换一个")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)

                            if let onSelect = onSelectPassword {
                                Button {
                                    onSelect(liveResult)
                                    Haptic.success()
                                    dismiss()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "checkmark")
                                        Text("填入密码")
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(activePassword.isEmpty)
                            } else {
                                Button {
                                    VaultClipboard.copySensitive(activePassword)
                                    Haptic.success()
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                        isCopied = true
                                    }
                                    Task {
                                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                                        withAnimation {
                                            isCopied = false
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                        Text(isCopied ? "已复制" : "复制密码")
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .disabled(activePassword.isEmpty)

                                if let onSaveToVault {
                                    Button {
                                        let payload = liveResult
                                        Haptic.success()
                                        dismiss()
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                            onSaveToVault(payload)
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "tray.and.arrow.down")
                                            Text("存入")
                                        }
                                        .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(activePassword.isEmpty)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                } header: {
                    Text("生成结果与记忆助记")
                }

                // 2. 逻辑记忆生成模式切换
                Section {
                    Picker("生成模式", selection: $selectedMode) {
                        ForEach(PasswordGenerationMode.allCases) { mode in
                            Label(L10n.tr(mode.rawValue), systemImage: mode.icon).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedMode) { _, _ in regenerate() }

                    Text(selectedMode.subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("记忆模式选择")
                }

                // 3. 详细参数微调
                Section {
                    if selectedMode == .classicRandom {
                        Stepper("密码长度: \(classicLength) 位", value: $classicLength, in: 8...32)
                            .onChange(of: classicLength) { _, _ in regenerate() }
                    } else {
                        Stepper("词语/音节数量: \(wordCount) 组", value: $wordCount, in: 2...5)
                            .onChange(of: wordCount) { _, _ in regenerate() }

                        Picker("连接分隔符", selection: $separator) {
                            ForEach(separatorOptions, id: \.self) { sep in
                                Text(sep == "-" ? "- (中划线)" : (sep == "_" ? "_ (下划线)" : sep)).tag(sep)
                            }
                        }
                        .onChange(of: separator) { _, _ in regenerate() }
                    }

                    Toggle("包含数字 (如年份/两位随机数)", isOn: $includeDigits)
                        .onChange(of: includeDigits) { _, _ in regenerate() }

                    Toggle("包含特殊字符 (如 ! # @ $)", isOn: $includeSymbols)
                        .onChange(of: includeSymbols) { _, _ in regenerate() }
                } header: {
                    Text("规则与复杂度配置")
                } footer: {
                    Text("💡 科学原理：人类大脑擅长记忆具象画面和语义关联，计算机暴力破解依靠指数穷举。使用 3 组自然意象词搭配符号与数字，密码熵达 50~70 bits，暴力穷举需数千万年，既固若金汤又过目不忘。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("密码生成器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .onAppear {
                regenerate()
            }
        }
    }

    private func regenerate() {
        isCopied = false
        currentResult = PasswordSecurityService.generateSmartPassword(
            mode: selectedMode,
            wordCount: wordCount,
            separator: separator,
            includeDigits: includeDigits,
            includeSymbols: includeSymbols,
            randomLength: classicLength
        )
        editablePassword = currentResult.password
    }
}
