import SulaKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var light = PointerLight()
    @State private var dropTargeted = false
    /// The tiles have keyboard focus, so space opens Quick Look.
    @FocusState private var gridFocused: Bool

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            TopBar()
            if model.mode == .batch {
                BatchView(isTargeted: dropTargeted, undo: { model.isConfirmingUndo = true })
            } else {
                organize
            }
        }
        .background(Backdrop(poster: model.selectedPlan?.match?.posterURL(width: 342)).ignoresSafeArea())
        .ignoresSafeArea(edges: .top)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .coordinateSpace(.named("stage"))
        .onContinuousHover(coordinateSpace: .named("stage")) { phase in
            if case .active(let point) = phase { light.location = point }
        }
        .environment(light)
        .animation(.spring(duration: 0.35), value: model.showingInspector)
        .dropDestination(for: URL.self) { urls, _ in
            if model.mode == .batch {
                model.batch.add(urls)
                return !urls.isEmpty
            }
            guard !urls.isEmpty, model.phase != .executing else { return false }
            model.openFolder(urls)
            return true
        } isTargeted: {
            dropTargeted = $0
        }
        .fileImporter(isPresented: $model.isPickingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: true) {
            result in
            if case .success(let urls) = result { model.openFolder(urls) }
        }
        .onChange(of: model.selection) {
            guard let plan = model.selectedPlan else { return }
            gridFocused = true
            FinderBridge.followSelection(model.videos(of: plan))
        }
        .confirmationDialog("整理 \(model.executableCount) 项？", isPresented: $model.isConfirmingRun) {
            Button("整理") { model.execute() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会按方案改名、移动，并写入缺少的 NFO 和图片。已有的文件不会被覆盖，整理后可以撤销。")
        }
        .sheet(isPresented: $model.isShowingCleanup) {
            CleanupView().environment(model)
        }
        .confirmationDialog("撤销上一次操作？", isPresented: $model.isConfirmingUndo) {
            Button("撤销") { model.undoLastRun() }
            Button("取消", role: .cancel) {}
        } message: {
            if let journal = model.lastJournal {
                Text("\(journal.date.formatted(date: .abbreviated, time: .shortened)) 的 \(journal.entries.count) 处改动会改回原样。当时新写入或复制出来的文件会移到废纸篓，清理掉的文件会放回原处。")
            }
        }
        .alert(item: $model.notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message))
        }
    }

    @ViewBuilder private var organize: some View {
        HStack(spacing: 0) {
            Group {
                if model.root == nil {
                    DropStage(isTargeted: dropTargeted)
                } else {
                    review
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if model.showingInspector, model.root != nil {
                InspectorView()
                    .frame(width: 348)
                    .padding(.trailing, 16)
                    .padding(.bottom, 4)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        Dock(run: { model.isConfirmingRun = true }, undo: { model.isConfirmingUndo = true }, cleanup: { model.isShowingCleanup = true })
    }

    // MARK: - Review

    @ViewBuilder private var review: some View {
        if model.phase == .scanning {
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text("正在读取…").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
            }
        } else if model.plans.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "film").font(.system(size: 44, weight: .light)).foregroundStyle(.tertiary)
                Text("这里没有视频").font(.system(size: 20, weight: .bold))
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !model.hasKey {
                        KeyNotice()
                    }
                    section("需要你确认", plans(in: .attention))
                    section("可以整理", plans(in: .ready))
                    section("已经完好", plans(in: .done))
                }
                .padding(.horizontal, 22)
                .padding(.top, 6)
                .padding(.bottom, 20)
                .animation(.spring(duration: 0.45), value: model.plans.map(\.status))
            }
            .scrollIndicators(.never)
            .focusable()
            .focusEffectDisabled()
            .focused($gridFocused)
            .onKeyPress(.space) {
                guard let plan = model.selectedPlan else { return .ignored }
                FinderBridge.toggleQuickLook(model.videos(of: plan))
                return .handled
            }
        }
    }

    private enum Tray {
        case attention
        case ready
        case done
    }

    private func plans(in tray: Tray) -> [UnitPlan] {
        model.plans.filter { plan in
            switch plan.status {
            case .uncertain, .unmatched, .conflict, .failed: tray == .attention
            case .ready, .pending: tray == .ready
            case .done: tray == .done
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ plans: [UnitPlan]) -> some View {
        if !plans.isEmpty {
            HStack(spacing: 7) {
                Text(title)
                Text("\(plans.count)").monospacedDigit().foregroundStyle(.tertiary)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 10)
            .padding(.leading, 6)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 176, maximum: 260), spacing: 14, alignment: .leading)], alignment: .leading, spacing: 16) {
                ForEach(plans) { plan in
                    FolderTile(id: plan.id)
                        .id("\(title)-\(plan.id)")
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
    }
}

