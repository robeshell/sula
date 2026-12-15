import SulaKit
import SwiftUI

/// One unit as a frosted glass folder. The names on its front are plain, still text;
/// the folder only moves while the pointer is over it: it leans after the pointer, the
/// front pane tips open and the contents rise.
struct FolderTile: View {
    @Environment(AppModel.self) private var model
    /// The tile reads its plan from the model by id, so it is always the current one.
    let id: UUID

    var body: some View {
        if let plan = model.plans.first(where: { $0.id == id }) {
            Folder(plan: plan)
        }
    }
}

private struct Folder: View {
    @Environment(AppModel.self) private var model
    let plan: UnitPlan
    @State private var hovering = false
    /// Pointer position over the tile, -1…1 on each axis.
    @State private var lean = CGSize.zero
    @State private var notFilm: URL?

    private var isSelected: Bool { model.selection == plan.id }
    private var result: Executor.UnitResult? { model.results[plan.id] }
    private var color: Color { Skin.color(for: plan.status, result: result) }

    var body: some View {
        ZStack(alignment: .bottom) {
            back
            contents
            front
        }
        .frame(height: 124)
        .rotation3DEffect(.degrees(Double(lean.width) * 5), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
        .rotation3DEffect(.degrees(Double(-lean.height) * 5), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .shadow(color: isSelected ? color.opacity(0.45) : .black.opacity(0.4), radius: isSelected ? 22 : 14, x: 0, y: 10)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                hovering = true
                lean = CGSize(width: point.x / 100 - 1, height: point.y / 62 - 1)
            case .ended:
                hovering = false
                lean = .zero
            }
        }
        .onTapGesture {
            model.selection = plan.id
            // The card says "点开确认": with the details hidden there would be nothing to see.
            model.showingInspector = true
        }
        .contextMenu {
            Button("在 Finder 中显示", systemImage: "folder") { FinderBridge.reveal(model.location(of: plan)) }
            Button("快速查看", systemImage: "eye") {
                model.selection = plan.id
                FinderBridge.toggleQuickLook(model.videos(of: plan))
            }
            if let fix = model.kindCorrection(for: plan) {
                Divider()
                Button(fix.title, systemImage: fix.kind == .show ? "tv" : "film") { model.setKind(fix.kind, forFolder: fix.folder) }
            }
            if let file = model.filmFile(of: plan) {
                Divider()
                Button("这不是影片…", systemImage: "nosign") { notFilm = file }
            }
        }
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
                "它不会再被当成影片，会列在「残留」里。文件不会被动，清理仍然要你单独确认。"
                    + (Rules.suggestion(for: file.lastPathComponent) == nil ? "" : "记住的规则可以在设置里删掉。"))
        }
        .animation(.spring(duration: 0.4, bounce: 0.25), value: hovering)
        .animation(.spring(duration: 0.35), value: lean)
        .animation(.spring(duration: 0.35), value: isSelected)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "查看详情") { model.selection = plan.id }
    }

    // MARK: - Layers

    /// The back of the folder with its tab, tinted by the status.
    private var back: some View {
        FolderBack()
            .fill(LinearGradient(colors: [color.opacity(0.42), color.opacity(0.14)], startPoint: .top, endPoint: .bottom))
            .background(FolderBack().fill(.ultraThinMaterial))
            .overlay(FolderBack().stroke(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6) {
                    Jewel(color: color, pulsing: plan.status == .pending && model.hasKey, size: 8)
                    Text(plan.unit.kind == .movie ? "电影" : plan.mergedFrom.isEmpty ? "剧集" : "剧集 · 合并")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.leading, 12)
                .frame(height: 24)
            }
    }

    /// What is inside: the poster and a couple of sheets, peeking over the front pane.
    private var contents: some View {
        HStack(alignment: .bottom, spacing: -10) {
            sheet.rotationEffect(.degrees(hovering ? -9 : -4))
            PosterTile(url: plan.match?.posterURL(width: 92), kind: plan.unit.kind, width: 36)
                .rotationEffect(.degrees(hovering ? 3 : 1))
                .zIndex(1)
            sheet.rotationEffect(.degrees(hovering ? 10 : 5))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, 14)
        .offset(y: hovering ? -66 : -52)
    }

    private var sheet: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(LinearGradient(colors: [.white.opacity(0.92), .white.opacity(0.70)], startPoint: .top, endPoint: .bottom))
            .frame(width: 32, height: 44)
            .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
    }

    /// The glass front pane, carrying everything there is to read.
    private var front: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(primaryName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(newName == nil ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(secondaryLine)
                .font(.system(size: 11))
                .foregroundStyle(secondaryIsWarning ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            HStack {
                Text(Skin.label(for: plan.status, result: result))
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(Capsule().fill(color.opacity(0.16)))
                    .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 1))
                Spacer()
                Toggle("整理这一项", isOn: checkedBinding)
                    .toggleStyle(GlowSwitchStyle())
                    .disabled(!plan.isExecutable || model.phase != .review)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(height: 84)
        .litSurface(cornerRadius: 14, tint: color, isSelected: isSelected)
        .rotation3DEffect(.degrees(hovering ? -14 : 0), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.45)
    }

    // MARK: - Text

    /// The folder's name after organizing, when there is a plan.
    private var newName: String? {
        guard let target = plan.targetPath, plan.match != nil else { return nil }
        return PathUtil.name(plan.unit.kind == .show ? target : PathUtil.parent(target))
    }

    private var oldName: String { PathUtil.name(plan.unit.path) }

    private var primaryName: String { newName ?? oldName }

    private var secondaryIsWarning: Bool {
        if result?.error != nil { return true }
        switch plan.status {
        case .conflict, .failed, .uncertain, .unmatched: return true
        default: return false
        }
    }

    private var secondaryLine: String {
        if let error = result?.error { return error }
        if model.advising.contains(plan.id) { return "AI 正在看…" }
        if !plan.mergedFrom.isEmpty, plan.status == .uncertain {
            return plan.mergedFrom.count > 1 ? "\(plan.mergedFrom.count) 个文件夹合成一个，点开确认" : "补进已有的剧集文件夹，点开确认"
        }
        switch plan.status {
        case .conflict(let message), .failed(let message): return message
        case .uncertain where plan.advice?.pickedMatch == true: return "AI 建议这一部，点开确认"
        case .uncertain: return "不确定是不是这一部，点开确认"
        case .unmatched: return "TMDB 上没有找到，点开搜索"
        case .pending: return model.hasKey ? "匹配中…" : "等待 TMDB 密钥"
        case .done where newName == nil: return "已经整理好，保持原样"
        default: return PathUtil.same(oldName, primaryName) ? "名字不变，只补缺少的文件" : "原名 \(oldName)"
        }
    }

    private var checkedBinding: Binding<Bool> {
        Binding(
            get: { model.checked.contains(plan.id) },
            set: { isOn in
                // Switching on a card that waits for the user is the same as confirming it.
                if isOn, plan.status == .uncertain, let match = plan.match {
                    model.choose(match, for: plan.id)
                } else if isOn {
                    model.checked.insert(plan.id)
                } else {
                    model.checked.remove(plan.id)
                }
            })
    }
}

