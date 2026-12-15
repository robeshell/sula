import SulaKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var status: Status = .idle
    @State private var word = ""
    @State private var wordIsJunk = true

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
                Picker("拿不准时问", selection: $model.agent) {
                    Text("不问").tag(CommandAdvisor.Agent?.none)
                    ForEach(CommandAdvisor.Agent.allCases, id: \.self) { agent in
                        Text(agent.displayName).tag(CommandAdvisor.Agent?.some(agent))
                    }
                }
            } footer: {
                if model.agentIsInstalled {
                    Text("AI 只看文件名、只给建议，改名仍然要你确认。").foregroundStyle(.secondary)
                } else {
                    Label("这台 Mac 上没有找到它，不会去问", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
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
        .onAppear { key = model.savedKey }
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

    @ViewBuilder private var statusView: some View {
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
