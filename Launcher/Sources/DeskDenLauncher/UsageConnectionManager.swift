import AppKit
import Combine
import Foundation
import LauncherCore

enum UsageConnectionService: String, CaseIterable, Identifiable {
    case codex, claude, deepseek, iproyal, bandwagon
    var id: String { rawValue }
    var title: String {
        switch self { case .codex: "Codex 订阅"; case .claude: "Claude 订阅"; case .deepseek: "DeepSeek API"; case .iproyal: "IPRoyal"; case .bandwagon: "搬瓦工" }
    }
    var defaultName: String {
        switch self { case .codex: "Codex"; case .claude: "Claude"; default: title }
    }
    var aiProvider: AIProvider? { self == .codex ? .codex : self == .claude ? .claude : nil }
    var trafficKind: ProviderUsageKind? { self == .iproyal ? .iproyal : self == .bandwagon ? .bandwagon : nil }
}

struct UsageConnectionDraft: Equatable {
    var service: UsageConnectionService?
    var name = ""
    var appearance = UsageCardAppearance(categoryID: "uncategorized")
    var resourceID = ""
    var secret = ""
    var declaredPlan: AIAccountPlan?
    var thresholdMB = "1000"
    var minimumHours = "1"
    var maximumHours = "6"
}

struct UsageManagedConnection: Identifiable {
    let id: String
    let name: String
    let detail: String
    let service: UsageConnectionService
    let appearance: UsageCardAppearance
    let connected: Bool
}

/// The editor owns only a short-lived draft. Credentials are passed directly to
/// existing verified connection models and are never part of display settings.
@MainActor final class UsageConnectionManager: ObservableObject, Identifiable {
    let id = UUID()
    let initialSourceID: String?
    @Published var draft = UsageConnectionDraft() {
        didSet {
            guard !loadingDraft else { return }
            if draft.name != oldValue.name { editedDisplayFields.insert(.name) }
            if draft.appearance.icon != oldValue.appearance.icon { editedDisplayFields.insert(.icon) }
            if draft.appearance.categoryID != oldValue.appearance.categoryID { editedDisplayFields.insert(.category) }
            if draft.appearance.visible != oldValue.appearance.visible { editedDisplayFields.insert(.visibility) }
            if draft.declaredPlan != oldValue.declaredPlan { editedDisplayFields.insert(.plan) }
        }
    }
    private enum DisplayField: Hashable { case name, icon, category, visibility, plan }
    private var editedDisplayFields = Set<DisplayField>()
    private var loadingDraft = false
    @Published private(set) var selectedSourceID: String?
    @Published private(set) var busy = false
    @Published var error: String?
    @Published var notice: String?
    private var waitingForSubscription: AIProvider?
    @Published var confirmingDiscard = false
    @Published var discardTitle = "放弃未保存的修改？"
    @Published var discardDetail = "本次连接修改尚未保存。"
    private var original = UsageConnectionDraft()
    private var originalTraffic: ProviderUsageConfiguration?
    private var originalAPI: APIBalanceConfiguration?
    private var newIdentifier = UUID()
    private var initialized = false
    private var pendingAction: (() -> Void)?
    private var verifiedOrder: ProviderUsageSnapshot?
    private var verifiedResourceID: String?

