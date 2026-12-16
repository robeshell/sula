import SulaKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var status: Status = .idle
    @State private var word = ""
    @State private var wordIsJunk = true
    @State private var aiOn = false
    @State private var aiPreset = AIPreset.custom
    @State private var aiEndpoint = ""
    @State private var aiModel = ""
    @State private var aiKey = ""
    @State private var aiStatus: Status = .idle

    /// Services that speak the OpenAI chat API, to fill the address in for the user.
    private enum AIPreset: CaseIterable {
        case deepseek
        case qwen
        case openai
        case ollama
        case custom

        var title: String {
            switch self {
            case .deepseek: "DeepSeek"
            case .qwen: "通义千问"
            case .openai: "OpenAI"
            case .ollama: "Ollama（本机）"
            case .custom: "自己填"
            }
        }

        var endpoint: String {
            switch self {
            case .deepseek: "https://api.deepseek.com"
            case .qwen: "https://dashscope.aliyuncs.com/compatible-mode/v1"
            case .openai: "https://api.openai.com/v1"
            case .ollama: "http://localhost:11434/v1"
            case .custom: ""
            }
        }

        /// A model to start from where the service has a lasting name for one; else the user's to fill in.
        var model: String {
            switch self {
            case .deepseek: "deepseek-chat"
            case .qwen: "qwen-plus"
            default: ""
            }
        }
    }

    private enum Status: Equatable {
        case idle
        case testing
        case saved
        case failed(String)
    }

    var body: some View {
        @Bindable var model = model
        return Form {
            Section {
                SecureField("TMDB 密钥", text: $key, prompt: Text("API 密钥或读访问令牌"))
                    .onSubmit(save)
                HStack {
                    statusView
                    Spacer()
                    Button("保存", action: save)
                        .disabled(status == .testing)
                        .keyboardShortcut(.defaultAction)
                }
            } footer: {
                Text("密钥保存在系统钥匙串里。可以在 themoviedb.org 的账户设置 → API 中申请。")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("拿不准时问 AI", isOn: $aiOn)
                if aiOn {
                    Picker("服务", selection: $aiPreset) {
                        ForEach(AIPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .onChange(of: aiPreset) { _, preset in
                        guard preset != .custom else { return }
                        aiEndpoint = preset.endpoint
                        aiModel = preset.model
                    }
                    TextField("接口地址", text: $aiEndpoint, prompt: Text("https://…/v1"))
                    TextField("模型", text: $aiModel, prompt: Text("模型名"))
                    SecureField("密钥", text: $aiKey, prompt: Text(aiPreset == .ollama ? "本机服务可以不填" : "API 密钥"))
                }
                HStack {
                    aiStatusView
                    Spacer()
                    Button("保存", action: saveAI).disabled(aiStatus == .testing)
                }
            } header: {
                Text("AI 建议")
            } footer: {
                Text("用的是 OpenAI 兼容接口，账号和密钥是你自己的，密钥保存在系统钥匙串里。只把文件夹名、文件名和 TMDB 的候选片名发给这个服务；它只给建议，改名仍然要你确认。")
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(model.rules.junkWords, id: \.self) { rule($0, "算残留") }
                ForEach(model.rules.keepWords, id: \.self) { rule($0, "留着") }
                HStack {
                    TextField("名字里带", text: $word, prompt: Text("网址或站名")).onSubmit(addWord)
                    Picker("", selection: $wordIsJunk) {
                        Text("算残留").tag(true)
                        Text("留着").tag(false)
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button("添加", action: addWord).disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("记住的规则")
            } footer: {
                Text("在卡片上点右键选「这不是影片」，或在残留列表里点「留着」时记下的。文件名里带这些字的，以后都照此处理，改了马上生效。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            key = model.savedKey
            aiOn = model.aiEnabled
            aiEndpoint = model.aiEndpoint
            aiModel = model.aiModel
            aiKey = model.aiEnabled ? model.loadAIKey() : ""
            aiPreset = AIPreset.allCases.first { $0 != .custom && $0.endpoint == aiEndpoint } ?? .custom
        }
    }

    private func rule(_ word: String, _ effect: String) -> some View {
        HStack {
            Text(word)
            Spacer()
            Text(effect).foregroundStyle(.secondary)
            Button("删除", systemImage: "minus.circle") {
                model.forget(word)
                model.rulesChanged()
            }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
    }

    private func addWord() {
        model.remember(word, junk: wordIsJunk)
        model.rulesChanged()
        word = ""
    }

    @ViewBuilder private var statusView: some View { view(for: status) }
    @ViewBuilder private var aiStatusView: some View { view(for: aiStatus) }

    /// Off: saved as it is. On: the service is asked one short question first, so a wrong
    /// address, key or model shows here and not on every card.
    private func saveAI() {
        let service = AIService(endpoint: aiEndpoint, model: aiModel, key: aiKey)
        guard aiOn else {
            aiStatus = model.saveAI(enabled: false, service: service) ? .saved : .failed("无法写入钥匙串")
            return
        }
        guard service.url != nil else {
            aiStatus = .failed("接口地址要以 http:// 或 https:// 开头，模型名不能空")
            return
        }
        aiStatus = .testing
        Task {
            if let problem = await model.test(ai: service) {
                aiStatus = .failed(problem)
            } else {
                aiStatus = model.saveAI(enabled: true, service: service) ? .saved : .failed("无法写入钥匙串")
            }
        }
    }

    @ViewBuilder private func view(for status: Status) -> some View {
        switch status {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView().controlSize(.small)
            Text("正在验证…").foregroundStyle(.secondary)
        case .saved:
            Label("已保存", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    private func save() {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            status = model.saveKey("") ? .saved : .failed("无法写入钥匙串")
            return
        }
        status = .testing
        Task {
            if let problem = await model.test(key: value) {
                status = .failed(problem)
            } else {
                status = model.saveKey(value) ? .saved : .failed("无法写入钥匙串")
            }
        }
    }
}