// MARK: - Top bar

private struct TopBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            // Room for the window's close, minimize and zoom buttons.
            Color.clear.frame(width: 68, height: 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if model.mode == .organize, let root = model.root {
                    Text(PathUtil.parent(root.path))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .shadow(color: .black.opacity(0.5), radius: 6)

            Spacer(minLength: 12)

            ModeSwitch()

            Spacer(minLength: 12)

            Group {
                HStack(spacing: 10) {
                    Button {
                        model.isPickingFolder = true
                    } label: {
                        Label("打开", systemImage: "folder")
                    }
                    .disabled(model.phase == .executing)
                    .help("选择要整理的文件夹")

                    Button {
                        model.showingInspector.toggle()
                    } label: {
                        Label("详情", systemImage: "sidebar.trailing")
                    }
                    .disabled(model.root == nil)
                    .help("显示或隐藏所选项目的匹配结果和具体改动")
                }
                .buttonStyle(PillButtonStyle())
            }
            .opacity(model.mode == .organize ? 1 : 0)
            .allowsHitTesting(model.mode == .organize)
        }
        .padding(.horizontal, 18)
        .frame(height: 64)
    }
}

extension TopBar {
    fileprivate var title: String {
        if model.mode == .batch { return "批量改名" }
        return AppModel.title(of: model.roots)
    }
}

/// The two halves of the app: organize film and TV with TMDB, or rename any files by rule.
private struct ModeSwitch: View {
    @Environment(AppModel.self) private var model
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 2) {
            segment(.organize, "影视整理", "film.stack")
            segment(.batch, "批量改名", "character.cursor.ibeam")
        }
        .padding(3)
        .smoked(in: Capsule())
    }

    private func segment(_ mode: AppModel.Mode, _ title: String, _ symbol: String) -> some View {
        let isOn = model.mode == mode
        return Button {
            withAnimation(.spring(duration: 0.35, bounce: 0.25)) { model.mode = mode }
        } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(isOn ? AnyShapeStyle(Color.black.opacity(0.85)) : AnyShapeStyle(.primary))
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background {
                    if isOn {
                        Capsule().fill(Skin.accent).matchedGeometryEffect(id: "thumb", in: thumb)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(model.phase == .executing || model.batch.isRunning)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Empty state

/// Shown before a folder is picked: a glass lens over a glow that swells when a folder is dragged in.
private struct DropStage: View {
    @Environment(AppModel.self) private var model
    var isTargeted: Bool
    @State private var breathing = false

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(Skin.accent)
                    .frame(width: 150, height: 150)
                    .blur(radius: isTargeted ? 46 : 34)
                    .opacity(isTargeted ? 0.95 : (breathing ? 0.60 : 0.38))
                    .scaleEffect(isTargeted ? 1.35 : (breathing ? 1.08 : 0.94))
                Image(systemName: isTargeted ? "arrow.down" : "film.stack")
                    .font(.system(size: 42, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 124, height: 124)
                    .smoked(in: Circle())
            }
            .animation(.spring(duration: 0.45, bounce: 0.3), value: isTargeted)
            .padding(.bottom, 6)

            Text(isTargeted ? "松手开始" : "把文件夹拖到这里")
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .contentTransition(.opacity)

            Button {
                model.isPickingFolder = true
            } label: {
                Text("选择文件夹…").font(.system(size: 14, weight: .semibold)).padding(.horizontal, 8)
            }
            .buttonStyle(PillButtonStyle(prominent: true, height: 42))
            .shadow(color: Skin.copper.opacity(0.6), radius: 18, x: 0, y: 6)
            .padding(.top, 8)

            if !model.recentFolders.isEmpty, !isTargeted {
                RecentFolders()
                    .padding(.top, 10)
                    .transition(.opacity)
            }

            if !model.hasKey {
                SettingsLink {
                    Label("还没有设置 TMDB 密钥", systemImage: "key.fill")
                }
                .buttonStyle(PillButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) { breathing = true }
        }
    }
}

/// The last few folders, one click from being read again.
private struct RecentFolders: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 7) {
            Text("最近打开")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Skin.faint)
            ForEach(model.recentFolders.prefix(4), id: \.self) { urls in
                RecentLink(urls: urls)
            }
        }
    }
}

