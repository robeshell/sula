import SulaKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var light = PointerLight()
    @State private var dropTargeted = false
    /// The tiles have keyboard focus, so space opens Quick Look.
    @FocusState private var gridFocused: Bool
    @State private var confirmingSuggested = false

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
            model.openFolder(urls, adding: true)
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
            Text(
                "会按方案改名、移动，并写入缺少的 NFO 和图片。已有的文件不会被覆盖，整理后可以撤销。"
                    + (model.leftoversWithRun.isEmpty ? "" : "勾了一起清理的 \(model.leftoversWithRun.count) 个残留会移到废纸篓。"))
        }
        .sheet(isPresented: $model.isShowingCleanup) {
            CleanupView().environment(model)
        }
        .confirmationDialog("撤销上一次操作？", isPresented: $model.isConfirmingUndo) {
            Button("撤销") { model.undoLastRun() }
            Button("取消", role: .cancel) {}
        } message: {
            if let journal = model.lastJournal {
                Text("\(Self.when(journal.date))在「\(PathUtil.name(journal.root))」做的 \(journal.entries.count) 处改动会改回原样。当时新写入或复制出来的文件会移到废纸篓，清理掉的文件会放回原处。")
            }
        }
        .alert(item: $model.notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message))
        }
    }

    /// `12月15日 16:12`, in Chinese whatever the system's language.
    private static func when(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: "zh_CN")))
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
                    if model.plans.count > 12 { filterField }
                    section("需要你确认", plans(in: .attention), confirmAll: true)
                    section(model.hasKey ? "正在匹配" : "等待匹配", plans(in: .waiting))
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
        case waiting
        case ready
        case done
    }

    private func plans(in tray: Tray) -> [UnitPlan] {
        let wanted = model.filter.trimmingCharacters(in: .whitespaces)
        return model.plans.filter { plan in
            if !wanted.isEmpty {
                let names = [PathUtil.name(plan.unit.path), plan.match?.title ?? "", plan.match?.originalTitle ?? ""]
                guard names.contains(where: { $0.localizedCaseInsensitiveContains(wanted) }) else { return false }
            }
            switch plan.status {
            case .uncertain, .unmatched, .conflict, .failed: return tray == .attention
            case .pending: return tray == .waiting
            case .ready: return tray == .ready
            case .done: return tray == .done
            }
        }
    }

    private var filterField: some View {
        @Bindable var model = model
        return HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11, weight: .semibold)).foregroundStyle(Skin.faint)
            TextField("筛选片名或文件夹名", text: $model.filter)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
            if !model.filter.isEmpty {
                Button("清除", systemImage: "xmark.circle.fill") { model.filter = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(Skin.faint)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 260, height: 30)
        .well(cornerRadius: 15)
        .padding(.top, 6)
        .padding(.leading, 4)
    }

    @ViewBuilder private func section(_ title: String, _ plans: [UnitPlan], confirmAll: Bool = false) -> some View {
        if !plans.isEmpty {
            HStack(spacing: 7) {
                Text(title)
                Text("\(plans.count)").monospacedDigit().foregroundStyle(.tertiary)
                if confirmAll, model.suggestedByAI.count > 1 {
                    Button("确认 AI 建议的 \(model.suggestedByAI.count) 项") { confirmingSuggested = true }
                        .buttonStyle(ChipButtonStyle(tint: Skin.amber))
                        .padding(.leading, 8)
                        .confirmationDialog("确认 AI 建议的 \(model.suggestedByAI.count) 项？", isPresented: $confirmingSuggested) {
                            Button("全部确认") { model.confirmSuggested() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("这些卡片的片名是 AI 根据文件名认出来的。确认后它们会被勾选，滑动整理前仍然可以逐个查看或取消。合并文件夹的卡片不在其中。")
                        }
                }
                if confirmAll, !model.unasked.isEmpty {
                    Button("问 AI 剩下的 \(model.unasked.count) 项") { model.askAI() }
                        .buttonStyle(ChipButtonStyle())
                        .padding(.leading, 8)
                        .help("AI 自己只问前 \(AppModel.autoAdviceLimit) 项，其余的等你说了再问")
                }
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

            if model.mode == .organize, model.root != nil {
                Button {
                    model.close()
                } label: {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Skin.soft)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .disabled(model.phase == .executing)
                .help("回到首页")
                .accessibilityLabel("回到首页")
            }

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

                if let shelf = model.shelf, model.phase != .executing {
                    Button {
                        NSWorkspace.shared.open(shelf)
                    } label: {
                        Label("回收站", systemImage: "archivebox")
                    }
                    .buttonStyle(PillButtonStyle())
                    .help("这个盘没有废纸篓，清理和撤销掉的文件放在盘上的「\(Executor.shelfName)」里。点开在访达里查看")
                }

                if model.phase == .executing {
                    Button(model.isStoppingRun ? "正在停下…" : "停下") { model.stopRun() }
                        .buttonStyle(PillButtonStyle())
                        .disabled(model.isStoppingRun)
                        .help("做完手上这一项就停。已经整理的保留，可以撤销")
                } else {
                    Button(action: undo) {
                        Label("撤销上一次", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(PillButtonStyle())
                    .disabled(!model.canUndo)
                    .help("把上一次整理的改动改回原样")
                }

                SlideToConfirm(
                    title: model.runTitle,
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
        if model.phase == .executing {
            guard let progress = model.runProgress else { return "正在整理…" }
            return "正在整理，第 \(min(progress.done + 1, progress.total)) 项，共 \(progress.total) 项"
        }
        if model.pendingCount > 0, model.hasKey { return "正在匹配，还剩 \(model.pendingCount) 项" }
        if let summary = model.summary { return summary }
        if model.root == nil { return "就绪" }
        let waiting = model.plans.filter { [.uncertain, .unmatched].contains($0.status) }.count
        let ready = model.plans.filter { $0.status == .ready }.count
        let parts = [waiting > 0 ? "\(waiting) 项等你确认" : nil, ready > 0 ? "\(ready) 项可以整理" : nil].compactMap { $0 }
        return (["共 \(model.plans.count) 项"] + parts).joined(separator: "，")
    }
}
