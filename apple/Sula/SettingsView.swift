import SulaKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var status: Status = .idle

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
                    Text("agent 只看文件名、只给建议，改名仍然要你确认。").foregroundStyle(.secondary)
                } else {
                    Label("这台 Mac 上没有找到它，不会去问", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { key = model.savedKey }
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
