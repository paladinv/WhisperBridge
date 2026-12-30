import SwiftUI

private struct WorkspaceRootView: View {
    @StateObject private var model = AppModel()

    var body: some View {
        ContentView(model: model)
            .focusedSceneObject(model)
            .onOpenURL { url in
                if url.pathExtension.lowercased() == "whisperbridge" {
                    model.openProject(url)
                }
            }
            .onDisappear { model.closeWorkspace() }
    }
}

private struct WorkspaceCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedObject private var model: AppModel?

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(model?.undoMenuTitle ?? "Undo") { model?.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(model?.canUndo != true)
                .accessibilityIdentifier("UndoCommand")
            Button(model?.redoMenuTitle ?? "Redo") { model?.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(model?.canRedo != true)
                .accessibilityIdentifier("RedoCommand")
        }
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "workspace") }
                .keyboardShortcut("n")
                .accessibilityIdentifier("New Window")
            Divider()
            Button("Open Project…") { model?.openProject() }
                .keyboardShortcut("o")
                .disabled(model == nil)
                .accessibilityIdentifier("Open Project")
            Button("Import Audio…") { model?.chooseAudio() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(model?.isBusy != false)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save Project") { model?.saveProject() }
                .keyboardShortcut("s")
                .disabled(model?.currentDocument == nil || model?.isProjectSaving != false)
                .accessibilityIdentifier("Save Project")
            Button("Save Project As…") { model?.saveProjectAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model?.currentDocument == nil || model?.isProjectSaving != false)
                .accessibilityIdentifier("Save Project As")
            Divider()
            Button("Restore Project Version…") { model?.restoreProjectVersion() }
                .disabled(model?.currentProjectURL == nil || model?.isProjectSaving != false)
                .accessibilityIdentifier("Restore Project Version")
            Button("Relink Project Audio…") { model?.relinkProjectAudio() }
                .disabled(model?.missingProjectMediaSourceIDs.isEmpty != false || model?.isProjectSaving != false)
                .accessibilityIdentifier("Relink Project Audio")
        }
        CommandMenu("Library") {
            Button("Open Selected Entry") {
                if let id = model?.selectedLibraryIDs.first { model?.selectTranscript(id) }
            }
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(model?.selectedLibraryIDs.count != 1)
            Button("Close Entry") { model?.closeCurrentEntry() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(model?.currentDocument == nil)
            Divider()
            Button("Rename") {
                if let id = model?.selectedLibraryIDs.first { model?.beginLibraryRename(id) }
            }
            .keyboardShortcut(.return)
            .disabled(model?.selectedLibraryIDs.count != 1 || model?.libraryView == .trash)
            Button("Duplicate") { model?.duplicateLibrarySelection() }
                .keyboardShortcut("d")
                .disabled((model?.selectedLibraryIDs.isEmpty ?? true) || model?.libraryView == .trash)
            Button("Favorite / Unfavorite") { model?.toggleFavoriteForLibrarySelection() }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled((model?.selectedLibraryIDs.isEmpty ?? true) || model?.libraryView == .trash)
            Button("Export Selected…") { model?.exportLibrarySelection() }
                .disabled((model?.selectedLibraryIDs.isEmpty ?? true) || model?.libraryView == .trash)
            Divider()
            Button(model?.libraryView == .trash ? "Delete Permanently…" : "Move to Trash") {
                if model?.libraryView == .trash { model?.deleteLibrarySelectionPermanently() }
                else { model?.moveLibrarySelectionToTrash() }
            }
            .disabled(model?.selectedLibraryIDs.isEmpty ?? true)
        }
        CommandMenu("Audio") {
            Button("Add Track") { model?.addEmptyAudioTrack() }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Button("Add Audio to Timeline…") { model?.importAudioToTimeline() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Divider()
            Button("Split Clip at Playhead") { model?.splitSelectedClip() }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(model?.selectedAudioClipID == nil)
            Button("Duplicate Clip") { model?.duplicateSelectedClip() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(model?.selectedAudioClipID == nil)
            Button("Lift Delete Clip") { model?.deleteSelectedClip(ripple: false) }
                .disabled(model?.selectedAudioClipID == nil)
            Button("Ripple Delete Clip") { model?.deleteSelectedClip(ripple: true) }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(model?.selectedAudioClipID == nil)
            Divider()
            Button("Insert One Second of Silence") { model?.insertSilence() }
            Button("Add Marker") { model?.addMarker() }.keyboardShortcut("m", modifiers: .command)
            Divider()
            Button("Export Audio Mix…") { model?.exportAudioMix() }
                .disabled(model?.audioTimeline?.duration == 0)
        }
        CommandMenu("Diagnostics") {
            Button("Export Diagnostics…") { model?.exportDiagnostics() }
                .disabled(model == nil)
                .accessibilityIdentifier("Export Diagnostics")
        }
    }
}

@main
@MainActor
struct WhisperBridgeApp: App {
    var body: some Scene {
        WindowGroup("Transcript Studio", id: "workspace") {
            WorkspaceRootView()
                .frame(minWidth: 1200, minHeight: 700)
        }
        .defaultSize(width: 1320, height: 820)
        .windowResizability(.contentMinSize)
        .commands { WorkspaceCommands() }
    }
}
