import SulaKit
import SwiftUI

/// Details of the selected unit on a floating glass panel: which title it matched, and
/// every change the plan would make.
struct InspectorView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var searching = false
    /// False for a moment after the selection changes, so the change cards fan out of the folder.
    @State private var fanned = true

    var body: some View {
        Group {
            if let plan = model.selectedPlan {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        hero(plan)
                        matchSection(plan)
                        sourcesSection(plan)
                        changesSection(plan)
                        notesSection(plan)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
                .onChange(of: plan.id, initial: true) {
                    query = plan.unit.query.title
                    fanned = false
                    withAnimation(.spring(duration: 0.5, bounce: 0.3)) { fanned = true }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "hand.tap").font(.system(size: 34, weight: .light)).foregroundStyle(Skin.faint)
                    Text("没有选中项目").font(.system(size: 16, weight: .bold))
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .panel(cornerRadius: 24)
    }

    // MARK: - Hero

    private func hero(_ plan: UnitPlan) -> some View {
        let color = Skin.color(for: plan.status, result: model.results[plan.id])
        return HStack(alignment: .top, spacing: 16) {
            ZStack {
                // The poster's own colours, spilled behind it.
                PosterTile(url: plan.match?.posterURL(width: 342), kind: plan.unit.kind, width: 96)
                    .blur(radius: 22)
                    .opacity(0.7)
                PosterTile(url: plan.match?.posterURL(width: 342), kind: plan.unit.kind, width: 96)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Jewel(color: color, size: 9)
                    Text(Skin.label(for: plan.status, result: model.results[plan.id]))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(color)
                }
                if let match = plan.match {
                    Text(match.title)
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .lineLimit(3)
                        .textSelection(.enabled)
                    if !match.originalTitle.isEmpty, match.originalTitle != match.title {
                        Text(match.originalTitle).font(.system(size: 12.5)).foregroundStyle(Skin.soft).lineLimit(2)
                    }
                    HStack(spacing: 6) {
                        if let year = match.year { tag(String(year)) }
                        tag("TMDB \(match.id)")
                    }
                    .padding(.top, 2)
                } else {
                    Text(plan.status == .pending ? "还没有匹配" : "没有匹配到片名")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                    Text(PathUtil.name(plan.unit.path))
                        .font(.system(size: 12))
                        .foregroundStyle(Skin.soft)
                        .lineLimit(4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(Skin.soft)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(.white.opacity(0.10)))
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Skin.soft)
    }

    // MARK: - Match

    @ViewBuilder private func matchSection(_ plan: UnitPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.advising.contains(plan.id) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("agent 正在看…").font(.system(size: 12)).foregroundStyle(Skin.soft)
                }
            } else if let advice = plan.advice, !advice.reason.isEmpty {
                // What the agent said. It only suggests: the button below is still the user's.
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: advice.isError ? "exclamationmark.bubble" : "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(advice.isError ? Skin.faint : Skin.amber)
                    Text(advice.reason)
                        .font(.system(size: 12))
                        .foregroundStyle(advice.isError ? Skin.faint : Skin.soft)
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.07)))
            }
            if plan.status == .uncertain, let match = plan.match {
                Button {
                    model.choose(match, for: plan.id)
                } label: {
                    Label(plan.mergedFrom.isEmpty ? "就是这一部" : "确认合并", systemImage: "checkmark")
                }
                .buttonStyle(ChipButtonStyle(tint: Skin.amber))
            }

            let others = plan.candidates.filter { $0.id != plan.match?.id || $0.kind != plan.match?.kind }
            if !others.isEmpty {
                heading("其他候选")
                VStack(spacing: 6) {
                    ForEach(others, id: \.self) { candidate in
                        Button {
                            model.choose(candidate, for: plan.id)
                        } label: {
                            HStack(spacing: 10) {
                                PosterTile(url: candidate.posterURL(width: 92), kind: candidate.kind, width: 26)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(candidate.year.map { "\(candidate.title) (\($0))" } ?? candidate.title)
                                        .font(.system(size: 12.5, weight: .semibold))
                                    if !candidate.originalTitle.isEmpty, candidate.originalTitle != candidate.title {
                                        Text(candidate.originalTitle).font(.system(size: 11)).foregroundStyle(Skin.soft)
                                    }
                                }
                                Spacer(minLength: 0)
                                if candidate.kind != plan.unit.kind { tag(candidate.kind == .show ? "剧集" : "电影") }
                                Image(systemName: "arrow.left.arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Skin.faint)
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.07)))
                            .contentShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .help("换成这一部")
                    }
                }
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(Skin.faint)
                    TextField("搜索片名", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .onSubmit { search(plan) }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .well(cornerRadius: 15)

                if searching {
                    ProgressView().controlSize(.small)
                } else {
                    Button("搜索") { search(plan) }
                        .buttonStyle(ChipButtonStyle())
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || !model.hasKey)
                }
            }
        }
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

    // MARK: - Merged folders

    /// The folders a merged show gathers, and the way back to one plan each.
    @ViewBuilder private func sourcesSection(_ plan: UnitPlan) -> some View {
        if !plan.mergedFrom.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    heading("合并的文件夹 · \(plan.mergedFrom.count)")
                    Spacer()
                    if model.results[plan.id] == nil {
                        Button("拆开") { model.split(plan.id) }
                            .buttonStyle(ChipButtonStyle())
                            .disabled(model.phase != .review)
                            .help("不合并，按原来的文件夹分别整理")
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(plan.mergedFrom, id: \.id) { part in
                        HStack(spacing: 8) {
                            Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(Skin.faint)
                            Text(model.display(part.unit.node.path))
                                .font(.system(size: 12))
                                .foregroundStyle(Skin.soft)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text("\(part.unit.videos.count) 集")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(Skin.faint)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Changes

    @ViewBuilder private func changesSection(_ plan: UnitPlan) -> some View {
        if !plan.operations.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                heading("会做的改动 · \(plan.operations.count)")
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(plan.operations.enumerated()), id: \.offset) { index, operation in
                        // Each change is a card; they start stacked and crooked, then settle into a list.
                        OperationRow(operation: operation)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.075)))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 1))
                            .rotationEffect(.degrees(fanned ? 0 : (index.isMultiple(of: 2) ? -7 : 7)))
                            .offset(y: fanned ? 0 : -CGFloat(min(index, 6)) * 44)
                            .opacity(fanned || index < 3 ? 1 : 0)
                            .zIndex(Double(-index))
                    }
                }
            }
        }
    }

    @ViewBuilder private func notesSection(_ plan: UnitPlan) -> some View {
        let result = model.results[plan.id]
        let lines = plan.notes + (result?.warnings ?? []) + (result?.error.map { [$0] } ?? [])
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                heading("说明")
                ForEach(lines, id: \.self) { line in
                    Label(line, systemImage: "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(Skin.soft)
                }
            }
        }
    }
}

