import SulaKit
import SwiftUI

/// Details of the selected unit: which title it matched, and every change the plan would make.
struct InspectorView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var searching = false

    private var plan: UnitPlan? {
        model.plans.first { $0.id == model.selection }
    }

    var body: some View {
        if let plan {
            Form {
                matchSection(plan)
                changesSection(plan)
                notesSection(plan)
            }
            .formStyle(.grouped)
            .onChange(of: plan.id, initial: true) { query = plan.unit.query.title }
        } else {
            ContentUnavailableView("没有选中项目", systemImage: "sidebar.trailing", description: Text("选中一行查看匹配结果和具体改动。"))
        }
    }

    // MARK: - Match

    @ViewBuilder private func matchSection(_ plan: UnitPlan) -> some View {
        Section("匹配") {
            if let match = plan.match {
                LabeledContent("片名", value: title(match))
                if !match.originalTitle.isEmpty, match.originalTitle != match.title {
                    LabeledContent("原名", value: match.originalTitle)
                }
                LabeledContent("TMDB", value: String(match.id))
            } else {
                Text(plan.status == .pending ? "还没有匹配" : "没有匹配到片名")
                    .foregroundStyle(.secondary)
            }

            if plan.status == .uncertain, let match = plan.match {
                Button("就是这一部") { model.choose(match, for: plan.id) }
            }

            let others = plan.candidates.filter { $0.id != plan.match?.id }
            if !others.isEmpty {
                Menu("换成其他候选") {
                    ForEach(others) { candidate in
                        Button(title(candidate) + (candidate.originalTitle.isEmpty ? "" : " — \(candidate.originalTitle)")) {
                            model.choose(candidate, for: plan.id)
                        }
                    }
                }
            }

            HStack {
                TextField("搜索片名", text: $query)
                    .labelsHidden()
                    .onSubmit { search(plan) }
                if searching {
                    ProgressView().controlSize(.small)
                } else {
                    Button("搜索") { search(plan) }
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || !model.hasKey)
                }
            }
        }
    }

    private func title(_ candidate: Candidate) -> String {
        candidate.year.map { "\(candidate.title) (\($0))" } ?? candidate.title
    }

    private func search(_ plan: UnitPlan) {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !searching else { return }
        searching = true
        Task {
            await model.search(text, for: plan.id)
            searching = false
        }
    }

    // MARK: - Changes

    @ViewBuilder private func changesSection(_ plan: UnitPlan) -> some View {
        if !plan.operations.isEmpty {
            Section("会做的改动 · \(plan.operations.count)") {
                ForEach(Array(plan.operations.enumerated()), id: \.offset) { _, operation in
                    OperationRow(operation: operation)
                }
            }
        }
    }

    @ViewBuilder private func notesSection(_ plan: UnitPlan) -> some View {
        let result = model.results[plan.id]
        let lines = plan.notes + (result?.warnings ?? []) + (result?.error.map { [$0] } ?? [])
        if !lines.isEmpty {
            Section("说明") {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct OperationRow: View {
    @Environment(AppModel.self) private var model
    let operation: SulaKit.Operation

    var body: some View {
        let (symbol, verb, lines) = content
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verb)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    Text(line)
                        .font(.callout)
                        .foregroundStyle(index == 0 && lines.count > 1 ? .secondary : .primary)
                        .textSelection(.enabled)
                }
            }
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
        }
    }

    private var content: (String, String, [String]) {
        switch operation {
        case .createDirectory(let path):
            return ("folder.badge.plus", "新建文件夹", [model.display(path)])
        case .move(let from, let to):
            // Same folder: show just the two names.
            if PathUtil.parent(from) == PathUtil.parent(to) {
                return ("pencil", "改名", [PathUtil.name(from), PathUtil.name(to)])
            }
            return ("arrow.right.doc.on.clipboard", "移动", [model.display(from), model.display(to)])
        case .writeText(let path, _):
            return ("doc.badge.plus", "写入 NFO", [model.display(path)])
        case .download(_, let path):
            return ("photo.badge.plus", "下载图片", [model.display(path)])
        case .removeEmptyDirectory(let path):
            return ("folder.badge.minus", "移除空文件夹", [model.display(path)])
        }
    }
}
