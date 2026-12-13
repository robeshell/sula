import Quartz
import SwiftUI

@main
struct SulaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Sula", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 720)
        .commands { SulaCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// The menu bar. Shortcuts that text fields rely on (⌘Z, ⌘A) are left to them.
private struct SulaCommands: Commands {
    let model: AppModel

    private var organizing: Bool { model.mode == .organize }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开文件夹…") {
                model.mode = .organize
                model.isPickingFolder = true
            }
            .keyboardShortcut("o")
            .disabled(!model.canSwitchMode)

            Menu("打开最近") {
                ForEach(model.recentFolders, id: \.self) { urls in
                    Button(recentTitle(urls)) { model.openFolder(urls) }
                }
                if !model.recentFolders.isEmpty { Divider() }
                Button("清除菜单") { model.clearRecents() }
                    .disabled(model.recentFolders.isEmpty)
            }
            .disabled(!model.canSwitchMode)

            Divider()

            Button("重新读取") { model.reload() }
                .keyboardShortcut("r")
                .disabled(!organizing || model.root == nil || model.phase != .review)
        }

        CommandMenu("整理") {
            Button("整理…") { model.isConfirmingRun = true }
                .keyboardShortcut(.return)
                .disabled(!organizing || !model.canRun)
            Button("撤销上一次…") { model.isConfirmingUndo = true }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(!model.canUndo)
            Button("清理残留…") { model.isShowingCleanup = true }
                .disabled(!organizing || !model.canCleanUp)

            Divider()

            Button("勾选所有可整理的项目") { model.checkAllReady() }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(!organizing || model.phase != .review)
            Button("取消所有勾选") { model.uncheckAll() }
                .disabled(!organizing || model.phase != .review || model.checked.isEmpty)

            Divider()

            Button("在 Finder 中显示") {
                if let plan = model.selectedPlan { FinderBridge.reveal(model.location(of: plan)) }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!organizing || model.selectedPlan == nil)
            Button("快速查看") {
                if let plan = model.selectedPlan { FinderBridge.toggleQuickLook(model.videos(of: plan)) }
            }
            .keyboardShortcut("y")
            .disabled(!organizing || model.selectedPlan == nil)
        }

        CommandGroup(before: .sidebar) {
            Button("影视整理") { model.mode = .organize }
                .keyboardShortcut("1")
                .disabled(!model.canSwitchMode)
            Button("批量改名") { model.mode = .batch }
                .keyboardShortcut("2")
                .disabled(!model.canSwitchMode)
            Divider()
            Button(model.showingInspector ? "隐藏详情" : "显示详情") { model.showingInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(!organizing || model.root == nil)
            Divider()
        }
    }

    /// The entry's name, with its parent folder's when another recent entry has the same name.
    private func recentTitle(_ urls: [URL]) -> String {
        let name = AppModel.title(of: urls)
        let twins = model.recentFolders.filter { AppModel.title(of: $0) == name }.count
        guard twins > 1, let first = urls.first else { return name }
        return "\(name) — \(first.deletingLastPathComponent().lastPathComponent)"
    }
}

/// Finder's two ways into a file: show it in its folder, or look at it with Quick Look.
@MainActor
enum FinderBridge {
    /// What the Quick Look panel shows.
    static var previewItems: [URL] = []
    static let previewSource = PreviewSource()

    /// Selects the item in a Finder window; when it is gone, the nearest folder that is still there.
    static func reveal(_ url: URL) {
        var target = url
        while !FileManager.default.fileExists(atPath: target.path), target.pathComponents.count > 1 {
            target.deleteLastPathComponent()
        }
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    static func toggleQuickLook(_ urls: [URL]) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
            return
        }
        let items = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !items.isEmpty else {
            NSSound.beep()
            return
        }
        previewItems = items
        panel.dataSource = previewSource
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
    }

    /// Follows the selection while the panel is open, as Finder does.
    static func followSelection(_ urls: [URL]) {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        let items = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !items.isEmpty else { return }
        previewItems = items
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
    }
}

/// Hands `FinderBridge.previewItems` to the Quick Look panel.
final class PreviewSource: NSObject, QLPreviewPanelDataSource {
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { FinderBridge.previewItems.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { FinderBridge.previewItems[index] as NSURL }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Folders dropped on the Dock icon, or opened with Sula from Finder.
    func application(_ application: NSApplication, open urls: [URL]) {
        AppModel.shared.openFolder(urls)
    }

    // The Quick Look panel looks for its controller along the responder chain, which
    // ends at the app delegate.

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = FinderBridge.previewSource }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
}