    init(sourceID: String? = nil) { initialSourceID = sourceID }
    private struct SessionDraft {
        var value: UsageConnectionDraft
        var original: UsageConnectionDraft
        var traffic: ProviderUsageConfiguration?
        var api: APIBalanceConfiguration?
        var identifier: UUID
        var editedFields: Set<DisplayField>
        var verifiedOrder: ProviderUsageSnapshot?
        var verifiedResourceID: String?
    }
    // In-memory only; switching never writes connection settings or credentials.
    private var sessionDrafts: [String: SessionDraft] = [:]
    private var lastNewService: UsageConnectionService?
    private var draftKey: String { selectedSourceID ?? "new:" + (draft.service?.rawValue ?? "none") }
    var hasChanges: Bool { draft != original }
    var hasSessionChanges: Bool { hasChanges || sessionDrafts.values.contains { $0.value != $0.original } }
    var isNew: Bool { selectedSourceID == nil }
    var existingSubscriptionID: String? {
        guard isNew, let provider = draft.service?.aiProvider else { return nil }
        // Each local CLI has one built-in subscription source. A new card must
        // not silently overwrite its appearance or declared membership plan.
        return UsagePresentationSourceID.ai(provider)
    }
    var canKeepTrafficCredential: Bool {
        guard let source = originalTraffic else { return false }
        return source.credentialID != nil && draft.service?.trafficKind == source.kind
            && draft.resourceID.trimmingCharacters(in: .whitespacesAndNewlines) == source.resourceID
    }
    static let pausedMessage = "来源已暂停。请在用量概览启用后再读取或验证连接。"
    func sourceIsPaused(app: WorkbenchAppModel) -> Bool {
        if let provider = draft.service?.aiProvider { return !app.ai.configuration(for: provider).enabled }
        if let id = originalTraffic?.id { return app.providerUsage.sources.first { $0.id == id }?.enabled != true }
        if let id = originalAPI?.id { return app.apiBalance.sources.first { $0.id == id }?.enabled != true }
        return false
    }
    var primaryTitle: String {
        if busy { return "正在处理…" }
        if draft.service == .deepseek && (originalAPI == nil || !draft.secret.isEmpty) { return "验证并保存" }
        if draft.service == .bandwagon && (!canKeepTrafficCredential || !draft.secret.isEmpty) { return "验证并保存" }
        return isNew ? "添加连接" : "保存修改"
    }