/// A folder's back panel: a rounded rectangle with a tab at the top left.
private struct FolderBack: Shape {
    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 14
        let tabHeight: CGFloat = 24
        let tabWidth = min(rect.width * 0.42, 96)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + tabWidth - 10, y: rect.minY))
        path.addCurve(
            to: CGPoint(x: rect.minX + tabWidth + 18, y: rect.minY + tabHeight),
            control1: CGPoint(x: rect.minX + tabWidth + 4, y: rect.minY),
            control2: CGPoint(x: rect.minX + tabWidth + 4, y: rect.minY + tabHeight))
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY + tabHeight))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + tabHeight + radius), control: CGPoint(x: rect.maxX, y: rect.minY + tabHeight))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Drag the knob to the end to run. Letting go early springs it back, so a stray click
/// can never start a run.
struct SlideToConfirm: View {
    var title: String
    var isEnabled: Bool
    var isBusy: Bool
    var action: () -> Void
    /// What assistive technologies get instead of the drag.
    var fallback: () -> Void

    @State private var offset: CGFloat = 0
    private let width: CGFloat = 264
    private let height: CGFloat = 48
    private let knob: CGFloat = 40
    private var travel: CGFloat { width - knob - 8 }
    private var progress: CGFloat { offset / travel }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Skin.accent)
                .frame(width: offset + knob + 8)
                .opacity(0.35 + 0.65 * progress)
                .shadow(color: Skin.copper.opacity(0.8 * progress), radius: 16)

            Text(isBusy ? "正在整理…" : title)
                .font(.system(size: 13.5, weight: .bold))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .padding(.leading, knob)
                .opacity(1 - progress * 1.4)

            Circle()
                .fill(LinearGradient(colors: [.white, Color(white: 0.82)], startPoint: .top, endPoint: .bottom))
                .overlay {
                    if isBusy {
                        ProgressView().controlSize(.small).colorScheme(.light)
                    } else {
                        Image(systemName: progress > 0.92 ? "checkmark" : "chevron.right.2")
                            .font(.system(size: 13, weight: .heavy))
                            .foregroundStyle(Skin.copper)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: knob, height: knob)
                .shadow(color: .black.opacity(0.4), radius: 4, x: 0, y: 2)
                .offset(x: 4 + offset)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            offset = min(max(value.translation.width, 0), travel)
                        }
                        .onEnded { _ in
                            if progress > 0.92 {
                                offset = travel
                                action()
                                withAnimation(.spring(duration: 0.5).delay(0.9)) { offset = 0 }
                            } else {
                                withAnimation(.spring(duration: 0.45, bounce: 0.4)) { offset = 0 }
                            }
                        }
                )
        }
        .frame(width: width, height: height)
        .smoked(in: Capsule())
        .shadow(color: Skin.copper.opacity(isEnabled ? 0.45 : 0), radius: 18, x: 0, y: 6)
        .opacity(isEnabled || isBusy ? 1 : 0.45)
        .allowsHitTesting(isEnabled && !isBusy)
        .animation(.spring(duration: 0.4), value: isEnabled)
        .accessibilityRepresentation {
            Button(title, action: fallback).disabled(!isEnabled)
        }
        .help("拖到最右边开始整理")
    }
}