private struct OperationRow: View {
    @Environment(AppModel.self) private var model
    let operation: SulaKit.Operation

    var body: some View {
        let (symbol, color, verb, lines) = content
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color.opacity(0.18)))
            VStack(alignment: .leading, spacing: 2) {
                Text(verb)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Skin.faint)
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    let isOld = index == 0 && lines.count > 1
                    Text(line)
                        .font(.system(size: 12))
                        .foregroundStyle(isOld ? Skin.faint : Color.white)
                        .strikethrough(isOld)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var content: (String, Color, String, [String]) {
        switch operation {
        case .createDirectory(let path):
            return ("folder.badge.plus", Skin.sky, "新建文件夹", [model.display(path)])
        case .move(let from, let to):
            // Same folder: show just the two names.
            if PathUtil.parent(from) == PathUtil.parent(to) {
                return ("pencil", Skin.copper, "改名", [PathUtil.name(from), PathUtil.name(to)])
            }
            return ("arrow.turn.down.right", Skin.copper, "移动", [model.display(from), model.display(to)])
        case .copy(let from, let to):
            return ("doc.on.doc", Skin.sky, "复制", [model.display(from), model.display(to)])
        case .trash(let path):
            return ("trash", Skin.red, "移到废纸篓", [model.display(path)])
        case .writeText(let path, _):
            return ("doc.text", Skin.green, "写入 NFO", [model.display(path)])
        case .download(_, let path):
            return ("photo", Skin.rust, "下载图片", [model.display(path)])
        case .removeEmptyDirectory(let path):
            return ("folder.badge.minus", Skin.amber, "移除空文件夹", [model.display(path)])
        }
    }
}