    func prepare(app: WorkbenchAppModel) {
        guard !initialized else { return }; initialized = true
        if let initialSourceID { load(initialSourceID, app: app) }
    }
    func connections(app: WorkbenchAppModel) -> [UsageManagedConnection] {
        var entries = AIProvider.allCases.map { provider -> UsageManagedConnection in
            let key = UsagePresentationSourceID.ai(provider), appearance = app.usageAppearance.appearance(for: key)
            let summary = app.ai.providerSummaries.first { $0.provider == provider }
            let connected = app.ai.configuration(for: provider).enabled && summary?.state == .ready
            return .init(id: key, name: appearance.displayName ?? provider.title,
                         detail: !app.ai.configuration(for: provider).enabled ? "已关闭" : summary?.effectiveAccountPlan?.title ?? (connected ? "本机来源" : "尚未读取"),
                         service: provider == .codex ? .codex : .claude, appearance: appearance, connected: connected)
        }
        entries += app.providerUsage.sources.map { source in
            let key = UsagePresentationSourceID.service(source.id), appearance = app.usageAppearance.appearance(for: key)
            let state = app.providerUsage.state(for: source.id)
            return .init(id: key, name: appearance.displayName ?? source.name,
                         detail: source.enabled ? (source.kind == .iproyal ? "订单 " : "实例 ") + source.resourceID : "已暂停",
                         service: source.kind == .iproyal ? .iproyal : .bandwagon, appearance: appearance,
                         connected: source.enabled && state.snapshot != nil && state.message == nil)
        }
        entries += app.apiBalance.sources.map { source in
            let key = UsagePresentationSourceID.api(source.id), appearance = app.usageAppearance.appearance(for: key)
            let state = app.apiBalance.state(for: source.id)
            return .init(id: key, name: appearance.displayName ?? source.name, detail: source.enabled ? "DeepSeek API" : "已暂停",
                         service: .deepseek, appearance: appearance, connected: source.enabled && state.snapshot != nil && state.message == nil)
        }
        return entries
    }
    func select(_ sourceID: String, app: WorkbenchAppModel) {
        guard !busy, sourceID != selectedSourceID else { return }
        stashDraft()
        load(sourceID, app: app)
        restoreDraft(sourceID)
    }
    func add() {
        guard !busy, !isNew else { return }
        stashDraft(); reset()
        restoreDraft("new:" + (lastNewService?.rawValue ?? "none"))
    }
    func requestClose(_ close: @escaping () -> Void) {
        requestTransition { [weak self] in self?.sessionDrafts.removeAll(); self?.reset(); close() }
    }
    func keepEditing() { pendingAction = nil; confirmingDiscard = false }
    func discardChanges() {
        let action = pendingAction; pendingAction = nil; confirmingDiscard = false
        clearSecret(); action?()
    }
    func selectService(_ service: UsageConnectionService?) {
        guard !busy, selectedSourceID == nil, draft.service != service else { return }
        stashDraft()
        lastNewService = service
        let targetKey = "new:" + (service?.rawValue ?? "none")
        if sessionDrafts[targetKey] != nil { restoreDraft(targetKey); return }
        let change = { [weak self] in
            guard let self else { return }
            self.loadingDraft = true
            defer { self.loadingDraft = false }
            let old = self.draft.service
            if self.draft.name.isEmpty || self.draft.name == old?.defaultName { self.draft.name = service?.defaultName ?? "" }
            self.newIdentifier = UUID()
            self.draft.service = service; self.draft.resourceID = ""; self.draft.secret = ""
            self.draft.declaredPlan = nil
            self.editedDisplayFields.remove(.plan)
            self.draft.minimumHours = "1"; self.draft.maximumHours = "6"; self.draft.thresholdMB = "1000"
            self.verifiedOrder = nil; self.verifiedResourceID = nil; self.error = nil; self.notice = nil
        }
        change()
    }
    func reconcileCategories(_ categories: [UsageCardCategory]) {
        let valid = Set(categories.map(\.id))
        if let category = draft.appearance.categoryID, !valid.contains(category) { draft.appearance.categoryID = "uncategorized" }
        if let category = original.appearance.categoryID, !valid.contains(category) { original.appearance.categoryID = "uncategorized" }
        for key in Array(sessionDrafts.keys) {
            if let category = sessionDrafts[key]?.value.appearance.categoryID, !valid.contains(category) { sessionDrafts[key]?.value.appearance.categoryID = "uncategorized" }
            if let category = sessionDrafts[key]?.original.appearance.categoryID, !valid.contains(category) { sessionDrafts[key]?.original.appearance.categoryID = "uncategorized" }
        }
    }

