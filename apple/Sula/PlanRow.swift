import SulaKit
import SwiftUI

/// One unit: where it is now on the left, where it would go on the right.
struct PlanRow: View {
    @Environment(AppModel.self) private var model
    let plan: UnitPlan

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Toggle("整理这一项", isOn: checkedBinding)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!plan.isExecutable || model.phase != .review)

            Image(systemName: plan.unit.kind == .movie ? "film" : "tv")
                .foregroundStyle(.secondary)
                .frame(width: 18)

            Text(model.display(plan.unit.path))
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(.caption)
                .foregroundStyle(.tertiary)

            VStack(alignment: .leading, spacing: 2) {
                outcome
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            StatusBadge(status: plan.status, result: model.results[plan.id])
                .frame(width: 76, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }

    private var checkedBinding: Binding<Bool> {
        Binding(
            get: { model.checked.contains(plan.id) },
            set: { isOn in
                if isOn { model.checked.insert(plan.id) } else { model.checked.remove(plan.id) }
            })
    }

    @ViewBuilder private var outcome: some View {
        if let target = plan.targetPath, plan.match != nil {
            Text(model.display(target))
                .lineLimit(2)
                .truncationMode(.middle)
        } else {
            switch plan.status {
            case .done: Text("保持原样").foregroundStyle(.secondary)
            case .pending: Text(model.hasKey ? "匹配中…" : "等待 TMDB 密钥").foregroundStyle(.secondary)
            case .unmatched: Text("TMDB 上没有找到，可在详情里搜索").foregroundStyle(.secondary)
            default: Text("—").foregroundStyle(.secondary)
            }
        }
    }

    private var detail: String? {
        if let error = model.results[plan.id]?.error { return error }
        switch plan.status {
        case .conflict(let message), .failed(let message): return message
        case .uncertain: return "不确定是不是这一部，请在详情里确认"
        default: return plan.notes.first
        }
    }
}

struct StatusBadge: View {
    let status: UnitPlan.Status
    let result: Executor.UnitResult?

    var body: some View {
        let (text, color) = appearance
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var appearance: (String, Color) {
        if let result {
            return result.succeeded ? ("已整理", .green) : ("未完成", .red)
        }
        return switch status {
        case .pending: ("等待", .secondary)
        case .done: ("已完好", .green)
        case .ready: ("可整理", .blue)
        case .uncertain: ("需确认", .orange)
        case .unmatched: ("未匹配", .orange)
        case .conflict: ("冲突", .red)
        case .failed: ("出错", .red)
        }
    }
}