/// A folder name as plain text that brightens under the pointer.
private struct RecentLink: View {
    @Environment(AppModel.self) private var model
    let urls: [URL]
    @State private var hovering = false

    var body: some View {
        Button {
            model.openFolder(urls)
        } label: {
            Text(AppModel.title(of: urls))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Color.white : Skin.soft)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 300)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(urls.map(\.path).joined(separator: "\n"))
    }
}

private struct KeyNotice: View {
    var body: some View {
        HStack(spacing: 10) {
            Jewel(color: Skin.amber, pulsing: true)
            Text("还没有设置 TMDB 密钥，暂时无法匹配片名。")
                .font(.system(size: 13, weight: .medium))
            Spacer()
            SettingsLink { Text("打开设置") }
                .buttonStyle(ChipButtonStyle(tint: Skin.amber))
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .litSurface(cornerRadius: 23, tint: Skin.amber, isSelected: true)
    }
}

// MARK: - Bottom dock

/// Status on the left, the two actions that change the disk on the right.
private struct Dock: View {
    @Environment(AppModel.self) private var model
    var run: () -> Void
    var undo: () -> Void
    var cleanup: () -> Void

    var body: some View {
        Group {
            HStack(spacing: 12) {
                HStack(spacing: 9) {
                    Jewel(color: lampColor, pulsing: busy)
                    Text(message)
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 16)
                .frame(height: 40)
                .smoked(in: Capsule())
                .animation(.default, value: message)

                if model.plans.contains(where: { if case .failed = $0.status { true } else { false } }) {
                    Button("重试出错的项目") { model.retryFailed() }
                        .buttonStyle(PillButtonStyle())
                }

                Spacer(minLength: 0)

                if !model.leftovers.isEmpty {
                    Button(action: cleanup) {
                        Label("残留 \(model.leftovers.count)", systemImage: "trash")
                    }
                    .buttonStyle(PillButtonStyle())
                    .disabled(model.phase != .review)
                }

                Button(action: undo) {
                    Label("撤销上一次", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(PillButtonStyle())
                .disabled(!model.canUndo)
                .help("把上一次整理的改动改回原样")

                SlideToConfirm(
                    title: model.executableCount > 0 ? "滑动整理 \(model.executableCount) 项" : "没有可整理的项目",
                    isEnabled: model.canRun, isBusy: model.phase == .executing,
                    action: { model.execute() }, fallback: run)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private var busy: Bool {
        model.phase == .scanning || model.phase == .executing || (model.pendingCount > 0 && model.hasKey)
    }

    private var lampColor: Color {
        busy ? Skin.amber : (model.root == nil ? Skin.idle : Skin.green)
    }

    private var message: String {
        if model.phase == .scanning { return "正在读取…" }
        if model.phase == .executing { return "正在整理…" }
        if model.pendingCount > 0, model.hasKey { return "正在匹配，还剩 \(model.pendingCount) 项" }
        if let summary = model.summary { return summary }
        if model.root == nil { return "就绪" }
        return "共 \(model.plans.count) 项"
    }
}