    func connectSubscription(app: WorkbenchAppModel, allowDirectorySelection: Bool = false, claude: ClaudeConnectionAction = .check) {
        guard !busy, let provider = draft.service?.aiProvider else { return }
        guard !sourceIsPaused(app: app) else { notice = nil; error = Self.pausedMessage; return }
        // Local subscriptions are unique sources. Connecting from the new form
        // reuses that source without replacing its saved card customization.
        if isNew {
            let pending = draft
            let changed = editedDisplayFields
            load(UsagePresentationSourceID.ai(provider), app: app)
            if changed.contains(.name) { draft.name = pending.name }
            if changed.contains(.icon) { draft.appearance.icon = pending.appearance.icon }
            if changed.contains(.category) { draft.appearance.categoryID = pending.appearance.categoryID }
            if changed.contains(.visibility) { draft.appearance.visible = pending.appearance.visible }
            if changed.contains(.plan) { draft.declaredPlan = pending.declaredPlan }
        }
        error = nil; notice = nil
        waitingForSubscription = nil
        busy = true
        Task { @MainActor [weak self, weak app] in
            guard let self, let app else { return }
            defer { self.busy = false }
            let result: AISubscriptionConnectionResult
            if provider == .claude {
                result = await app.ai.connectClaude(claude)
            } else {
                result = allowDirectorySelection
                    ? await UsageSubscriptionAuthorization.connect(model: app.ai, provider: provider)
                    : await app.ai.connectLocalSubscription(provider: provider)
            }
            switch result {
            case .ready(let message): self.notice = message
            case .waiting(let message): self.notice = message; self.waitingForSubscription = provider
            case .authorizationRequired(let message), .failed(let message): self.error = message
            }
        }
    }
    func updateSubscriptionStatus(app: WorkbenchAppModel) {
        guard let provider = waitingForSubscription,
              let summary = app.ai.providerSummaries.first(where: { $0.provider == provider }),
              app.ai.configuration(for: provider).enabled, summary.state == .ready,
              let source = summary.snapshot?.source,
              provider == .claude ? [.claudeCLI, .claudeStatusLine].contains(source) : source == .localSession else { return }
        waitingForSubscription = nil
        notice = "已连接本机 " + provider.title + " 订阅，额度已更新。"
    }
    func checkBrowser(app: WorkbenchAppModel) {
        guard !busy else { return }
        error = nil
        if app.providerBrowser.isConnected {
            notice = sourceIsPaused(app: app) ? "已检测到 Chrome 连接器。当前来源已暂停。" : "已检测到 Chrome 连接器，可以读取订单。"
        } else {
            notice = "尚未检测到连接器，请打开连接指南完成安装并保持 Chrome 运行。"
        }
    }
    func verifyOrder(app: WorkbenchAppModel) {
        guard !busy, draft.service == .iproyal else { return }
        guard !sourceIsPaused(app: app) else { notice = nil; error = Self.pausedMessage; return }
        let candidate: ProviderUsageConfiguration
        do { candidate = try trafficConfiguration(currentSources: app.providerUsage.sources) } catch { self.error = error.localizedDescription; return }
        verifiedOrder = nil; verifiedResourceID = nil
        busy = true; error = nil; notice = nil
        Task { @MainActor [weak self, weak app] in
            guard let self, let app else { return }
            defer { self.busy = false }
            do {
                guard !self.sourceIsPaused(app: app) else { throw ProviderUsageFailure.unavailable(Self.pausedMessage) }
                let read = Task {
                    try Task.checkCancellation()
                    return try await app.providerBrowser.request(configuration: candidate)
                }
                // The overview may pause or remove this source while Chrome is reading.
                let observation = self.originalTraffic.map { source in
                    app.providerUsage.$sources.sink { sources in
                        if !sources.contains(where: { $0.id == source.id && $0.enabled }) { read.cancel() }
                    }
                }
                defer { observation?.cancel() }
                let snapshot = try await read.value
                guard !read.isCancelled, !self.sourceIsPaused(app: app) else { throw ProviderUsageFailure.cancelled }
                self.verifiedOrder = snapshot; self.verifiedResourceID = candidate.resourceID
                self.notice = "已读取订单额度，保存后添加到卡片列表。"
            } catch {
                self.error = self.sourceIsPaused(app: app) ? Self.pausedMessage : error.localizedDescription
            }
        }
    }
    func save(app: WorkbenchAppModel) {
        guard !busy, let service = draft.service else { return }
        guard existingSubscriptionID == nil else { error = "此本机订阅已有连接，请选择编辑已有连接。"; return }
        guard app.usageAppearance.storageError == nil else { error = app.usageAppearance.storageError; return }
        var display = draft.appearance
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { error = "请填写卡片名称。"; return }
        display.displayName = name
        do {
            try display.validate()
            guard let category = display.categoryID, app.usageAppearance.preferences.categories.contains(where: { $0.id == category }) else { throw UsagePresentationError.invalid }
            let prospectiveKey = service.aiProvider.map(UsagePresentationSourceID.ai)
                ?? (service == .deepseek ? UsagePresentationSourceID.api(originalAPI?.id ?? newIdentifier) : UsagePresentationSourceID.service(originalTraffic?.id ?? newIdentifier))
            var preferences = app.usageAppearance.preferences
            preferences.cards[prospectiveKey] = display
            if !preferences.sourceOrder.contains(prospectiveKey) { preferences.sourceOrder.append(prospectiveKey) }
            try preferences.validate()
        } catch { self.error = error.localizedDescription; return }
        error = nil; notice = nil; busy = true
        let savingDraftKey = draftKey
        Task { @MainActor [weak self, weak app] in
            guard let self, let app else { return }
            defer { self.busy = false }
            var previousPlan: AIAccountPlan?
            var changedPlanProvider: AIProvider?
            do {
                let key: String
                if let id = self.originalTraffic?.id, !app.providerUsage.sources.contains(where: { $0.id == id }) {
                    throw ProviderUsageFailure.unavailable("连接已移除，请重新选择来源。")
                }
                if self.sourceIsPaused(app: app),
                   !self.draft.secret.isEmpty || self.originalTraffic.map({ self.draft.resourceID.trimmingCharacters(in: .whitespacesAndNewlines) != $0.resourceID }) == true {
                    throw ProviderUsageFailure.unavailable(Self.pausedMessage)
                }
                if let provider = service.aiProvider {
                    key = UsagePresentationSourceID.ai(provider)
                    previousPlan = app.ai.configuration(for: provider).declaredPlan
                    if self.editedDisplayFields.contains(.plan), previousPlan != self.draft.declaredPlan {
                        guard app.ai.setDeclaredPlan(self.draft.declaredPlan, provider: provider) else {
                            throw AIUsageError.invalid(app.ai.errorMessage ?? "会员显示设置未能保存。")
                        }
                        changedPlanProvider = provider
                    }
                } else if service == .deepseek {
                    let source = try await app.apiBalance.validateAndSave(name: name, key: self.draft.secret, editingID: self.originalAPI?.id)
                    self.originalAPI = source; key = UsagePresentationSourceID.api(source.id)
                } else {
                    let candidate = try self.trafficConfiguration(currentSources: app.providerUsage.sources)
                    let resourceChanged = self.originalTraffic?.resourceID != candidate.resourceID
                    if service == .iproyal, resourceChanged, self.verifiedResourceID != candidate.resourceID {
                        throw ProviderUsageFailure.unavailable("请先读取此订单的额度，确认连接有效。")
                    }
                    guard await app.providerUsage.save(candidate, secret: self.draft.secret.isEmpty ? nil : self.draft.secret) else {
                        throw ProviderUsageFailure.unavailable(app.providerUsage.errorMessage ?? "连接未保存，请重试。")
                    }
                    self.originalTraffic = app.providerUsage.sources.first { $0.id == candidate.id }
                    key = UsagePresentationSourceID.service(candidate.id)
                    if let snapshot = self.verifiedOrder, self.verifiedResourceID == candidate.resourceID, self.originalTraffic?.enabled == true {
                        _ = app.providerUsage.acceptBrowserSnapshot(snapshot, for: candidate.id)
                    }
                }
                self.sessionDrafts.removeValue(forKey: savingDraftKey)
                self.sessionDrafts.removeValue(forKey: key)
                self.selectedSourceID = key; self.draft.secret = ""
                guard app.usageAppearance.saveAppearance(display, for: key) else {
                    throw UsagePresentationError.storage
                }
                changedPlanProvider = nil
                _ = app.usageAppearance.registerSources([key])
                self.load(key, app: app); self.notice = "修改已保存。"
            } catch {
                if let provider = changedPlanProvider { _ = app.ai.setDeclaredPlan(previousPlan, provider: provider) }
                self.error = error.localizedDescription
                if self.selectedSourceID != nil, self.draft != self.original { self.notice = "请检查当前设置；已保存的连接会保留。" }
            }
        }
    }

