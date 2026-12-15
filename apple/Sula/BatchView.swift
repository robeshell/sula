import SulaKit
import SwiftUI

/// Batch rename: the methods on the left, every file's old and new name on the right.
/// The names update as the methods are edited; nothing touches the disk until the slide.
struct BatchView: View {
    @Environment(AppModel.self) private var model
    var isTargeted: Bool
    var undo: () -> Void
    @State private var pickingFiles = false

    var body: some View {
        let batch = model.batch
        HStack(spacing: 16) {
            MethodPanel()
                .frame(width: 320)
            Group {
                if batch.items.isEmpty {
                    emptyState
                } else {
                    FileList()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 4)
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { batch.add(urls) }
        }

        dock
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: isTargeted ? "arrow.down" : "doc.on.doc")
                .font(.system(size: 34, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 96, height: 96)
                .smoked(in: Circle())
                .padding(.bottom, 4)
            Text(isTargeted ? "松手添加" : "把文件拖到这里")
                .font(.system(size: 22, weight: .bold, design: .rounded))
            Button("选择文件…") { pickingFiles = true }
                .buttonStyle(PillButtonStyle())
                .padding(.top, 4)
            if let summary = model.batch.summary {
                Label(summary, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Skin.green)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var dock: some View {
        let batch = model.batch
        return Group {
            HStack(spacing: 12) {
                HStack(spacing: 9) {
                    Jewel(color: batch.isRunning ? Skin.amber : (batch.problemCount > 0 ? Skin.red : Skin.green), pulsing: batch.isRunning)
                    Text(status)
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .frame(height: 40)
                .smoked(in: Capsule())

                Button {
                    pickingFiles = true
                } label: {
                    Label("添加", systemImage: "plus")
                }
                .buttonStyle(PillButtonStyle())

                if !batch.items.isEmpty {
                    Button("清空") { batch.clear() }
                        .buttonStyle(PillButtonStyle())
                        .disabled(batch.isRunning)
                        .help("清空列表。文件本身不会动")
                }

                Spacer(minLength: 0)

                Button(action: undo) {
                    Label("撤销上一次", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(PillButtonStyle())
                .disabled(model.lastJournal == nil || batch.isRunning)

                SlideToConfirm(
                    title: slideTitle, isEnabled: batch.runnableCount > 0 && !batch.isRunning, isBusy: batch.isRunning,
                    action: { batch.execute() }, fallback: { batch.execute() })
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private var slideTitle: String {
        let batch = model.batch
        if batch.action == nil { return "先选目标文件夹" }
        if batch.runnableCount == 0 { return batch.problemCount > 0 ? "有 \(batch.problemCount) 项名字冲突" : "没有要改的" }
        return "滑动\(batch.actionKind.title) \(batch.runnableCount) 项"
    }

    private var status: String {
        let batch = model.batch
        if batch.isRunning { return "正在处理…" }
        if batch.items.isEmpty { return batch.summary ?? "就绪" }
        var text = "共 \(batch.items.count) 项"
        if batch.problemCount > 0 { text += "，\(batch.problemCount) 项有问题" }
        if let summary = batch.summary { text = "\(summary) · \(text)" }
        return text
    }
}

// MARK: - Files

/// One sheet with a line per file: the name now, and the name it would get.
private struct FileList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let batch = model.batch
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("现在的名字").frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: 14, height: 1)
                Text(batch.actionKind == .rename ? "新名字" : "\(batch.actionKind.title)后的名字").frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: 22, height: 1)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Skin.soft)
            .padding(.horizontal, 16)
            .frame(height: 36)

            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(batch.previews) { preview in
                        FileRow(preview: preview, error: batch.errors[preview.id])
                        Rectangle().fill(.white.opacity(0.05)).frame(height: 1).padding(.leading, 16)
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .panel()
    }
}

private struct FileRow: View {
    @Environment(AppModel.self) private var model
    let preview: RenamePreview
    let error: String?
    @State private var hovering = false

    private var problem: String? { error ?? preview.problem }
    private var color: Color {
        if problem != nil { return Skin.red }
        return preview.isChanged ? Skin.copper : Skin.idle
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: preview.item.isDirectory ? "folder.fill" : "doc.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Skin.faint)
                Text(PathUtil.name(preview.item.path))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Skin.soft)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 14)

            HStack(spacing: 8) {
                Text(preview.newName)
                    .font(.system(size: 12.5, weight: preview.isChanged ? .semibold : .regular))
                    .foregroundStyle(preview.isChanged ? Color.white : Skin.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let problem {
                    Text(problem)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Skin.red)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(Capsule().fill(Skin.red.opacity(0.16)))
                        .layoutPriority(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                model.batch.remove(preview.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Skin.soft)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(.white.opacity(0.10)))
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .accessibilityLabel("从列表里拿掉")
        }
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(hovering ? Color.white.opacity(0.05) : .clear)
        .onHover { hovering = $0 }
        .help(preview.item.path)
    }
}

// MARK: - Methods

private struct MethodPanel: View {
    @Environment(AppModel.self) private var model
    @State private var pickingDestination = false

    var body: some View {
        @Bindable var batch = model.batch
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Dropdown(
                    options: BatchModel.ActionKind.allCases.map { ($0, $0.title) },
                    selection: $batch.actionKind, accessibilityName: "做什么"
                )
                .frame(width: 82)

                if batch.actionKind != .rename {
                    Button {
                        pickingDestination = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(Skin.soft)
                            Text(batch.destination?.lastPathComponent ?? "选文件夹")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(batch.destination == nil ? Skin.amber : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .well(cornerRadius: 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(batch.destination?.path ?? "")
                } else {
                    Spacer(minLength: 0)
                }

                Label("方法", systemImage: "plus")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.85))
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Skin.accent))
                    .fixedSize()
                    .pullDown("添加改名方法") {
                        ForEach(RenameMethod.Kind.allCases, id: \.self) { kind in
                            Button {
                                batch.addMethod(kind)
                            } label: {
                                Label(kind.title, systemImage: kind.symbol)
                            }
                        }
                    }
            }
            .padding(12)

            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach($batch.methods) { $method in
                        MethodCard(method: $method)
                        Rectangle().fill(.white.opacity(0.06)).frame(height: 1)
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .panel()
        .fileImporter(isPresented: $pickingDestination, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { batch.destination = url }
        }
    }
}

extension RenameMethod.Kind {
    var title: String {
        switch self {
        case .template: "名字模板"
        case .replace: "查找替换"
        case .add: "添加文字"
        case .remove: "删除字符"
        case .number: "编号"
        case .changeCase: "大小写"
        case .cleanup: "清理"
        }
    }

    var symbol: String {
        switch self {
        case .template: "textformat.abc"
        case .replace: "arrow.left.arrow.right"
        case .add: "plus.square"
        case .remove: "delete.left"
        case .number: "number"
        case .changeCase: "textformat"
        case .cleanup: "sparkles"
        }
    }
}

/// One method as a section of the panel: a title line, then its fields on a two-column grid.
private struct MethodCard: View {
    @Environment(AppModel.self) private var model
    @Binding var method: RenameMethod
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: method.kind.symbol)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Skin.copper)
                    .frame(width: 16)
                Text(method.kind.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                Spacer(minLength: 0)
                Group {
                    icon("chevron.up", "上移") { model.batch.moveMethod(method.id, by: -1) }
                    icon("chevron.down", "下移") { model.batch.moveMethod(method.id, by: 1) }
                    icon("xmark", "删除这个方法") { model.batch.removeMethod(method.id) }
                }
                .opacity(hovering ? 1 : 0)
                Toggle("启用", isOn: $method.isEnabled).toggleStyle(GlowSwitchStyle()).scaleEffect(0.75)
            }
            fields
                .opacity(method.isEnabled ? 1 : 0.4)
                .disabled(!method.isEnabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private func icon(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Skin.soft)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    @ViewBuilder private var fields: some View {
        switch method.kind {
        case .template:
            field("<Name> <Inc Nr:001>", $method.template)
            HStack(spacing: 5) {
                tag("原名", "<Name>")
                tag("序号", "<Inc Nr:001>")
                tag("文件夹", "<Folder>")
                tag("年", "<Year>")
                tag("月", "<Month>")
                tag("日", "<Day>")
            }
        case .replace:
            pair { field("查找", $method.find) } _: { field("替换成", $method.replacement) }
            HStack(spacing: 16) {
                check("正则", $method.useRegex)
                check("区分大小写", $method.caseSensitive)
            }
        case .add:
            pair {
                field("文字", $method.text)
            } _: {
                Dropdown(
                    options: [(.start, "加在开头"), (.end, "加在结尾"), (.index, "指定位置")],
                    selection: $method.place, accessibilityName: "位置")
            }
            if method.place == .index {
                pair { number("第几个字符后", $method.index, range: 0...200) } _: { Color.clear.frame(height: 1) }
            }
        case .remove:
            pair { number("从第", $method.from, range: 1...200) } _: { number("删", $method.count, range: 1...200) }
            check("从结尾往前数", $method.fromEnd)
        case .number:
            pair { number("起始", $method.start, range: 0...99999) } _: { number("步长", $method.step, range: 1...1000) }
            pair {
                number("位数", $method.digits, range: 1...8)
            } _: {
                Dropdown(
                    options: [(.start, "加在前面"), (.end, "加在后面")],
                    selection: $method.place, accessibilityName: "位置")
            }
            pair { labeled("分隔") { bare("空格", $method.separator) } } _: { Color.clear.frame(height: 1) }
        case .changeCase:
            Dropdown(
                options: [(.title, "首字母大写"), (.upper, "全大写"), (.lower, "全小写")],
                selection: $method.caseStyle, accessibilityName: "大小写")
        case .cleanup:
            HStack(spacing: 16) {
                check("点", $method.dots)
                check("下划线", $method.underscores)
                check("多余空格", $method.spaces)
            }
        }
    }

    /// Two controls side by side, each half the width.
    private func pair<A: View, B: View>(@ViewBuilder _ first: () -> A, @ViewBuilder _ second: () -> B) -> some View {
        HStack(spacing: 8) {
            first().frame(maxWidth: .infinity)
            second().frame(maxWidth: .infinity)
        }
    }

    private func field(_ prompt: String, _ text: Binding<String>) -> some View {
        bare(prompt, text)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .well(cornerRadius: 8)
    }

    private func bare(_ prompt: String, _ text: Binding<String>) -> some View {
        TextField(prompt, text: text, prompt: Text(prompt).foregroundStyle(Skin.faint))
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(.white)
    }

    /// A well with its label inside on the left, so a row of them needs no captions above.
    private func labeled<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(Skin.soft).fixedSize()
            content()
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .well(cornerRadius: 8)
    }

    private func number(_ label: String, _ value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        labeled(label) {
            TextField(label, value: value, format: .number.grouping(.never))
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.white)
                .multilineTextAlignment(.trailing)
                .labelsHidden()
                .onChange(of: value.wrappedValue) { _, new in
                    let clamped = min(max(new, range.lowerBound), range.upperBound)
                    if clamped != new { value.wrappedValue = clamped }
                }
        }
    }

    private func check(_ label: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(label, isOn: isOn).toggleStyle(TickStyle())
    }

    private func tag(_ label: String, _ token: String) -> some View {
        Button(label) { method.template += token }
            .buttonStyle(ChipButtonStyle())
            .help(token)
    }
}
