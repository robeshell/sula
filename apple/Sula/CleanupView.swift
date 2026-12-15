import SulaKit
import SwiftUI

/// The leftovers found in the picked folder. Nothing is ticked to begin with, and moving
/// the ticked ones to the Trash asks once more.
struct CleanupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    @State private var keeping: Leftover?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("残留文件").font(.system(size: 15, weight: .bold))
                Text("\(model.leftovers.count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(Skin.faint)
                Spacer()
                Toggle("全选", isOn: allBinding).toggleStyle(TickStyle())
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.leftovers) { item in
                        row(item)
                        Rectangle().fill(.white.opacity(0.06)).frame(height: 1)
                    }
                }
            }
            .scrollIndicators(.never)
            .overlay {
                if model.leftovers.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.circle").font(.system(size: 30, weight: .light)).foregroundStyle(Skin.green)
                        Text("没有残留文件").font(.system(size: 14, weight: .semibold))
                    }
                }
            }

            HStack(spacing: 12) {
                Button("关闭") { dismiss() }
                    .buttonStyle(PillButtonStyle(height: 34))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if model.isCleaning { ProgressView().controlSize(.small) }
                Button {
                    confirming = true
                } label: {
                    Label(count > 0 ? "移到废纸篓 \(count) 个" : "移到废纸篓", systemImage: "trash")
                }
                .buttonStyle(PillButtonStyle(prominent: true, height: 34))
                .disabled(count == 0 || model.isCleaning)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 620, height: 460)
        .confirmationDialog(
            "留着「\(keeping.map { PathUtil.name($0.path) } ?? "")」？", isPresented: Binding(get: { keeping != nil }, set: { if !$0 { keeping = nil } }),
            presenting: keeping
        ) { item in
            if let word = Rules.suggestion(for: PathUtil.name(item.path)) {
                Button("以后名字里带「\(word)」的都留着") { model.keep(item, remembering: word) }
            }
            Button("只这一个") { model.keep(item) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("它不会再列在残留里。记住的规则可以在设置里删掉。")
        }
        .background(Skin.base)
        .preferredColorScheme(.dark)
        .confirmationDialog("把 \(count) 个文件移到废纸篓？", isPresented: $confirming) {
            Button("移到废纸篓", role: .destructive) { model.cleanUp() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(
                "不会永久删除，可以用「撤销上一次」放回原处。清理后空下来的文件夹会一起删掉。网络共享盘没有废纸篓，那里的文件会放进盘上的隐藏文件夹「\(Executor.shelfName)」，确认没问题后再自己清空。"
            )
        }
    }

    private var count: Int {
        model.leftovers.filter { model.leftoverChecked.contains($0.path) }.count
    }

    private var allBinding: Binding<Bool> {
        Binding(
            get: { !model.leftovers.isEmpty && count == model.leftovers.count },
            set: { model.leftoverChecked = $0 ? Set(model.leftovers.map(\.path)) : [] })
    }

    private func row(_ item: Leftover) -> some View {
        let isOn = Binding(
            get: { model.leftoverChecked.contains(item.path) },
            set: { isOn in
                if isOn { model.leftoverChecked.insert(item.path) } else { model.leftoverChecked.remove(item.path) }
            })
        return HStack(spacing: 12) {
            toggle(item, isOn: isOn)
            Button("留着") { keeping = item }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Skin.soft)
                .help("这个不是残留，不再列出")
        }
        .padding(.horizontal, 20)
        .frame(height: 46)
    }

    private func toggle(_ item: Leftover, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(PathUtil.name(item.path))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(model.leftoverErrors[item.path] ?? model.display(PathUtil.parent(item.path)))
                        .font(.system(size: 11))
                        .foregroundStyle(model.leftoverErrors[item.path] == nil ? Skin.faint : Skin.red)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                Text(item.size.formatted(.byteCount(style: .file)))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Skin.faint)
                Text(label(item.kind))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Skin.soft)
                    .padding(.horizontal, 8)
                    .frame(width: 58, height: 20)
                    .background(Capsule().fill(.white.opacity(0.10)))
            }
        }
        .toggleStyle(TickStyle())
    }

    private func label(_ kind: Leftover.Kind) -> String {
        switch kind {
        case .torrent: "种子"
        case .link: "网址"
        case .advert: "广告"
        case .sample: "样片"
        case .marked: "你标的"
        }
    }
}