    func trafficConfiguration(currentSources: [ProviderUsageConfiguration]? = nil) throws -> ProviderUsageConfiguration {
        guard let kind = draft.service?.trafficKind,
              let threshold = Double(draft.thresholdMB), threshold.isFinite, threshold >= 1, threshold <= 10_000_000,
              let minimum = Double(draft.minimumHours), let maximum = Double(draft.maximumHours) else { throw ProviderUsageFailure.invalidConfiguration }
        var candidate = originalTraffic ?? .init(id: newIdentifier, kind: kind, name: "", resourceID: "")
        if originalTraffic != nil, let currentSources {
            guard let current = currentSources.first(where: { $0.id == candidate.id }) else { throw ProviderUsageFailure.invalidConfiguration }
            candidate = current
        }
        candidate.kind = kind; candidate.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate.resourceID = draft.resourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate.refreshPolicy = .init(byteThreshold: UInt64((threshold * 1_000_000).rounded()), minimumInterval: minimum * 3600, maximumInterval: maximum * 3600)
        try candidate.validate(); return candidate
    }
    private func requestTransition(_ action: @escaping () -> Void) {
        guard !busy else { return }
        if hasSessionChanges {
            discardTitle = "放弃未保存的修改？"; discardDetail = "此窗口中尚未保存的连接修改会被丢弃，已保存的连接保持不变。"
            pendingAction = action; confirmingDiscard = true
        } else { action() }
    }
    private func stashDraft() {
        sessionDrafts[draftKey] = .init(value: draft, original: original, traffic: originalTraffic,
            api: originalAPI, identifier: newIdentifier, editedFields: editedDisplayFields,
            verifiedOrder: verifiedOrder, verifiedResourceID: verifiedResourceID)
        if isNew { lastNewService = draft.service }
    }
    private func restoreDraft(_ key: String) {
        guard let saved = sessionDrafts.removeValue(forKey: key) else { return }
        loadingDraft = true
        draft = saved.value; original = saved.original; originalTraffic = saved.traffic; originalAPI = saved.api
        newIdentifier = saved.identifier; editedDisplayFields = saved.editedFields
        verifiedOrder = saved.verifiedOrder; verifiedResourceID = saved.verifiedResourceID
        error = nil; notice = nil; waitingForSubscription = nil
        loadingDraft = false
    }
    private func clearSecret() { draft.secret = "" }
    private func reset() {
        loadingDraft = true
        defer { loadingDraft = false; editedDisplayFields.removeAll() }
        clearSecret(); draft = .init(); original = draft; selectedSourceID = nil
        originalTraffic = nil; originalAPI = nil; newIdentifier = UUID(); verifiedOrder = nil; verifiedResourceID = nil
        error = nil; notice = nil
        waitingForSubscription = nil
    }
    private func load(_ key: String, app: WorkbenchAppModel) {
        reset()
        loadingDraft = true
        defer { loadingDraft = false; editedDisplayFields.removeAll() }
        guard let entry = connections(app: app).first(where: { $0.id == key }) else { return }
        selectedSourceID = key; draft.service = entry.service; draft.name = entry.name
        draft.appearance = entry.appearance
        let defaultID = entry.service.aiProvider != nil ? "ai-subscription" : entry.service == .deepseek ? "api-balance" : entry.service == .iproyal ? "static-isp" : "vps-traffic"
        draft.appearance.categoryID = app.usageAppearance.categoryID(for: key, defaultID: defaultID)
        if let provider = entry.service.aiProvider { draft.declaredPlan = app.ai.configuration(for: provider).declaredPlan }
        if let source = app.providerUsage.sources.first(where: { UsagePresentationSourceID.service($0.id) == key }) {
            originalTraffic = source; draft.resourceID = source.resourceID
            draft.thresholdMB = ProviderUsageEditor.number(Double(source.refreshPolicy.byteThreshold) / 1_000_000)
            draft.minimumHours = ProviderUsageEditor.number(source.refreshPolicy.minimumInterval / 3600)
            draft.maximumHours = ProviderUsageEditor.number(source.refreshPolicy.maximumInterval / 3600)
        }
        originalAPI = app.apiBalance.sources.first { UsagePresentationSourceID.api($0.id) == key }
        original = draft
    }
}
