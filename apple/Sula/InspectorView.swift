import SulaKit
import SwiftUI

/// Details of the selected unit on a floating glass panel: which title it matched, and
/// every change the plan would make.
struct InspectorView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var searching = false
    /// Why the last search shows nothing new.
    @State private var searchNote: String?
    /// False for a moment after the selection changes, so the change cards fan out of the folder.
    @State private var fanned = true
    @State private var overviewOpen = false
    @State private var notFilm: URL?
    @State private var keeping: Leftover?

    var body: some View {
        Group {
            if let plan = model.selectedPlan {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        hero(plan)
                        confirmSection(plan)
                        overviewSection(plan)
                        matchSection(plan)
                        sourcesSection(plan)
                        changesSection(plan)
                        leftoversSection(plan)
                        notesSection(plan)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
                .task(id: "\(plan.id) \(plan.status == .done)") { await model.loadLocalInfo(for: plan) }
                .onChange(of: plan.id, initial: true) {
                    query = plan.unit.query.title
                    searchNote = nil
                    overviewOpen = false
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
        .confirmationDialog(
            "把「\(notFilm?.lastPathComponent ?? "")」算作残留？", isPresented: Binding(get: { notFilm != nil }, set: { if !$0 { notFilm = nil } }),
            presenting: notFilm
        ) { file in
            if let word = Rules.suggestion(for: file.lastPathComponent) {
                Button("以后名字里带「\(word)」的都算残留") { model.markNotFilm(file, remembering: word) }
            }
            Button("只这一个") { model.markNotFilm(file) }
            Button("取消", role: .cancel) {}
        } message: { file in
            Text(
                "它不会再被当成影片，会列在残留里。文件不会被动。"
                    + (Rules.suggestion(for: file.lastPathComponent) == nil ? "" : "记住的规则可以在设置里删掉。"))
        }
        .confirmationDialog(
            "留着「\(keeping.map { PathUtil.name($0.path) } ?? "")」？", isPresented: Binding(get: { keeping != nil }, set: { if !$0 { keeping = nil } }),
            presenting: keeping
        ) { item in
            if let word = Rules.suggestion(for: PathUtil.name(item.path)) {
                Button("以后名字里带「\(word)」的都留着") { model.keep(item, remembering: word) }
            }
            Button("只这一个") { model.keep(item) }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("它不会再列在残留里。" + (Rules.suggestion(for: PathUtil.name(item.path)) == nil ? "" : "记住的规则可以在设置里删掉。"))
        }
    }

    // MARK: - Confirm

    /// The one decision a card asks for, right under its title: what the AI said, and the button.
    @ViewBuilder private func confirmSection(_ plan: UnitPlan) -> some View {
        let advising = model.advising.contains(plan.id)
        let advice = plan.advice.flatMap { $0.reason.isEmpty ? nil : $0 }
        let asks = plan.status == .uncertain && plan.match != nil
        if advising || advice != nil || asks {
            VStack(alignment: .leading, spacing: 10) {
                if advising {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("AI 正在看…").font(.system(size: 12)).foregroundStyle(Skin.soft)
                    }
                } else if let advice {
                    // What the AI said. It only suggests: the button below is still the user's.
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
                if asks, let match = plan.match {
                    Button {
                        model.choose(match, for: plan.id)
                    } label: {
                        Label(plan.mergedFrom.isEmpty ? "就是这一部" : "确认合并", systemImage: "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PillButtonStyle(prominent: true, height: 36))
                }
            }
        }
    }

    // MARK: - Leftovers

    /// The download leftovers in this folder, cleaned in the same run when ticked.
    @ViewBuilder private func leftoversSection(_ plan: UnitPlan) -> some View {
        let items = model.leftovers(of: plan)
        if !items.isEmpty {
            let paths = Set(items.map(\.path))
            let all = Binding(
                get: { paths.isSubset(of: model.leftoverChecked) },
                set: { if $0 { model.leftoverChecked.formUnion(paths) } else { model.leftoverChecked.subtract(paths) } })
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    heading("这个文件夹里的残留 · \(items.count)")
                    Spacer()
                    if plan.status != .done {
                        Toggle("整理时一起清理", isOn: all).toggleStyle(TickStyle()).font(.system(size: 11.5))
                    }
                }
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        HStack(spacing: 8) {
                            Text(PathUtil.name(item.path))
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 6)
                            Text(leftoverLabel(item.kind)).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Skin.faint)
                            Button("留着") { keeping = item }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Skin.soft)
                                .help("这个不是残留，不再列出")
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.07)))
                Text("移到废纸篓，可以撤销。没有勾的不会动。")
                    .font(.system(size: 11))
                    .foregroundStyle(Skin.faint)
            }
        }
    }

    private func leftoverLabel(_ kind: Leftover.Kind) -> String {
        switch kind {
        case .torrent: "种子"
        case .link: "网址"
        case .advert: "广告"
        case .sample: "样片"
        case .marked: "你标的"
        }
    }

    // MARK: - Hero

    private func hero(_ plan: UnitPlan) -> some View {
        let color = Skin.color(for: plan.status, result: model.results[plan.id])
        let local = localInfo(plan)
        let poster = plan.match?.posterURL(width: 342) ?? local?.poster.map { URL(fileURLWithPath: $0) }
        return HStack(alignment: .top, spacing: 16) {
            ZStack {
                // The poster's own colours, spilled behind it.
                PosterTile(url: poster, kind: plan.unit.kind, width: 96)
                    .blur(radius: 22)
                    .opacity(0.7)
                PosterTile(url: poster, kind: plan.unit.kind, width: 96)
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
                        if let rating = local?.rating, rating > 0 { tag(String(format: "★ %.1f", rating)) }
                    }
                    .padding(.top, 2)
                    count(plan)
                } else if let local, !local.title.isEmpty {
                    Text(local.title)
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .lineLimit(3)
                        .textSelection(.enabled)
                    if !local.originalTitle.isEmpty, local.originalTitle != local.title {
                        Text(local.originalTitle).font(.system(size: 12.5)).foregroundStyle(Skin.soft).lineLimit(2)
                    }
                    HStack(spacing: 6) {
                        if let year = local.year { tag(String(year)) }
                        if let id = local.tmdbID { tag("TMDB \(id)") }
                        if let rating = local.rating, rating > 0 { tag(String(format: "★ %.1f", rating)) }
                    }
                    .padding(.top, 2)
                    count(plan)
                    Text("已经整理好，信息来自文件夹里的 NFO")
                        .font(.system(size: 11))
                        .foregroundStyle(Skin.faint)
                } else if plan.status == .done, !plan.unit.query.title.isEmpty {
                    // Read as organized already, so it was never looked up: name it from the folder.
                    Text(plan.unit.query.title)
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .lineLimit(3)
                        .textSelection(.enabled)
                    Text("已经整理好，没有再去 TMDB 查")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Skin.soft)
                    if let year = plan.unit.query.year {
                        HStack(spacing: 6) { tag(String(year)) }.padding(.top, 2)
                    }
                    count(plan)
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

    /// The folder's own NFO and poster, when they are about the title the plan matched
    /// (or nothing was looked up).
    private func localInfo(_ plan: UnitPlan) -> LocalInfo? {
        guard let info = model.localInfo[plan.id] else { return nil }
        guard let match = plan.match, let id = info.tmdbID else { return info }
        return id == match.id ? info : nil
    }

    /// `3 季 · 36 集 · 3 个特别篇`, counted from the show's files.
    @ViewBuilder private func count(_ plan: UnitPlan) -> some View {
        if plan.unit.kind == .show, let text = ShowCount(plan.unit.videos).text {
            Text(text).font(.system(size: 12).monospacedDigit()).foregroundStyle(Skin.soft)
        }
    }

    // MARK: - Overview

    @ViewBuilder private func overviewSection(_ plan: UnitPlan) -> some View {
        let local = localInfo(plan)
        let text = (plan.match?.overview).flatMap { $0.isEmpty ? nil : $0 } ?? local?.plot ?? ""
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    heading("简介")
                    if let genres = local?.genres, !genres.isEmpty {
                        Text(genres.joined(separator: " / ")).font(.system(size: 11)).foregroundStyle(Skin.faint)
                    }
                    Spacer()
                    if text.count > 90 {
                        Button(overviewOpen ? "收起" : "展开") {
                            withAnimation(.easeOut(duration: 0.2)) { overviewOpen.toggle() }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Skin.soft)
                    }
                }
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineSpacing(3)
                    .lineLimit(overviewOpen ? nil : 3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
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

            // Just organized here: there is nothing left to pick a title for.
            if model.results[plan.id]?.succeeded != true {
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
                if let searchNote {
                    Text(searchNote).font(.system(size: 11.5)).foregroundStyle(Skin.faint)
                }
            }
            if model.unasked.contains(where: { $0.id == plan.id }) {
                Button("问问 AI") { model.askAI(about: plan.id) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Skin.soft)
                    .help("把文件名交给 AI 认一认。它只给建议，仍然要你确认")
            }
            if model.canReorganize(plan) {
                Button("重新整理") { model.reorganize(plan.id) }
                    .buttonStyle(ChipButtonStyle())
                    .help("旧的 NFO 和图片移到废纸篓，按 TMDB 重新写入。可以撤销")
            }
            if let fix = model.kindCorrection(for: plan) {
                Button(fix.title) { model.setKind(fix.kind, forFolder: fix.folder) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Skin.soft)
                    .help(fix.kind == .show ? "把这个文件夹里的视频当成一部剧的各集" : "把这些视频各自当成一部电影")
            }
            if let file = model.filmFile(of: plan) {
                Button("这不是影片…") { notFilm = file }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Skin.soft)
                    .help("广告、样片之类：不再当成影片，列到残留里")
            }
        }
    }

    private func search(_ plan: UnitPlan) {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !searching else { return }
        searching = true
        Task {
            searchNote = await model.search(text, for: plan.id)
            searching = false
        }
    }

    // MARK: - Merged folders

    /// The folders a merged show gathers, and the way back to one plan each.
    @ViewBuilder private func sourcesSection(_ plan: UnitPlan) -> some View {
        if !plan.mergedFrom.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    heading("合到一起的 · \(plan.mergedFrom.count)")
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
                            Image(systemName: part.unit.looseFile == nil ? "folder" : "film")
                                .font(.system(size: 11))
                                .foregroundStyle(Skin.faint)
                            Text(model.display(part.unit.path))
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
                heading("\(model.results[plan.id]?.succeeded == true ? "做了的改动" : "会做的改动") · \(plan.operations.count)")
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
