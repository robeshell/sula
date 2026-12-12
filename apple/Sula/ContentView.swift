import SulaKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingRun = false
    @State private var confirmingUndo = false
    @State private var showingInspector = true

    var body: some View {
        @Bindable var model = model

        Group {
            if model.root == nil {
                DropZone()
            } else {
                review
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, model.phase != .executing else { return false }
            model.open(url)
            return true
        }
        .fileImporter(isPresented: $model.isPickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.open(url) }
        }
        .toolbar { toolbar }
        .inspector(isPresented: inspectorBinding) {
            InspectorView()
                .inspectorColumnWidth(min: 280, ideal: 340, max: 460)
        }
        .confirmationDialog("整理 \(model.executableCount) 项？", isPresented: $confirmingRun) {
            Button("整理") { model.execute() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会按右侧的方案改名、移动，并写入缺少的 NFO 和图片。已有的文件不会被覆盖，整理后可以撤销。")
        }
        .confirmationDialog("撤销上一次整理？", isPresented: $confirmingUndo) {
            Button("撤销") { model.undoLastRun() }
            Button("取消", role: .cancel) {}
        } message: {
            if let journal = model.lastJournal {
                Text("\(journal.date.formatted(date: .abbreviated, time: .shortened)) 的 \(journal.entries.count) 处改动会改回原样。当时新写入的 NFO 和图片会移到废纸篓。")
            }
        }
        .alert(item: $model.notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message))
        }
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { showingInspector && model.root != nil },
            set: { showingInspector = $0 })
    }

    // MARK: - Review

    private var review: some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            if !model.hasKey {
                KeyBanner()
            }
            if model.phase == .scanning {
                ProgressView("正在读取…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.plans.isEmpty {
                ContentUnavailableView(
                    "这里没有视频", systemImage: "film",
                    description: Text("没有在这个位置找到电影或剧集文件。"))
            } else {
                List(selection: $model.selection) {
                    section("需要你确认", plans(in: .attention))
                    section("可以整理", plans(in: .ready))
                    section("已经完好", plans(in: .done))
                }
                .listStyle(.inset)
                .animation(.default, value: model.plans.map(\.status))
            }
            Divider()
            StatusBar()
        }
        .navigationTitle(model.root?.lastPathComponent ?? "Sula")
        .navigationSubtitle(model.root.map { PathUtil.parent($0.path) } ?? "")
    }

    private enum Group_ {
        case attention
        case ready
        case done
    }

    private func plans(in group: Group_) -> [UnitPlan] {
        model.plans.filter { plan in
            switch plan.status {
            case .uncertain, .unmatched, .conflict, .failed: group == .attention
            case .ready, .pending: group == .ready
            case .done: group == .done
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ plans: [UnitPlan]) -> some View {
        if !plans.isEmpty {
            Section("\(title) · \(plans.count)") {
                ForEach(plans) { plan in
                    PlanRow(plan: plan)
                        .tag(plan.id)
                }
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button("打开文件夹", systemImage: "folder") { model.isPickingFolder = true }
                .disabled(model.phase == .executing)
                .help("选择要整理的文件夹")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("撤销上一次", systemImage: "arrow.uturn.backward") { confirmingUndo = true }
                .disabled(model.lastJournal == nil || model.phase == .executing)
                .help("把上一次整理的改动改回原样")

            Button {
                confirmingRun = true
            } label: {
                if model.phase == .executing {
                    ProgressView().controlSize(.small)
                } else {
                    Text(model.executableCount > 0 ? "整理 \(model.executableCount) 项" : "整理")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.executableCount == 0 || model.phase != .review)

            Button("详情", systemImage: "sidebar.trailing") { showingInspector.toggle() }
                .disabled(model.root == nil)
                .help("显示或隐藏所选项目的详情")
        }
    }
}

private struct DropZone: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.secondary)
            Text("把文件夹拖到这里")
                .font(.title2)
            Text("先列出整理方案，你确认后才会改名和写入文件。")
                .foregroundStyle(.secondary)
            Button("选择文件夹…") { model.isPickingFolder = true }
                .controlSize(.large)
                .padding(.top, 6)
            if !model.hasKey {
                SettingsLink { Text("还没有设置 TMDB 密钥") }
                    .buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct KeyBanner: View {
    var body: some View {
        HStack {
            Image(systemName: "key.fill").foregroundStyle(.orange)
            Text("还没有设置 TMDB 密钥，暂时无法匹配片名。")
            Spacer()
            SettingsLink { Text("打开设置") }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.12))
    }
}

private struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            if model.pendingCount > 0, model.hasKey {
                ProgressView().controlSize(.small)
                Text("正在匹配，还剩 \(model.pendingCount) 项")
            } else if let summary = model.summary {
                Text(summary)
            } else {
                Text("共 \(model.plans.count) 项")
            }
            Spacer()
            if model.plans.contains(where: { if case .failed = $0.status { true } else { false } }) {
                Button("重试出错的项目") { model.retryFailed() }
                    .controlSize(.small)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .frame(height: 30)
    }
}
