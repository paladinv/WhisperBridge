import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers
import WhisperBridgeCore

struct ContentView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showModels = false
    @State private var showPrivacyStorage = false
    @State private var showSpeakers = false
    @State private var showAdvanced = false
    @State private var showTranscriptFilterPresetSheet = false
    @State private var showTranscriptRangeFilterPopover = false
    @State private var showLibraryOrganizer = false
    @State private var showLibraryStorage = false
    @State private var showLibraryFilters = false
    @State private var libraryOrganizerIDs: [UUID] = []
    @State private var isDropTarget = false
    @FocusState private var isLibraryRenameFocused: Bool

    var body: some View {
        NavigationSplitView {
            librarySidebar
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 320)
        } content: {
            workspace
                .navigationSplitViewColumnWidth(min: 600, ideal: 760)
        } detail: {
            inspector
                .navigationSplitViewColumnWidth(min: 300, ideal: 320, max: 380)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 1200, minHeight: 700)
        .toolbar { studioToolbar }
        .safeAreaInset(edge: .bottom, spacing: 0) { transportBar }
        .overlay { dropOverlay }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTarget) { model.receiveDrop($0) }
        .sheet(isPresented: $showModels) { ModelManagerView(model: model) }
        .sheet(isPresented: $showPrivacyStorage) { PrivacyStorageView(model: model) }
        .sheet(isPresented: $showTranscriptFilterPresetSheet) { TranscriptFilterPresetSheet(model: model) }
        .sheet(item: Binding(get: { model.presentedLibraryDetails }, set: { if $0 == nil { model.dismissLibraryInfo() } })) { details in
            LibraryInfoView(model: model, details: details)
        }
        .sheet(isPresented: $showLibraryOrganizer) { LibraryOrganizerView(model: model, ids: libraryOrganizerIDs) }
        .sheet(isPresented: $showLibraryStorage) { LibraryStorageView(model: model) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, model.isProjectDirty { model.saveProject() }
        }
    }

    private var librarySidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image("BrandIcon").resizable().frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Transcript Studio").font(.headline)
                    Text("Local audio workspace").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)

            HStack(spacing: 6) {
                Picker("Library View", selection: $model.libraryView) {
                    ForEach([LibraryView.library, .favorites, .trash]) { view in
                        Label(view.title, systemImage: view.systemImage).tag(view)
                    }
                }
                .pickerStyle(.segmented).labelsHidden()
                .accessibilityIdentifier("LibraryViewPicker")
                Menu {
                    Button("Recently Opened") { model.libraryView = .recent }
                    Button("Pinned") { model.libraryView = .pinned }
                } label: {
                    Image(systemName: model.libraryView == .recent ? "clock" : "pin")
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("Library Shortcuts")
                .accessibilityIdentifier("LibraryShortcutsMenu")
            }
            .padding(.horizontal, 12)

            HStack(spacing: 6) {
                TextField("Find Library entries", text: $model.libraryFilterText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("LibraryFilterField")
                Button { showLibraryFilters.toggle() } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $showLibraryFilters, arrowEdge: .trailing) {
                        LibraryFilterPopover(model: model, onSave: model.promptToSaveLibraryView)
                    }
                    .accessibilityLabel("Filter Library")
                    .accessibilityIdentifier("LibraryFiltersButton")
                librarySortMenu
            }
            .padding(.horizontal, 12)

            HStack(spacing: 6) {
                Menu {
                    Button("All Collections") { model.selectedLibraryCollectionID = nil }
                    Divider()
                    ForEach(model.libraryCollections) { collection in
                        Button(collection.name) { model.selectedLibraryCollectionID = collection.id }
                    }
                    Divider()
                    Button("New Collection…") { promptForCollection() }
                    Button("Manage Collections & Tags…") { presentLibraryOrganizer(Array(model.selectedLibraryIDs)) }
                } label: {
                    Label(model.libraryCollections.first(where: { $0.id == model.selectedLibraryCollectionID })?.name ?? "Collections", systemImage: "folder")
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .accessibilityIdentifier("LibraryCollectionsMenu")
                Menu {
                    Button("All Entries") { model.selectedLibrarySavedSearchID = nil }
                    Divider()
                    ForEach(model.librarySavedSearches) { saved in
                        Button(saved.name) { model.selectedLibrarySavedSearchID = saved.id }
                    }
                    if !model.librarySavedSearches.isEmpty { Divider() }
                    Button("Save Current Filters…") { model.promptToSaveLibraryView() }
                    if let selected = model.selectedLibrarySavedSearchID {
                        if let saved = model.librarySavedSearches.first(where: { $0.id == selected }) {
                            Button("Rename Selected Smart Collection…") { promptToRenameSmartCollection(saved) }
                        }
                        Button("Delete Selected Smart Collection", role: .destructive) { model.deleteSmartCollection(selected) }
                    }
                } label: {
                    Label(model.librarySavedSearches.first(where: { $0.id == model.selectedLibrarySavedSearchID })?.name ?? "Smart Views", systemImage: "sparkle.magnifyingglass")
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .accessibilityIdentifier("LibrarySmartViewsMenu")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            VStack(spacing: 6) {
                TextField("Search transcript content", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.searchLibrary() }
                    .onChange(of: model.searchText) { _, _ in model.scheduleSearch() }
                    .accessibilityIdentifier("LibraryContentSearchField")
                TextField("Filter content by speaker", text: $model.speakerSearch)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: model.speakerSearch) { _, _ in model.scheduleSearch() }
                    .accessibilityIdentifier("LibrarySpeakerSearchField")
            }
            .padding(.horizontal, 12).padding(.bottom, 10)

            List(selection: $model.selectedLibraryIDs) {
                if !model.searchText.isEmpty || !model.speakerSearch.isEmpty {
                    Section("Content Results") {
                        ForEach(model.searchResults) { result in
                            Button { model.selectSearchResult(result) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(result.title).font(.headline).lineLimit(1)
                                    Text(result.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("LibrarySearchResult-\(result.id)")
                        }
                    }
                }
                Section(model.libraryView.title) {
                    ForEach(model.library) { item in
                        HStack(spacing: 8) {
                            if item.isPinned { Image(systemName: "pin.fill").foregroundStyle(.orange) }
                            Image(systemName: item.isFavorite ? "star.fill" : "waveform")
                                .foregroundStyle(item.isFavorite ? .yellow : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                if model.renamingLibraryID == item.id {
                                    TextField("Library name", text: $model.libraryRenameDraft)
                                        .textFieldStyle(.plain).focused($isLibraryRenameFocused)
                                        .onSubmit { model.commitLibraryRename() }
                                        .onExitCommand { model.cancelLibraryRename() }
                                        .onAppear { isLibraryRenameFocused = true }
                                        .accessibilityIdentifier("LibraryRenameField")
                                } else {
                                    Text(item.title).lineLimit(1)
                                }
                                let organizationLabels = item.collectionNames.map { "▸ \($0)" } + item.tags.map { "#\($0)" }
                                Text(organizationLabels.isEmpty
                                    ? (item.speakerNames.isEmpty ? item.sourceFilename : item.speakerNames.joined(separator: ", "))
                                    : organizationLabels.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(item.workflowStatus.title).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if item.trashedAt != nil { Image(systemName: "trash").foregroundStyle(.secondary) }
                        }
                        .padding(.vertical, 2).tag(item.id).contentShape(Rectangle())
                        .onTapGesture(count: 2) { if model.libraryView != .trash { model.selectTranscript(item.id) } }
                        .contextMenu { libraryActions(for: item) }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(item.title), \(item.isFavorite ? "favorite, " : "")\(item.sourceFilename)")
                        .accessibilityIdentifier("LibraryEntry-\(item.id.uuidString)")
                    }
                }
            }
            .listStyle(.sidebar)

            libraryFooter
            if !model.batchJobs.isEmpty { batchQueue }
        }
        .background(.bar)
        .simultaneousGesture(TapGesture().onEnded { model.activateUndoContext(.library) })
    }

    private var librarySortMenu: some View {
        Menu {
            Picker("Sort By", selection: $model.librarySort.field) {
                Text("Name").tag(LibrarySortField.name)
                Text("Date Created").tag(LibrarySortField.createdAt)
                Text("Date Modified").tag(LibrarySortField.updatedAt)
                Text("Duration").tag(LibrarySortField.duration)
                Text("Language").tag(LibrarySortField.language)
                Text("Speaker Count").tag(LibrarySortField.speakerCount)
                Text("Audio Size").tag(LibrarySortField.audioSize)
                Text("Recently Opened").tag(LibrarySortField.lastOpenedAt)
            }
            Picker("Direction", selection: $model.librarySort.direction) {
                Text("Ascending").tag(LibrarySortDirection.ascending)
                Text("Descending").tag(LibrarySortDirection.descending)
            }
        } label: { Image(systemName: "arrow.up.arrow.down") }
        .menuStyle(.borderlessButton)
        .accessibilityLabel("Sort Library")
        .accessibilityIdentifier("LibrarySortMenu")
    }

    @ViewBuilder private var libraryFooter: some View {
        HStack(spacing: 8) {
            if model.libraryView == .trash {
                Button("Restore") { model.restoreLibrarySelection() }
                    .disabled(model.selectedLibraryIDs.isEmpty)
                    .accessibilityIdentifier("RestoreLibraryEntries")
                Spacer()
                Button("Empty Trash") { model.emptyLibraryTrash() }
                    .disabled(model.library.isEmpty)
                    .accessibilityIdentifier("EmptyLibraryTrash")
            } else {
                Button("Open") { if let id = model.selectedLibraryIDs.first { model.selectTranscript(id) } }
                    .disabled(model.selectedLibraryIDs.count != 1)
                    .accessibilityIdentifier("OpenLibraryEntry")
                Menu { librarySelectionActions } label: { Label("Library Actions", systemImage: "ellipsis.circle") }
                    .disabled(model.selectedLibraryIDs.isEmpty)
                    .accessibilityIdentifier("LibraryActionsMenu")
                Spacer()
                if model.currentDocument != nil {
                    Button("Close") { model.closeCurrentEntry() }.accessibilityIdentifier("CloseLibraryEntry")
                }
            }
        }
        .controlSize(.small).padding(.horizontal, 12).padding(.vertical, 8).background(.bar)
    }

    @ViewBuilder private var librarySelectionActions: some View {
        if model.libraryView == .trash {
            Button("Restore") { model.restoreLibrarySelection() }
            Button("Delete Permanently…", role: .destructive) { model.deleteLibrarySelectionPermanently() }
        } else {
            Button("Open") { if let id = model.selectedLibraryIDs.first { model.selectTranscript(id) } }
                .disabled(model.selectedLibraryIDs.count != 1)
            Button("Rename") { if let id = model.selectedLibraryIDs.first { model.beginLibraryRename(id) } }
                .disabled(model.selectedLibraryIDs.count != 1)
                .accessibilityIdentifier("RenameLibraryEntry")
            Button("Duplicate") { model.duplicateLibrarySelection() }
                .accessibilityIdentifier("DuplicateLibraryEntries")
            Button("Favorite / Unfavorite") { model.toggleFavoriteForLibrarySelection() }
                .accessibilityIdentifier("ToggleFavoriteLibraryEntries")
            Button("Pin / Unpin") { model.togglePinnedForLibrarySelection() }
            Button("Organize Selection…") { presentLibraryOrganizer(Array(model.selectedLibraryIDs)) }
                .accessibilityIdentifier("OrganizeLibraryEntries")
            Divider()
            Button("Export…") { model.exportLibrarySelection() }
                .accessibilityIdentifier("ExportLibraryEntries")
            Button("Get Info") { if let id = model.selectedLibraryIDs.first { model.showLibraryInfo(id) } }
                .disabled(model.selectedLibraryIDs.count != 1)
                .accessibilityIdentifier("GetLibraryEntryInfo")
            Button("Reveal Managed Audio") { if let id = model.selectedLibraryIDs.first { model.revealManagedAudio(id) } }
                .disabled(model.selectedLibraryIDs.count != 1)
                .accessibilityIdentifier("RevealManagedAudio")
            Divider()
            Button("Move to Trash", role: .destructive) { model.moveLibrarySelectionToTrash() }
                .accessibilityIdentifier("TrashLibraryEntries")
        }
    }

    @ViewBuilder private func libraryActions(for item: TranscriptSummary) -> some View {
        if model.libraryView == .trash {
            Button("Restore") { model.selectedLibraryIDs = [item.id]; model.restoreLibrarySelection() }
            Button("Delete Permanently…", role: .destructive) { model.selectedLibraryIDs = [item.id]; model.deleteLibrarySelectionPermanently() }
        } else {
            Button("Open") { model.selectTranscript(item.id) }
            Button("Rename") { model.beginLibraryRename(item.id) }
            Button("Duplicate") { model.selectedLibraryIDs = [item.id]; model.duplicateLibrarySelection() }
            Button(item.isFavorite ? "Unfavorite" : "Favorite") { model.selectedLibraryIDs = [item.id]; model.toggleFavoriteForLibrarySelection() }
            Button(item.isPinned ? "Unpin" : "Pin") { model.selectedLibraryIDs = [item.id]; model.togglePinnedForLibrarySelection() }
            Button("Organize…") { presentLibraryOrganizer([item.id]) }
            Divider()
            Button("Export…") { model.selectedLibraryIDs = [item.id]; model.exportLibrarySelection() }
            Button("Get Info") { model.showLibraryInfo(item.id) }
            Button("Reveal Managed Audio") { model.revealManagedAudio(item.id) }.disabled(!item.hasManagedAudio)
            Divider()
            Button("Move to Trash", role: .destructive) { model.selectedLibraryIDs = [item.id]; model.moveLibrarySelectionToTrash() }
        }
    }

    private func presentLibraryOrganizer(_ ids: [UUID]) {
        libraryOrganizerIDs = ids
        showLibraryOrganizer = true
    }

    private func promptForCollection() {
        let alert = NSAlert()
        alert.messageText = "New Library Collection"
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "Collection name"
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.createLibraryCollection(named: field.stringValue)
    }

    private func promptToRenameSmartCollection(_ saved: LibrarySavedSearch) {
        let alert = NSAlert()
        alert.messageText = "Rename Smart Collection"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = saved.name
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.renameSmartCollection(saved.id, to: field.stringValue)
    }

    private var batchQueue: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Batch Queue", systemImage: "tray.full").font(.headline)
                Spacer()
                if model.batchJobs.contains(where: { $0.state == .interrupted }) {
                    Button("Resume Pending") { model.resumeInterruptedBatch() }
                        .controlSize(.small)
                        .accessibilityIdentifier("ResumeInterruptedBatch")
                }
                Button("Cancel Queue") { model.cancelBatch() }
                    .controlSize(.small)
                    .disabled(!model.batchJobs.contains { [.queued, .inspecting, .decoding, .transcribing].contains($0.state) })
            }
            Text("Runs one recording at a time. Pending jobs are saved on this Mac and can be resumed after a restart.")
                .font(.caption2).foregroundStyle(.secondary)
            ForEach(model.batchJobs) { job in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(job.displayName).font(.caption).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(job.error ?? job.state.label)
                            .font(.caption2)
                            .foregroundStyle(job.state == .failed ? .red : .secondary)
                            .lineLimit(1)
                            .accessibilityLabel("\(job.state.label), \(job.displayName)")
                    }
                    if job.state.isRunning || job.state == .queued {
                        ProgressView(value: job.progress)
                            .accessibilityLabel("Progress for \(job.displayName)")
                            .accessibilityValue("\(Int(job.progress * 100)) percent")
                    }
                    HStack(spacing: 8) {
                        if job.state == .queued {
                            Button { model.moveBatchJob(job.id, by: -1) } label: { Image(systemName: "arrow.up") }
                                .disabled(!model.canMoveBatchJob(job.id, by: -1))
                                .accessibilityLabel("Move \(job.displayName) up")
                            Button { model.moveBatchJob(job.id, by: 1) } label: { Image(systemName: "arrow.down") }
                                .disabled(!model.canMoveBatchJob(job.id, by: 1))
                                .accessibilityLabel("Move \(job.displayName) down")
                            Button("Remove") { model.removeBatchJob(job.id) }
                        } else if [.inspecting, .decoding, .transcribing].contains(job.state) {
                            Button("Cancel") { model.cancelBatchJob(job.id) }
                        } else {
                            if job.state == .needsSource {
                                Button("Locate Source…") { model.locateSourceForBatchJob(job.id) }
                            } else if job.state == .failed || job.state == .cancelled || job.state == .interrupted {
                                Button("Retry") { model.retryBatchJob(job.id) }
                            }
                            Button("Remove") { model.removeBatchJob(job.id) }
                        }
                        Spacer(minLength: 0)
                    }
                    .buttonStyle(.borderless).controlSize(.mini)
                }
                .padding(.vertical, 3)
            }
        }
        .padding(12)
        .background(.regularMaterial)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Batch transcription queue")
    }

    @ViewBuilder private var workspace: some View {
        VStack(spacing: 0) {
            if let document = model.currentDocument {
                transcriptEditor(document)
            } else if let selection = model.selection {
                audioWorkspace(selection)
            } else {
                welcome
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .simultaneousGesture(TapGesture().onEnded { model.activateUndoContext(.document) })
    }

    private var welcome: some View {
        VStack(spacing: 22) {
            Spacer()
            Image("BrandIcon").resizable().frame(width: 76, height: 76)
            VStack(spacing: 7) {
                Text("Create a local transcript").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Choose a speech model, add a recording, then review and export your transcript.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 520)
            }
            HStack(spacing: 10) {
                if model.isModelInstalled {
                    Button("Import Audio…", systemImage: "waveform.badge.plus") { model.chooseAudio() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                } else {
                    Button("Choose Speech Model…", systemImage: "cpu") { showModels = true }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                Button("Open Project…", systemImage: "folder") { model.openProject() }
                    .controlSize(.large)
            }
            Text("Transcription stays on this Mac. A speech model needs an internet connection for its first download.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 560)
            VStack(alignment: .leading, spacing: 8) {
                Label("Choose a speech model; the default Base model is a good starting point.", systemImage: model.isModelInstalled ? "checkmark.circle.fill" : "1.circle")
                Label("Import or drop a recording. The original file is left unchanged.", systemImage: "2.circle")
                Label("Review the transcript, then save it in the local Library or export a copy.", systemImage: "3.circle")
            }
            .font(.callout)
            .frame(maxWidth: 560, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("First run: choose a speech model, import a recording, then review and save or export the transcript.")
            .accessibilityIdentifier("FirstRunGuide")
            dropZone
            Spacer()
        }
        .padding(36)
    }

    private func audioWorkspace(_ selection: AudioSelection) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                sourceHeader(title: selection.displayName, detail: selection.detail)
                AudioTimelineEditorView(model: model)
                    .frame(minHeight: 220, idealHeight: 300, maxHeight: 420)
                StudioRangePanel(
                    start: Binding(get: { model.rangeStart }, set: { model.setSelectedRange(start: $0, end: model.rangeEnd) }),
                    end: Binding(get: { model.rangeEnd }, set: { model.setSelectedRange(start: model.rangeStart, end: $0) }),
                    duration: selection.duration,
                    playbackTime: model.playbackTime,
                    waveformSamples: model.waveformSamples,
                    onInteractionEnded: { model.endUndoCoalescing() }
                )
                .accessibilityIdentifier("TimeRangeEditor")

                HStack(spacing: 12) {
                    if model.isModelInstalled {
                        Button("Transcribe Full Audio", systemImage: "text.bubble") { model.transcribe() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(!model.canTranscribe)
                            .help("Transcribe the complete recording. The selected range is for playback and editing.")
                            .accessibilityIdentifier("TranscribeButton")
                    } else {
                        Button("Choose Speech Model…", systemImage: "cpu") { showModels = true }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                    Button("Choose Different Audio…") { model.chooseAudio() }.controlSize(.large)
                }
                dropZone
            }
            .frame(maxWidth: 860)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("AudioReadyView")
    }

    private func transcriptEditor(_ document: TranscriptDocument) -> some View {
        VStack(spacing: 0) {
            if ["mov", "mp4"].contains(model.selection?.url.pathExtension.lowercased() ?? "") {
                VideoPlayer(player: model.player)
                    .frame(minHeight: 160, idealHeight: 220, maxHeight: 280)
            }

            AudioTimelineEditorView(model: model)
                .frame(minHeight: 220, idealHeight: 300, maxHeight: 420)

            VStack(alignment: .leading, spacing: 14) {
                sourceHeader(
                    title: document.title,
                    detail: "\(document.sourceFilename)  •  \(TranscriptFormatting.timestamp(document.duration))  •  \(document.segments.filter { !$0.isDeleted }.count) segments"
                )
                StudioRangePanel(
                    start: Binding(get: { model.rangeStart }, set: { model.setSelectedRange(start: $0, end: model.rangeEnd) }),
                    end: Binding(get: { model.rangeEnd }, set: { model.setSelectedRange(start: model.rangeStart, end: $0) }),
                    duration: document.duration,
                    playbackTime: model.playbackTime,
                    waveformSamples: model.waveformSamples,
                    onInteractionEnded: { model.endUndoCoalescing() }
                )
                .accessibilityIdentifier("TimeRangeEditor")
            }
            .padding(18)
            .background(.regularMaterial)

            transcriptTools(document)
            Divider()
            segmentList(document)
        }
    }

    private func sourceHeader(title: String, detail: String) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 38)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.bold()).lineLimit(1)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
        }
    }

    private func transcriptTools(_ document: TranscriptDocument) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                TextField("Find in transcript", text: $model.transcriptSearchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 180, idealWidth: 240, maxWidth: 320)
                    .layoutPriority(1)
                    .accessibilityIdentifier("TranscriptSearchField")
                    .onSubmit { model.selectNextTranscriptMatch() }
                Menu {
                    Toggle("Match Case", isOn: $model.transcriptSearchOptions.caseSensitive)
                    Toggle("Whole Words", isOn: $model.transcriptSearchOptions.wholeWord)
                    Picker("Search Text", selection: $model.transcriptSearchOptions.textScope) {
                        Text("Displayed Text").tag(TranscriptSearchTextScope.displayed)
                        Text("Original Transcript").tag(TranscriptSearchTextScope.original)
                        Text("Displayed and Original").tag(TranscriptSearchTextScope.both)
                    }
                    Divider()
                    Button("Insert Exact Phrase  \"…\"") { model.insertTranscriptSearchSyntax("\"\"") }
                    Button("Insert Wildcard  *") { model.insertTranscriptSearchSyntax("*") }
                    Button("Insert Single Character  ?") { model.insertTranscriptSearchSyntax("?") }
                    Button("Insert Exclusion  -") { model.insertTranscriptSearchSyntax("-") }
                    Button("Insert Alternative  OR") { model.insertTranscriptSearchSyntax("OR") }
                    Divider()
                    Text("Spaces mean AND · Backslash escapes syntax")
                } label: {
                    Label("Search Options", systemImage: "slider.horizontal.3")
                }
                .labelStyle(.iconOnly)
                .help("Search syntax and matching options")
                .accessibilityIdentifier("TranscriptSearchOptions")
                Text(model.transcriptMatchStatus)
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel(model.transcriptMatchStatus)
                    .accessibilityValue(model.transcriptMatchStatus)
                    .accessibilityIdentifier("TranscriptMatchStatus")
                Text("\(model.visibleTranscriptSegments.count) visible · \(model.transcriptFilterCounts.queryMatchedSegments) matching segments")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("TranscriptFilterResultCount")
                Button("Previous", systemImage: "chevron.up") { model.selectNextTranscriptMatch(reverse: true) }
                    .labelStyle(.iconOnly).disabled(model.transcriptMatches.isEmpty)
                    .keyboardShortcut(.return, modifiers: [.shift])
                    .accessibilityIdentifier("PreviousTranscriptMatch")
                Button("Next", systemImage: "chevron.down") { model.selectNextTranscriptMatch() }
                    .labelStyle(.iconOnly).disabled(model.transcriptMatches.isEmpty)
                    .keyboardShortcut(.return, modifiers: [])
                    .accessibilityIdentifier("NextTranscriptMatch")
                Spacer(minLength: 0)
            }
            HStack(spacing: 9) {
                Menu {
                    Section("Saved Presets") {
                        if model.transcriptFilterPresets.isEmpty {
                            Text("No saved presets")
                        } else {
                            ForEach(model.transcriptFilterPresets) { preset in
                                Button(preset.name) { model.applyTranscriptFilterPreset(preset) }
                            }
                            Menu("Remove Preset") {
                                ForEach(model.transcriptFilterPresets) { preset in
                                    Button(preset.name, role: .destructive) {
                                        model.deleteTranscriptFilterPreset(preset.id)
                                    }
                                }
                            }
                        }
                        Button("Save Current Filters…") { showTranscriptFilterPresetSheet = true }
                    }
                    Divider()
                    Section("Status") {
                        Picker("Status", selection: $model.transcriptFilterState.status) {
                            Text("All Segments (\(model.transcriptFilterCounts.queryMatchedSegments))").tag(TranscriptFilterStatus.all)
                            Text("Active Only (\(model.transcriptFilterCounts.activeSegments))").tag(TranscriptFilterStatus.active)
                            Text("Deleted Only (\(model.transcriptFilterCounts.deletedSegments))").tag(TranscriptFilterStatus.deleted)
                        }
                    }
                    Section("Include Speakers") {
                        ForEach(document.speakers) { speaker in
                            Button {
                                model.toggleTranscriptSpeakerFilter(speaker.id)
                            } label: {
                                Label("\(speaker.name) (\(model.transcriptFilterCounts.speakers[speaker.id, default: 0]))", systemImage: model.transcriptFilterState.speakerIDs.contains(speaker.id) ? "checkmark" : "person")
                            }
                        }
                        Toggle("Unassigned (\(model.transcriptFilterCounts.unassignedSpeaker))", isOn: $model.transcriptFilterState.includesUnassignedSpeaker)
                    }
                    Section("Exclude Speakers") {
                        ForEach(document.speakers) { speaker in
                            Button {
                                model.toggleExcludedTranscriptSpeakerFilter(speaker.id)
                            } label: {
                                Label("\(speaker.name) (\(model.transcriptFilterCounts.speakers[speaker.id, default: 0]))", systemImage: model.transcriptFilterState.excludedSpeakerIDs.contains(speaker.id) ? "checkmark" : "person.crop.circle.badge.xmark")
                            }
                        }
                    }
                    Section("Flags") {
                        Toggle("Favorites Only (\(model.transcriptFilterCounts.favorites))", isOn: $model.transcriptFilterState.favoritesOnly)
                        Toggle("Overlapping Speech Only (\(model.transcriptFilterCounts.overlappingSpeech))", isOn: $model.transcriptFilterState.overlappingSpeechOnly)
                        Toggle("Approximate Timing Only (\(model.transcriptFilterCounts.approximateTiming))", isOn: $model.transcriptFilterState.approximateTimingOnly)
                        Toggle("Hidden Fillers (\(model.transcriptFilterCounts.hiddenFillers))", isOn: $model.transcriptFilterState.hiddenFillersOnly)
                        Toggle("Missing Word Timing (\(model.transcriptFilterCounts.missingWordTiming))", isOn: $model.transcriptFilterState.missingWordTimingOnly)
                        Toggle("Selected Time Range Only", isOn: $model.transcriptFilterState.selectedRangeOnly)
                    }
                    Section("Text Review") {
                        Picker("Edit State", selection: $model.transcriptFilterState.textEditStatus) {
                            Text("All Text (\(model.transcriptFilterCounts.queryMatchedSegments))").tag(TranscriptTextEditStatus.all)
                            Text("Edited (\(model.transcriptFilterCounts.editedText))").tag(TranscriptTextEditStatus.edited)
                            Text("Untouched (\(model.transcriptFilterCounts.uneditedText))").tag(TranscriptTextEditStatus.unedited)
                        }
                    }
                    Section("Time and Duration") {
                        Button {
                            showTranscriptRangeFilterPopover = true
                        } label: {
                            Label(transcriptRangeFilterLabel, systemImage: "clock")
                        }
                        .accessibilityIdentifier("TranscriptTimeRangeFilter")
                    }
                    Divider()
                    Text("Counts reflect the current search before filters.")
                    Button("Clear Filters") { model.resetTranscriptFilters() }
                        .disabled(model.activeTranscriptFilterCount == 0)
                } label: {
                    Label(model.activeTranscriptFilterCount == 0 ? "Filter" : "Filter (\(model.activeTranscriptFilterCount))", systemImage: "line.3.horizontal.decrease.circle")
                }
                .accessibilityIdentifier("TranscriptFilterMenu")
                Menu {
                    Picker("Sort By", selection: $model.transcriptSortDescriptor.field) {
                        Text("Time").tag(TranscriptSortField.time)
                        Text("Speaker").tag(TranscriptSortField.speaker)
                        Text("Duration").tag(TranscriptSortField.duration)
                        Text("Favorite").tag(TranscriptSortField.favorite)
                    }
                    Toggle("Ascending", isOn: $model.transcriptSortDescriptor.ascending)
                    Divider()
                    Button("Reset Sort") { model.resetTranscriptSort() }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .accessibilityIdentifier("TranscriptSortMenu")
                Spacer(minLength: 0)
                Menu("Edit Segments") {
                    Button("Merge Selected") { model.mergeSelectedSegments() }.disabled(model.selectedSegmentIDs.count < 2)
                    Button("Split Selected at Midpoint") { model.splitSelectedSegment() }.disabled(model.selectedSegmentIDs.count != 1)
                    Divider()
                    Button("Delete Selected") { model.deleteSelectedSegments() }.disabled(model.selectedSegmentIDs.isEmpty)
                    Button("Restore Selected") { model.restoreSelectedSegments() }.disabled(model.selectedSegmentIDs.isEmpty)
                }
                Menu("Assign Speaker") {
                    Button("Unassigned") { model.assignSpeaker(nil) }
                    ForEach(document.speakers) { speaker in Button(speaker.name) { model.assignSpeaker(speaker.id) } }
                    Divider()
                    Button("Add Speaker") { model.addSpeaker() }
                }
                .disabled(model.selectedSegmentIDs.isEmpty)
            }
            if let document = model.currentDocument, model.activeTranscriptFilterCount > 0 {
                transcriptFilterChips(document)
            }
            if let error = model.transcriptQueryError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("TranscriptSearchError")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .popover(isPresented: $showTranscriptRangeFilterPopover, arrowEdge: .bottom) {
            TranscriptRangeFilterPopover(model: model)
                .frame(width: 350)
                .padding(16)
        }
    }

    private var transcriptRangeFilterLabel: String {
        let filter = model.transcriptFilterState
        if let range = filter.timeRange {
            return "Time \(TranscriptFormatting.timestamp(range.start))–\(TranscriptFormatting.timestamp(range.end))…"
        }
        if filter.minimumDuration != nil || filter.maximumDuration != nil { return "Edit Time and Duration…" }
        return "Set Time and Duration…"
    }

    @ViewBuilder
    private func transcriptFilterChips(_ document: TranscriptDocument) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(document.speakers.filter { model.transcriptFilterState.speakerIDs.contains($0.id) }) { speaker in
                    transcriptFilterChip("Include \(speaker.name)") { model.toggleTranscriptSpeakerFilter(speaker.id) }
                }
                ForEach(document.speakers.filter { model.transcriptFilterState.excludedSpeakerIDs.contains($0.id) }) { speaker in
                    transcriptFilterChip("Exclude \(speaker.name)") { model.toggleExcludedTranscriptSpeakerFilter(speaker.id) }
                }
                if model.transcriptFilterState.includesUnassignedSpeaker {
                    transcriptFilterChip("Unassigned") { model.transcriptFilterState.includesUnassignedSpeaker = false }
                }
                if model.transcriptFilterState.status != .all {
                    let status = model.transcriptFilterState.status
                    transcriptFilterChip(status == .active ? "Active Only" : "Deleted Only") {
                        model.transcriptFilterState.status = .all
                    }
                }
                if model.transcriptFilterState.favoritesOnly {
                    transcriptFilterChip("Favorites") { model.transcriptFilterState.favoritesOnly = false }
                }
                if model.transcriptFilterState.overlappingSpeechOnly {
                    transcriptFilterChip("Overlapping") { model.transcriptFilterState.overlappingSpeechOnly = false }
                }
                if model.transcriptFilterState.approximateTimingOnly {
                    transcriptFilterChip("Approximate Timing") { model.transcriptFilterState.approximateTimingOnly = false }
                }
                if model.transcriptFilterState.hiddenFillersOnly {
                    transcriptFilterChip("Hidden Fillers") { model.transcriptFilterState.hiddenFillersOnly = false }
                }
                if model.transcriptFilterState.missingWordTimingOnly {
                    transcriptFilterChip("Missing Word Timing") { model.transcriptFilterState.missingWordTimingOnly = false }
                }
                if model.transcriptFilterState.selectedRangeOnly {
                    transcriptFilterChip("Selected Range") { model.transcriptFilterState.selectedRangeOnly = false }
                }
                if model.transcriptFilterState.timeRange != nil || model.transcriptFilterState.minimumDuration != nil || model.transcriptFilterState.maximumDuration != nil {
                    transcriptFilterChip("Time / Duration") {
                        model.setTranscriptRangeAndDurationFilters(timeRange: nil, minimumDuration: nil, maximumDuration: nil)
                    }
                }
                if model.transcriptFilterState.textEditStatus != .all {
                    transcriptFilterChip(model.transcriptFilterState.textEditStatus == .edited ? "Edited Text" : "Untouched Text") {
                        model.transcriptFilterState.textEditStatus = .all
                    }
                }
            }
            .padding(.horizontal, 14)
        }
        .scrollIndicators(.hidden)
        .frame(height: 28)
    }

    private func transcriptFilterChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "xmark.circle.fill")
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove filter: \(title)")
    }

    private func segmentList(_ document: TranscriptDocument) -> some View {
        let matchingIDs = Set(model.transcriptMatches.map(\.segmentID))
        return ScrollViewReader { proxy in
            List(selection: $model.selectedSegmentIDs) {
                ForEach(model.visibleTranscriptSegments) { segment in
                HStack(alignment: .top, spacing: 12) {
                    if !model.compactMode {
                        Text(TranscriptFormatting.timestamp(segment.start))
                            .font(.caption.monospacedDigit()).frame(width: 72, alignment: .leading)
                    }
                    let speakerNeedsReview = segment.speakerID == nil && segment.speakerAssignmentConfidence != nil
                    Text(speakerNeedsReview ? "Review" : document.speakers.first(where: { $0.id == segment.speakerID })?.name ?? "—")
                        .font(.subheadline).frame(width: 90, alignment: .leading)
                        .foregroundStyle(speakerNeedsReview ? Color.orange : Color.secondary)
                        .help(speakerNeedsReview ? "Speaker timing was ambiguous. Assign a speaker or leave this segment unassigned." : "")
                    if segment.transcriptionNeedsReview {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help("The repeated transcript could not be corrected confidently. Review this text against the audio.")
                            .accessibilityLabel("Transcript needs review")
                    }
                    if let match = model.activeTranscriptMatch,
                       match.segmentID == segment.id,
                       match.source == .displayed || segment.editedText == segment.rawText {
                        ActiveMatchTextField(
                            text: Binding(
                                get: { segment.editedText },
                                set: { model.updateSegment(id: segment.id, text: $0) }
                            ),
                            selectedRange: NSRange(location: match.location, length: match.length),
                            onEditingEnded: { model.endUndoCoalescing() }
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("ActiveTranscriptMatchEditor")
                    } else {
                        TextField("Transcript segment", text: Binding(
                            get: { segment.editedText },
                            set: { model.updateSegment(id: segment.id, text: $0) }
                        ), axis: .vertical)
                        .textFieldStyle(.plain)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onSubmit { model.endUndoCoalescing() }
                        .accessibilityIdentifier("TranscriptSegmentEditor-\(segment.id.uuidString)")
                    }
                    Button { model.toggleFavorite(segment.id) } label: {
                        Image(systemName: segment.isFavorite ? "star.fill" : "star")
                            .foregroundStyle(segment.isFavorite ? .yellow : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(segment.isFavorite ? "Remove favorite" : "Favorite segment")
                    if segment.hasOverlappingSpeech { Image(systemName: "person.2.wave.2").help("Overlapping speech") }
                }
                .padding(.vertical, 4)
                .tag(segment.id)
                .opacity(segment.isDeleted ? 0.45 : 1)
                .id(segment.id)
                .accessibilityIdentifier("TranscriptSegment-\(segment.id.uuidString)")
                .accessibilityHint("Double-click to move the player to \(TranscriptFormatting.timestamp(segment.start))")
                .listRowBackground(rowBackground(segment, isMatch: matchingIDs.contains(segment.id)))
                .contentShape(Rectangle())
                .highPriorityGesture(
                    TapGesture(count: 2).onEnded { model.seek(to: segment.start) }
                )
                .contextMenu {
                    Button("Play from Here") { model.seek(to: segment.start); model.playPause() }
                    Button("Copy Segment") { model.selectedSegmentIDs = [segment.id]; model.copySelectedSegments() }
                }
                }
            }
            .listStyle(.inset)
            .overlay {
                if model.visibleTranscriptSegments.isEmpty && model.transcriptQueryError == nil {
                    ContentUnavailableView("No Matching Segments", systemImage: "text.magnifyingglass")
                }
            }
            .onChange(of: model.activeTranscriptMatch) { _, match in
                guard let match else { return }
                withAnimation(.easeInOut(duration: 0.18)) { proxy.scrollTo(match.segmentID, anchor: .center) }
            }
        }
    }

    private func rowBackground(_ segment: TranscriptSegment, isMatch: Bool) -> Color {
        if isMatch {
            return .yellow.opacity(0.16)
        }
        if model.playbackTime >= segment.start && model.playbackTime < segment.end {
            return .accentColor.opacity(0.11)
        }
        return .clear
    }

    private var inspector: some View {
        Form {
            AudioStudioInspector(model: model)
            Section("Transcription") {
                LabeledContent("Model") {
                    Button(model.selectedModel?.shortName ?? "Choose…") { showModels = true }
                        .accessibilityIdentifier("ModelsButton")
                }
                Picker("Language", selection: Binding(get: { model.language }, set: { model.setLanguage($0) })) {
                    ForEach(LanguageOption.allCases) { Text($0.title).tag($0) }
                }
                Picker("Preset", selection: Binding(get: { model.decodingPreset }, set: { model.applyPreset($0) })) {
                    ForEach(DecodingPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Timestamps", selection: Binding(get: { model.timestampGranularity }, set: { model.setTimestampGranularity($0) })) {
                    Text("None").tag(TimestampGranularity.none)
                    Text("Segment").tag(TimestampGranularity.segment)
                    Text("Word").tag(TimestampGranularity.word)
                        .disabled(model.selectedModel?.supportsWordTimestamps != true)
                }
                Picker("Audio channel", selection: Binding(
                    get: { model.audioInputChannel },
                    set: { model.setAudioInputChannel($0) }
                )) {
                    ForEach(AudioInputChannel.allCases) { channel in
                        Text(channel.title).tag(channel)
                    }
                }
                .disabled(model.selection?.channelCount != 2)
                .help("Use the mix normally, or isolate a voice recorded on the left or right stereo channel.")
                Toggle("Detect speakers", isOn: Binding(get: { model.diarizationEnabled }, set: { model.setDiarizationEnabled($0) }))
                    .accessibilityIdentifier("detect-speakers-toggle")
                Picker("Speaker separation", selection: Binding(
                    get: { model.diarizationSensitivity },
                    set: { model.setDiarizationSensitivity($0) }
                )) {
                    ForEach(DiarizationSensitivity.allCases) { sensitivity in
                        Text(sensitivity.title).tag(sensitivity)
                    }
                }
                .accessibilityIdentifier("speaker-separation-picker")
                .disabled(!model.diarizationEnabled || model.selectedModel?.engine == .nemotron)
                .help("Choose whether local clustering should favor fewer or more speaker groups.")
                Button("Advanced Decoding…") { showAdvanced = true }
                    .disabled(model.selectedModel?.supportsAdvancedDecoding != true)
                    .popover(isPresented: $showAdvanced) { advancedInspector.padding().frame(width: 360) }
            }

            Section("Editing") {
                Toggle("Compact transcript", isOn: $model.compactMode)
                Toggle("Hide filler words", isOn: Binding(get: { model.hideFillers }, set: { model.setFillersHidden($0) }))
                Button("Manage Speakers…") { showSpeakers = true }
                    .disabled(model.currentDocument == nil)
                    .popover(isPresented: $showSpeakers) {
                        if let document = model.currentDocument { speakerInspector(document).padding().frame(width: 380) }
                    }
            }

            Section("Output") {
                Button("Copy Selected Segments") { model.copySelectedSegments() }
                    .disabled(model.selectedSegmentIDs.isEmpty)
                Button("Copy for LM Studio") { model.copyDocumentForLMStudio() }
                    .disabled(model.currentDocument == nil)
                Button("Export Transcript…") { model.exportDocument() }
                    .disabled(model.currentDocument == nil)
                Button(model.currentProjectURL == nil ? "Save Project…" : "Save Project") { model.saveProject() }
                    .disabled(model.currentDocument == nil || model.isProjectSaving)
                    .accessibilityIdentifier("SaveProjectButton")
            }
        }
        .formStyle(.grouped)
    }

    @ToolbarContentBuilder private var studioToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button(model.undoMenuTitle, systemImage: "arrow.uturn.backward") { model.undo() }
                .labelStyle(.iconOnly)
                .disabled(!model.canUndo)
                .help(model.undoMenuTitle)
                .accessibilityIdentifier("UndoToolbarButton")
            Button(model.redoMenuTitle, systemImage: "arrow.uturn.forward") { model.redo() }
                .labelStyle(.iconOnly)
                .disabled(!model.canRedo)
                .help(model.redoMenuTitle)
                .accessibilityIdentifier("RedoToolbarButton")
            Divider()
            Button("Import Audio", systemImage: "waveform.badge.plus") { model.chooseAudio() }
                .accessibilityIdentifier("ImportAudioButton")
            Button(model.isRecording ? "Stop Recording" : "Record", systemImage: model.isRecording ? "stop.circle.fill" : "mic") {
                model.toggleRecording()
            }
            .tint(model.isRecording ? .red : nil)
            .accessibilityIdentifier("RecordButton")
            if model.selection != nil, model.isModelInstalled {
                Button("Transcribe Full Audio", systemImage: "text.bubble.fill") { model.transcribe() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canTranscribe)
                    .help("Transcribe the complete recording. The selected range is for playback and editing.")
                    .accessibilityIdentifier("TranscribeButton")
            }
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Import Transcript…") { model.importTranscriptFile() }
                Button("Import from YouTube…") { model.importYouTube() }
                Divider()
                Button("Choose Speech Model…") { showModels = true }
                Button("Privacy & Storage…") { showPrivacyStorage = true }
                    .accessibilityIdentifier("PrivacyStorageMenuItem")
                Button("Library Storage & Backup…") {
                    model.refreshLibraryStorage()
                    showLibraryStorage = true
                }
                    .accessibilityIdentifier("LibraryStorageMenuItem")
                Divider()
                if model.isWatchingImportFolder {
                    Button("Stop Watching \(model.watchedImportFolderName ?? "Folder")") { model.stopWatchingImportFolder() }
                        .accessibilityIdentifier("StopWatchingImportFolder")
                } else {
                    Button("Watch Import Folder…") { model.chooseWatchedImportFolder() }
                        .accessibilityIdentifier("WatchImportFolder")
                }
                if model.isBusy { Button("Cancel Current Operation") { model.cancelWork() } }
            }
        }
    }

    private var transportBar: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(spacing: 5) {
                HStack(spacing: 10) {
                    Button(model.isStudioPlaying || (model.player?.rate ?? 0) > 0 ? "Pause" : "Play", systemImage: model.isStudioPlaying || (model.player?.rate ?? 0) > 0 ? "pause.fill" : "play.fill") {
                        model.playPause()
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).font(.title3)
                    .accessibilityLabel(model.isStudioPlaying || (model.player?.rate ?? 0) > 0 ? "Pause playback" : "Play audio")
                    .disabled(model.selection == nil)
                    Text(TranscriptFormatting.timestamp(model.playbackTime))
                        .monospacedDigit().frame(width: 68, alignment: .trailing)
                    Slider(value: Binding(get: { model.playbackTime }, set: { model.seek(to: $0) }), in: 0...max(model.audioTimeline?.duration ?? model.selection?.duration ?? 0.01, 0.01))
                        .disabled(model.selection == nil)
                        .accessibilityLabel("Playback position")
                    Text(TranscriptFormatting.timestamp(model.audioTimeline?.duration ?? model.selection?.duration ?? 0))
                        .monospacedDigit().foregroundStyle(.secondary).frame(width: 68, alignment: .leading)
                    HStack(spacing: 7) {
                        Text("Speed").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $model.playbackSpeed, in: 0.5...3.0, step: 0.05)
                            .frame(minWidth: 100, maxWidth: 150)
                            .accessibilityLabel("Playback speed")
                            .accessibilityIdentifier("PlaybackSpeedSlider")
                        Text("\(model.playbackSpeed, specifier: "%.2g")×")
                            .monospacedDigit().frame(width: 42, alignment: .trailing)
                    }
                }
                HStack(spacing: 9) {
                    if model.isBusy { ProgressView(value: model.progress).frame(width: 90) }
                    if model.isLibraryOperationInProgress {
                        ProgressView(value: model.libraryOperationProgress).frame(width: 90)
                        Button("Cancel Library Operation", systemImage: "xmark.circle") { model.cancelLibraryOperation() }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("CancelLibraryOperation")
                    }
                    if model.isProjectSaving { ProgressView().controlSize(.small).accessibilityLabel("Saving project") }
                    Image(systemName: model.errorMessage == nil ? "checkmark.circle" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.errorMessage == nil ? Color.secondary : Color.red)
                    Text(model.errorMessage ?? model.statusMessage)
                        .font(.caption).foregroundStyle(model.errorMessage == nil ? Color.secondary : Color.red).lineLimit(1)
                    Spacer(minLength: 0)
                    if model.isProjectDirty { Text("Unsaved").font(.caption).foregroundStyle(.secondary) }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 7).background(.bar)
        }
    }

    private var dropZone: some View {
        Label("Drop audio or video files here", systemImage: "square.and.arrow.down")
            .font(.headline).foregroundStyle(isDropTarget ? Color.accentColor : Color.secondary)
            .frame(maxWidth: 560, minHeight: 82)
            .background(.secondary.opacity(isDropTarget ? 0.14 : 0.07), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isDropTarget ? Color.accentColor : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])))
            .contentShape(Rectangle())
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTarget) { model.receiveDrop($0) }
            .accessibilityIdentifier("AudioDropZone")
    }

    @ViewBuilder private var dropOverlay: some View {
        if isDropTarget {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                .padding(7).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private var advancedInspector: some View {
        Form {
            Picker("Strategy", selection: decodingBinding(\.strategy)) {
                Text("Greedy").tag(DecodingStrategy.greedy)
                Text("Beam search").tag(DecodingStrategy.beam)
            }
            Stepper("Beam size: \(model.decodingOptions.beamSize)", value: decodingBinding(\.beamSize), in: 1...10)
            Stepper("Greedy best-of: \(model.decodingOptions.greedyBestOf)", value: decodingBinding(\.greedyBestOf), in: 1...10)
            LabeledContent("Temperature") { TextField("", value: decodingBinding(\.temperature), format: .number).frame(width: 80) }
            LabeledContent("No-speech threshold") { TextField("", value: decodingBinding(\.noSpeechThreshold), format: .number).frame(width: 80) }
            TextField("Initial prompt", text: Binding(get: { model.decodingOptions.initialPrompt ?? "" }, set: {
                var options = model.decodingOptions
                options.initialPrompt = $0.isEmpty ? nil : $0
                model.setDecodingOptions(options)
            }))
            .onSubmit { model.endUndoCoalescing() }
        }
    }

    private func decodingBinding<Value>(_ keyPath: WritableKeyPath<WhisperDecodingOptions, Value>) -> Binding<Value> {
        Binding(
            get: { model.decodingOptions[keyPath: keyPath] },
            set: {
                var options = model.decodingOptions
                options[keyPath: keyPath] = $0
                model.setDecodingOptions(options)
            }
        )
    }

    private func speakerInspector(_ document: TranscriptDocument) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("Speakers").font(.headline); Spacer(); Button("Add Speaker") { model.addSpeaker() } }
            if document.speakers.isEmpty { Text("Add speakers, then assign selected transcript segments.").foregroundStyle(.secondary) }
            ForEach(document.speakers) { speaker in
                HStack {
                    TextField("Speaker name", text: Binding(get: { speaker.name }, set: { model.renameSpeaker(speaker.id, name: $0) }))
                        .onSubmit { model.endUndoCoalescing() }
                    Menu("Merge") {
                        ForEach(document.speakers.filter { $0.id != speaker.id }) { destination in
                            Button(destination.name) { model.mergeSpeaker(speaker.id, into: destination.id) }
                        }
                    }
                }
            }
        }
    }
}

private struct LibraryInfoView: View {
    @ObservedObject var model: AppModel
    let details: LibraryDetails
    @Environment(\.dismiss) private var dismiss
    @State private var metadata: LibraryEntryMetadata
    @State private var selectedTagIDs: Set<UUID>
    @State private var selectedCollectionIDs: Set<UUID>
    @State private var customKey = ""
    @State private var customValue = ""
    @State private var newTagName = ""

    init(model: AppModel, details: LibraryDetails) {
        self.model = model
        self.details = details
        _metadata = State(initialValue: details.metadata)
        _selectedTagIDs = State(initialValue: Set(details.tags.map(\.id)))
        _selectedCollectionIDs = State(initialValue: Set(details.collections.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(details.name, systemImage: details.isFavorite ? "star.fill" : "waveform")
                    .font(.title2.bold())
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    model.updateLibraryMetadata(id: details.id, metadata: metadata, tagIDs: selectedTagIDs, collectionIDs: selectedCollectionIDs)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    GroupBox("Workflow") {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("Status", selection: $metadata.workflowStatus) {
                                ForEach(LibraryWorkflowStatus.allCases) { Text($0.title).tag($0) }
                            }
                            Toggle("Pin this entry", isOn: $metadata.isPinned)
                            TextEditor(text: $metadata.notes).frame(minHeight: 72)
                                .overlay(alignment: .topLeading) {
                                    if metadata.notes.isEmpty { Text("Session notes").foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false) }
                                }
                                .accessibilityIdentifier("LibraryEntryNotes")
                        }
                    }
                    GroupBox("Collections") {
                        if model.libraryCollections.isEmpty { Text("Create a collection from the Library sidebar.").foregroundStyle(.secondary) }
                        else {
                            ForEach(model.libraryCollections) { collection in
                                Toggle(collection.name, isOn: selectionBinding(collection.id, in: $selectedCollectionIDs))
                            }
                        }
                    }
                    GroupBox("Tags") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(model.libraryTags) { tag in
                                Toggle(tag.name, isOn: selectionBinding(tag.id, in: $selectedTagIDs))
                            }
                            HStack {
                                TextField("New tag", text: $newTagName)
                                Button("Add Tag") {
                                    model.createLibraryTag(named: newTagName)
                                    if let tag = model.libraryTags.first(where: { $0.name.caseInsensitiveCompare(newTagName.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }) {
                                        selectedTagIDs.insert(tag.id)
                                    }
                                    newTagName = ""
                                }
                                .disabled(newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                    GroupBox("Custom Metadata") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(metadata.customFields.keys.sorted(), id: \.self) { key in
                                HStack {
                                    Text(key).frame(width: 110, alignment: .leading)
                                    TextField("Value", text: Binding(
                                        get: { metadata.customFields[key] ?? "" },
                                        set: { metadata.customFields[key] = $0 }
                                    ))
                                    Button(role: .destructive) { metadata.customFields.removeValue(forKey: key) } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                            HStack {
                                TextField("Field", text: $customKey)
                                TextField("Value", text: $customValue)
                                Button("Add") {
                                    let key = customKey.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !key.isEmpty { metadata.customFields[key] = customValue }
                                    customKey = ""; customValue = ""
                                }
                                .disabled(customKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                    GroupBox("Recording") {
                        VStack(alignment: .leading, spacing: 5) {
                            LabeledContent("Source", value: details.sourceFilename)
                            LabeledContent("Duration", value: TranscriptFormatting.timestamp(details.duration))
                            LabeledContent("Created", value: details.createdAt.formatted(date: .long, time: .shortened))
                            LabeledContent("Modified", value: details.updatedAt.formatted(date: .long, time: .shortened))
                            LabeledContent("Language", value: details.detectedLanguage ?? "Not detected")
                            LabeledContent("Model", value: details.modelID)
                            LabeledContent("Speakers", value: details.speakerNames.isEmpty ? "None" : details.speakerNames.joined(separator: ", "))
                            LabeledContent("Segments", value: "\(details.segmentCount)")
                            LabeledContent("Audio Format", value: audioFormatLabel)
                            LabeledContent("Sample Rate", value: details.audioSampleRate.map { "\(Int($0)) Hz" } ?? "Unknown")
                            LabeledContent("Channels", value: details.audioChannels.map { String($0) } ?? "Unknown")
                            if let audioURL = details.audioURL {
                                LabeledContent("Managed Audio", value: audioURL.path)
                                if let audioSize = details.audioSize {
                                    LabeledContent("Audio Size", value: ByteCountFormatter.string(fromByteCount: audioSize, countStyle: .file))
                                }
                            } else { LabeledContent("Managed Audio", value: "Not available") }
                            LabeledContent("Other entries using this audio", value: "\(details.sharedAudioEntryCount)")
                            if !details.sharedAudioEntryNames.isEmpty {
                                LabeledContent("Shared With") {
                                    Text(details.sharedAudioEntryNames.joined(separator: ", "))
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            LabeledContent("Favorite", value: details.isFavorite ? "Yes" : "No")
                            if let lastOpenedAt = metadata.lastOpenedAt {
                                LabeledContent("Last Opened", value: lastOpenedAt.formatted(date: .long, time: .shortened))
                            }
                            if let trashedAt = details.trashedAt {
                                LabeledContent("Moved to Trash", value: trashedAt.formatted(date: .long, time: .shortened))
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 580, height: 680)
        .accessibilityIdentifier("LibraryInfoSheet")
    }

    private func selectionBinding(_ id: UUID, in selection: Binding<Set<UUID>>) -> Binding<Bool> {
        Binding(get: { selection.wrappedValue.contains(id) }, set: { isSelected in
            if isSelected { selection.wrappedValue.insert(id) } else { selection.wrappedValue.remove(id) }
        })
    }

    private var audioFormatLabel: String {
        let value = [details.audioCodec, details.audioBitDepth.map { "\($0)-bit" }].compactMap { $0 }.joined(separator: " · ")
        return value.isEmpty ? "Unknown" : value
    }
}

private struct LibraryOrganizerView: View {
    @ObservedObject var model: AppModel
    let ids: [UUID]
    @Environment(\.dismiss) private var dismiss
    @State private var collectionIDs: Set<UUID>
    @State private var tagIDs: Set<UUID>
    @State private var workflowStatus: LibraryWorkflowStatus = .inProgress
    @State private var applyStatus = false
    @State private var pinAction = "unchanged"
    @State private var renameTemplate = ""
    @State private var newCollectionName = ""
    @State private var newTagName = ""
    @State private var applyCustomField = false
    @State private var customFieldKey = ""
    @State private var customFieldValue = ""

    init(model: AppModel, ids: [UUID]) {
        self.model = model
        self.ids = ids
        let summaries = ids.compactMap { id in model.library.first(where: { $0.id == id }) }
        let commonCollections = summaries.dropFirst().reduce(Set(summaries.first?.collectionNames ?? [])) { $0.intersection($1.collectionNames) }
        let commonTags = summaries.dropFirst().reduce(Set(summaries.first?.tags ?? [])) { $0.intersection($1.tags) }
        _collectionIDs = State(initialValue: Set(model.libraryCollections.filter { commonCollections.contains($0.name) }.map(\.id)))
        _tagIDs = State(initialValue: Set(model.libraryTags.filter { commonTags.contains($0.name) }.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(ids.isEmpty ? "Manage Collections & Tags" : "Organize \(ids.count) \(ids.count == 1 ? "Entry" : "Entries")")
                .font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    GroupBox("Collections") {
                        VStack(alignment: .leading) {
                            ForEach(model.libraryCollections) { collection in
                                HStack {
                                    if ids.isEmpty { Text(collection.name); Spacer() }
                                    else { Toggle(collection.name, isOn: selectionBinding(collection.id, selection: $collectionIDs)) }
                                    Menu {
                                        Button("Rename…") { promptForRename(collection.name) { model.renameLibraryCollection(collection.id, to: $0) } }
                                        Button("Delete Collection…", role: .destructive) {
                                            confirmDelete("Delete Collection?", message: "Entries will remain in the Library, but this collection will be removed from them.") {
                                                model.deleteLibraryCollection(collection.id)
                                            }
                                        }
                                    } label: { Image(systemName: "ellipsis.circle") }
                                    .menuStyle(.borderlessButton)
                                    .accessibilityLabel("Manage collection \(collection.name)")
                                }
                            }
                            HStack {
                                TextField("New collection", text: $newCollectionName)
                                Button("Create") {
                                    let name = newCollectionName
                                    model.createLibraryCollection(named: name)
                                    if let collection = model.libraryCollections.first(where: { $0.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }) {
                                        collectionIDs.insert(collection.id)
                                    }
                                    newCollectionName = ""
                                }
                                .disabled(newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                    GroupBox("Tags") {
                        VStack(alignment: .leading) {
                            ForEach(model.libraryTags) { tag in
                                HStack {
                                    if ids.isEmpty { Text(tag.name); Spacer() }
                                    else { Toggle(tag.name, isOn: selectionBinding(tag.id, selection: $tagIDs)) }
                                    Menu {
                                        Button("Rename…") { promptForRename(tag.name) { model.renameLibraryTag(tag.id, to: $0) } }
                                        Button("Delete Tag…", role: .destructive) {
                                            confirmDelete("Delete Tag?", message: "Entries will remain in the Library, but this tag will be removed from them.") {
                                                model.deleteLibraryTag(tag.id)
                                            }
                                        }
                                    } label: { Image(systemName: "ellipsis.circle") }
                                    .menuStyle(.borderlessButton)
                                    .accessibilityLabel("Manage tag \(tag.name)")
                                }
                            }
                            HStack {
                                TextField("New tag", text: $newTagName)
                                Button("Create") {
                                    let name = newTagName
                                    model.createLibraryTag(named: name)
                                    if let tag = model.libraryTags.first(where: { $0.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }) {
                                        tagIDs.insert(tag.id)
                                    }
                                    newTagName = ""
                                }
                                .disabled(newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                    if !ids.isEmpty {
                        GroupBox("Workflow") {
                            VStack(alignment: .leading) {
                                Toggle("Set status", isOn: $applyStatus)
                                Picker("Status", selection: $workflowStatus) {
                                    ForEach(LibraryWorkflowStatus.allCases) { Text($0.title).tag($0) }
                                }
                                .disabled(!applyStatus)
                                Picker("Pinning", selection: $pinAction) {
                                    Text("Leave unchanged").tag("unchanged")
                                    Text("Pin entries").tag("pin")
                                    Text("Unpin entries").tag("unpin")
                                }
                            }
                        }
                        GroupBox("Custom Metadata") {
                            VStack(alignment: .leading, spacing: 6) {
                                Toggle("Apply a custom field to every selected entry", isOn: $applyCustomField)
                                TextField("Field name", text: $customFieldKey)
                                    .disabled(!applyCustomField)
                                TextField("Value (leave blank to remove)", text: $customFieldValue)
                                    .disabled(!applyCustomField || customFieldKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        GroupBox("Batch Rename") {
                            VStack(alignment: .leading, spacing: 4) {
                                TextField("Example: {name} — Take {index}", text: $renameTemplate)
                                Text("Tokens: {name}, {index}, {date}. Leave blank to keep current names.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button(ids.isEmpty ? "Done" : "Cancel") { dismiss() }
                Button("Apply to Selection") {
                    model.applyLibraryOrganization(
                        ids: ids, collectionIDs: collectionIDs, tagIDs: tagIDs,
                        workflowStatus: applyStatus ? workflowStatus : nil,
                        pinned: pinAction == "pin" ? true : pinAction == "unpin" ? false : nil,
                        renameTemplate: renameTemplate,
                        customFieldKey: applyCustomField ? customFieldKey : nil,
                        customFieldValue: applyCustomField ? customFieldValue : nil
                    )
                    dismiss()
                }
                .disabled(ids.isEmpty)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("ApplyLibraryOrganization")
            }
        }
        .padding(20)
        .frame(width: 520, height: 650)
        .accessibilityIdentifier("LibraryOrganizerSheet")
    }

    private func selectionBinding(_ id: UUID, selection: Binding<Set<UUID>>) -> Binding<Bool> {
        Binding(get: { selection.wrappedValue.contains(id) }, set: { isSelected in
            if isSelected { selection.wrappedValue.insert(id) } else { selection.wrappedValue.remove(id) }
        })
    }

    private func promptForRename(_ currentName: String, completion: (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Rename Library Label"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = currentName
        alert.accessoryView = field
        if alert.runModal() == .alertFirstButtonReturn { completion(field.stringValue) }
    }

    private func confirmDelete(_ title: String, message: String, completion: () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { completion() }
    }
}

private struct LibraryFilterPopover: View {
    @ObservedObject var model: AppModel
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Library Filters").font(.headline)
            Picker("Workflow", selection: Binding(get: { model.libraryWorkflowFilter }, set: { model.libraryWorkflowFilter = $0 })) {
                Text("Any Status").tag(Optional<LibraryWorkflowStatus>.none)
                ForEach(LibraryWorkflowStatus.allCases) { Text($0.title).tag(Optional($0)) }
            }
            TextField("Language", text: $model.libraryLanguageFilter)
            Picker("Tag", selection: $model.libraryTagFilter) {
                Text("Any Tag").tag(Optional<UUID>.none)
                ForEach(model.libraryTags) { tag in Text(tag.name).tag(Optional(tag.id)) }
            }
            .accessibilityIdentifier("LibraryTagFilter")
            HStack {
                TextField("Min seconds", text: $model.libraryMinimumDuration)
                TextField("Max seconds", text: $model.libraryMaximumDuration)
            }
            Picker("Managed Audio", selection: Binding(get: {
                model.libraryAudioAvailabilityFilter.map { $0 ? "available" : "missing" } ?? "any"
            }, set: { value in
                model.libraryAudioAvailabilityFilter = value == "available" ? true : value == "missing" ? false : nil
            })) {
                Text("Any").tag("any")
                Text("Linked").tag("available")
                Text("No Link").tag("missing")
            }
            HStack {
                Button("Clear") {
                    model.libraryWorkflowFilter = nil
                    model.libraryTagFilter = nil
                    model.libraryLanguageFilter = ""
                    model.libraryMinimumDuration = ""
                    model.libraryMaximumDuration = ""
                    model.libraryAudioAvailabilityFilter = nil
                    model.selectedLibraryCollectionID = nil
                    model.selectedLibrarySavedSearchID = nil
                    model.libraryFilterText = ""
                    model.searchText = ""
                    model.speakerSearch = ""
                }
                Spacer()
                Button("Save Smart Collection…", action: onSave)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

private struct LibraryStorageView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Library Storage & Backup").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if let summary = model.libraryStorageSummary {
                Form {
                    LabeledContent("Entries", value: "\(summary.entryCount)")
                    LabeledContent("In Trash", value: "\(summary.trashedEntryCount)")
                    LabeledContent("Managed Audio", value: ByteCountFormatter.string(fromByteCount: summary.managedAudioBytes, countStyle: .file))
                    LabeledContent("Audio Assets", value: "\(summary.assetCount)")
                    LabeledContent("Assets Shared by Entries", value: "\(summary.sharedAssetCount)")
                    LabeledContent("Missing Audio", value: "\(summary.missingAssetCount)")
                    LabeledContent("Unreferenced Files", value: "\(summary.orphanedAssetCount)")
                }
                .formStyle(.grouped)
            } else { ProgressView("Checking Library storage…") }
            GroupBox("Export Presets") {
                if model.libraryExportPresets.isEmpty {
                    Text("No saved export presets.").foregroundStyle(.secondary)
                } else {
                    ForEach(model.libraryExportPresets) { preset in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name)
                                Text("\(preset.format.rawValue.uppercased()) · \(preset.filenameTemplate)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) { model.deleteLibraryExportPreset(preset.id) } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete export preset \(preset.name)")
                        }
                    }
                }
            }
            HStack {
                Button("Refresh") { model.refreshLibraryStorage() }
                Button("Remove Unreferenced Audio…") { model.cleanupOrphanedLibraryAudio() }
                    .disabled((model.libraryStorageSummary?.orphanedAssetCount ?? 0) == 0 || !model.canManageLibraryStorage)
                Spacer()
                Button("Restore Backup…") { model.restoreLibraryBackup() }
                    .disabled(!model.canManageLibraryStorage)
                Button("Create Backup…") { model.backupLibrary() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canManageLibraryStorage)
            }
            if model.isLibraryOperationInProgress {
                ProgressView(value: model.libraryOperationProgress)
                    .accessibilityLabel("Library operation progress")
            }
            Text(model.statusMessage).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Text("Backups include the Library database, organization metadata, and managed audio. Restore adds independent copies and leaves current entries untouched.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 620, height: 620)
        .accessibilityIdentifier("LibraryStorageSheet")
    }
}

private struct TranscriptFilterPresetSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Filter Preset").font(.title2.bold())
            Text("Save the current filters, search text scope, and sort order for reuse.")
                .foregroundStyle(.secondary)
            TextField("Preset name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 420)
    }

    private func save() {
        if model.saveTranscriptFilterPreset(named: name) { dismiss() }
    }
}

private struct TranscriptRangeFilterPopover: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var rangeStart = ""
    @State private var rangeEnd = ""
    @State private var minimumDuration = ""
    @State private var maximumDuration = ""

    init(model: AppModel) {
        self.model = model
        let filter = model.transcriptFilterState
        _rangeStart = State(initialValue: Self.numberString(filter.timeRange?.start))
        _rangeEnd = State(initialValue: Self.numberString(filter.timeRange?.end))
        _minimumDuration = State(initialValue: Self.numberString(filter.minimumDuration))
        _maximumDuration = State(initialValue: Self.numberString(filter.maximumDuration))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Time and Duration").font(.headline)
            Text("Times use seconds. Segments that overlap the interval are included.")
                .font(.caption).foregroundStyle(.secondary)
            Group {
                TextField("From (seconds)", text: $rangeStart)
                    .accessibilityIdentifier("FilterTimeRangeStart")
                TextField("To (seconds)", text: $rangeEnd)
                    .accessibilityIdentifier("FilterTimeRangeEnd")
            }
            .textFieldStyle(.roundedBorder)
            Divider()
            Text("Segment duration").font(.subheadline.weight(.medium))
            HStack {
                TextField("Minimum seconds", text: $minimumDuration)
                    .accessibilityIdentifier("FilterMinimumDuration")
                TextField("Maximum seconds", text: $maximumDuration)
                    .accessibilityIdentifier("FilterMaximumDuration")
            }
            .textFieldStyle(.roundedBorder)
            if let validationMessage {
                Text(validationMessage)
                    .font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("FilterRangeValidation")
            }
            HStack {
                Button("Clear") {
                    model.setTranscriptRangeAndDurationFilters(timeRange: nil, minimumDuration: nil, maximumDuration: nil)
                    dismiss()
                }
                .disabled(rangeStart.isEmpty && rangeEnd.isEmpty && minimumDuration.isEmpty && maximumDuration.isEmpty)
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Apply", action: apply)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
                    .accessibilityIdentifier("ApplyTimeDurationFilter")
            }
        }
        .onAppear(perform: reloadFilterDrafts)
        .padding(4)
    }

    private var parsedRange: TranscriptTimeRange? {
        if rangeStart.isEmpty && rangeEnd.isEmpty { return nil }
        guard let start = Double(rangeStart), let end = Double(rangeEnd),
              let duration = model.currentDocument?.duration else { return nil }
        return try? TranscriptTimeRange(start: start, end: end).validated(duration: duration)
    }

    private var parsedMinimumDuration: Double? {
        guard !minimumDuration.isEmpty else { return nil }
        guard let value = Double(minimumDuration), value.isFinite, value >= 0 else { return nil }
        return value
    }

    private var parsedMaximumDuration: Double? {
        guard !maximumDuration.isEmpty else { return nil }
        guard let value = Double(maximumDuration), value.isFinite, value >= 0 else { return nil }
        return value
    }

    private var isValid: Bool {
        let hasRange = !rangeStart.isEmpty || !rangeEnd.isEmpty
        let hasMinimum = !minimumDuration.isEmpty
        let hasMaximum = !maximumDuration.isEmpty
        guard !hasRange || parsedRange != nil,
              !hasMinimum || parsedMinimumDuration != nil,
              !hasMaximum || parsedMaximumDuration != nil else { return false }
        if let minimum = parsedMinimumDuration, let maximum = parsedMaximumDuration, minimum > maximum { return false }
        return true
    }

    private var validationMessage: String? {
        guard !isValid else { return nil }
        if (!rangeStart.isEmpty || !rangeEnd.isEmpty) && parsedRange == nil {
            return "Enter a valid start and end within the recording duration."
        }
        if (!minimumDuration.isEmpty && parsedMinimumDuration == nil) || (!maximumDuration.isEmpty && parsedMaximumDuration == nil) {
            return "Durations must be finite numbers greater than or equal to zero."
        }
        return "The minimum duration must not exceed the maximum."
    }

    private func apply() {
        guard isValid else { return }
        model.setTranscriptRangeAndDurationFilters(
            timeRange: parsedRange,
            minimumDuration: parsedMinimumDuration,
            maximumDuration: parsedMaximumDuration
        )
        dismiss()
    }

    private func reloadFilterDrafts() {
        let filter = model.transcriptFilterState
        rangeStart = Self.numberString(filter.timeRange?.start)
        rangeEnd = Self.numberString(filter.timeRange?.end)
        minimumDuration = Self.numberString(filter.minimumDuration)
        maximumDuration = Self.numberString(filter.maximumDuration)
    }

    private static func numberString(_ value: Double?) -> String {
        guard let value else { return "" }
        return String(value)
    }
}

/// Uses AppKit's field editor only for the active result so repeated matches in
/// one segment can select their exact UTF-16 range without replacing every
/// lazily-created SwiftUI row with a heavier native text view.
private struct ActiveMatchTextField: NSViewRepresentable {
    @Binding var text: String
    var selectedRange: NSRange
    var onEditingEnded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, onEditingEnded: onEditingEnded) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(frame: .zero)
        field.delegate = context.coordinator
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = false
        field.lineBreakMode = .byWordWrapping
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.font = .preferredFont(forTextStyle: .body)
        field.stringValue = text
        field.identifier = NSUserInterfaceItemIdentifier("ActiveTranscriptMatchEditor")
        field.setAccessibilityIdentifier("ActiveTranscriptMatchEditor")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        let upperBound = (field.stringValue as NSString).length
        let safeRange = NSRange(
            location: min(max(0, selectedRange.location), upperBound),
            length: min(max(0, selectedRange.length), max(0, upperBound - selectedRange.location))
        )
        guard context.coordinator.selectedRange != safeRange else { return }
        context.coordinator.selectedRange = safeRange
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
            if let editor = window.fieldEditor(true, for: field) as? NSTextView {
                editor.setSelectedRange(safeRange)
                editor.scrollRangeToVisible(safeRange)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var selectedRange: NSRange?
        let onEditingEnded: () -> Void

        init(text: Binding<String>, onEditingEnded: @escaping () -> Void) {
            self.text = text
            self.onEditingEnded = onEditingEnded
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func controlTextDidEndEditing(_ notification: Notification) { onEditingEnded() }
    }
}

private struct StudioRangePanel: View {
    @Binding var start: Double
    @Binding var end: Double
    let duration: Double
    let playbackTime: Double
    let waveformSamples: [Float]
    let onInteractionEnded: () -> Void
    @FocusState private var focusedField: TimeField?
    @State private var startText = ""
    @State private var endText = ""

    private enum TimeField { case start, end }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Selected range").font(.headline)
                    Text("Adjust the range for playback and editing. Transcription uses the full recording.")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("RangeTranscriptionHint")
                }
                Spacer()
            }
            HStack(spacing: 8) {
                timeField("Start", value: $start, text: $startText, field: .start)
                Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                timeField("End", value: $end, text: $endText, field: .end)
                Spacer(minLength: 0)
            }
            DualHandleRangeSlider(start: $start, end: $end, bounds: 0...max(duration, 0.01), playbackTime: playbackTime, samples: waveformSamples, onInteractionEnded: onInteractionEnded)
                .frame(height: 58)
        }
        .padding(16)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(nsColor: .separatorColor).opacity(0.45)))
        .onAppear { synchronizeTimeFields() }
        .onChange(of: start) { _, _ in if focusedField != .start { startText = TranscriptFormatting.timestamp(start) } }
        .onChange(of: end) { _, _ in if focusedField != .end { endText = TranscriptFormatting.timestamp(end) } }
        .onChange(of: focusedField) { old, new in
            if old == .start { commit(startText, to: $start, limit: 0...max(0, end - 0.001)) }
            if old == .end { commit(endText, to: $end, limit: min(duration, start + 0.001)...duration) }
            if new == nil { synchronizeTimeFields(); onInteractionEnded() }
        }
    }

    private func timeField(_ label: String, value: Binding<Double>, text: Binding<String>, field: TimeField) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased()).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            TextField("HH:MM:SS.mmm", text: text)
                .textFieldStyle(.plain).font(.callout.monospacedDigit().weight(.medium))
                .frame(width: 126).focused($focusedField, equals: field)
                .onSubmit { commit(text.wrappedValue, to: value, limit: field == .start ? 0...max(0, end - 0.001) : min(duration, start + 0.001)...duration) }
                .accessibilityLabel("\(label) time")
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
    }

    private func synchronizeTimeFields() {
        startText = TranscriptFormatting.timestamp(start)
        endText = TranscriptFormatting.timestamp(end)
    }

    private func commit(_ text: String, to value: Binding<Double>, limit: ClosedRange<Double>) {
        guard let parsed = Self.parseTime(text) else { synchronizeTimeFields(); return }
        value.wrappedValue = min(max(parsed, limit.lowerBound), limit.upperBound)
        synchronizeTimeFields()
    }

    static func parseTime(_ input: String) -> Double? {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard (1...3).contains(parts.count), let seconds = Double(parts.last!) else { return nil }
        let minutes = parts.count >= 2 ? Double(parts[parts.count - 2]) : 0
        let hours = parts.count == 3 ? Double(parts[0]) : 0
        guard let minutes, let hours, minutes >= 0, minutes < 60, seconds >= 0, seconds < 60 else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }
}

private struct DualHandleRangeSlider: View {
    @Binding var start: Double
    @Binding var end: Double
    let bounds: ClosedRange<Double>
    let playbackTime: Double
    let samples: [Float]
    let onInteractionEnded: () -> Void
    @State private var activeHandle: Handle?

    private enum Handle { case start, end }

    private var span: Double { max(bounds.upperBound - bounds.lowerBound, 0.001) }
    private var minimumGap: Double { min(0.1, span) }

    var body: some View {
        GeometryReader { proxy in
            let inset: CGFloat = 10
            let width = max(proxy.size.width - inset * 2, 1)
            let startX = inset + width * fraction(start)
            let endX = inset + width * fraction(end)
            let playheadX = inset + width * fraction(playbackTime)

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5).fill(.secondary.opacity(0.14)).frame(height: 28)
                waveform(width: width).offset(x: inset)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.accentColor.opacity(0.24))
                    .frame(width: max(endX - startX, 1), height: 34)
                    .offset(x: startX)
                Rectangle().fill(Color.primary.opacity(0.65)).frame(width: 1, height: 38).offset(x: playheadX)
                handle(at: startX, label: "Start time", value: $start, limit: bounds.lowerBound...(end - minimumGap))
                handle(at: endX, label: "End time", value: $end, limit: (start + minimumGap)...bounds.upperBound)
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("studio-range"))
                        .onChanged { gesture in
                            if activeHandle == nil { activeHandle = abs(gesture.startLocation.x - startX) <= abs(gesture.startLocation.x - endX) ? .start : .end }
                            let raw = bounds.lowerBound + Double((gesture.location.x - inset) / width) * span
                            if activeHandle == .start { start = min(max(raw, bounds.lowerBound), end - minimumGap) }
                            else { end = min(max(raw, start + minimumGap), bounds.upperBound) }
                        }
                        .onEnded { _ in activeHandle = nil; onInteractionEnded() })
            }
            .frame(maxHeight: .infinity)
            .coordinateSpace(name: "studio-range")
        }
    }

    private func waveform(width: CGFloat) -> some View {
        Canvas { context, size in
            guard !samples.isEmpty else { return }
            let slot = size.width / CGFloat(samples.count)
            let barWidth = max(0.5, slot * 0.72)
            for (index, sample) in samples.enumerated() {
                let height = max(2, CGFloat(sample) * size.height)
                let rect = CGRect(
                    x: CGFloat(index) * slot + (slot - barWidth) / 2,
                    y: (size.height - height) / 2,
                    width: barWidth,
                    height: height
                )
                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(Color.accentColor.opacity(0.62)))
            }
        }
        .frame(width: width, height: 28)
        .accessibilityHidden(true)
    }

    private func handle(
        at x: CGFloat,
        label: String,
        value: Binding<Double>,
        limit: ClosedRange<Double>
    ) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.accentColor)
            .frame(width: 12, height: 46)
            .overlay(Capsule().fill(.white.opacity(0.75)).frame(width: 2, height: 17))
            .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            .offset(x: x - 6)
            .allowsHitTesting(false)
            .accessibilityLabel(label)
            .accessibilityValue(TranscriptFormatting.timestamp(value.wrappedValue))
            .accessibilityAdjustableAction { direction in
                let step = max(0.1, span / 100)
                switch direction {
                case .increment: value.wrappedValue = min(value.wrappedValue + step, limit.upperBound)
                case .decrement: value.wrappedValue = max(value.wrappedValue - step, limit.lowerBound)
                @unknown default: break
                }
            }
    }

    private func fraction(_ value: Double) -> CGFloat {
        CGFloat(min(max((value - bounds.lowerBound) / span, 0), 1))
    }
}

private struct PrivacyStorageView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var retention: TranscriptTrashRetention

    init(model: AppModel) {
        self.model = model
        _retention = State(initialValue: model.trashRetention)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Privacy & Storage").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Form {
                Section("Transcript Studio") {
                    Text("The local Library stores transcript text and, when available, a managed audio copy on this Mac. Active Library entries stay until you move them to Trash. Exports and saved projects are separate files.")
                        .fixedSize(horizontal: false, vertical: true)
                    Picker("Trash retention", selection: $retention) {
                        ForEach(TranscriptTrashRetention.allCases) { policy in
                            Text(policy.title).tag(policy)
                        }
                    }
                    .accessibilityIdentifier("TrashRetentionPicker")
                    .onChange(of: retention) { _, next in
                        model.setTrashRetention(next)
                        retention = model.trashRetention
                    }
                    Text("Automatic cleanup permanently removes only entries already in Trash. LM Studio chat history is managed separately and is not changed here.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Review Trash") { model.libraryView = .trash; dismiss() }
                            .accessibilityIdentifier("ReviewTranscriptTrash")
                        Button("Open Library Folder") { model.openLocalLibraryFolder() }
                            .accessibilityIdentifier("OpenTranscriptLibraryFolder")
                    }
                }
                Section("LM Studio plugin") {
                    Text("WhisperBridge inserts the transcript into the sent user message. LM Studio retains that message according to its own chat history settings; plugin removal does not remove existing chat messages.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 470)
        .accessibilityIdentifier("PrivacyStorageView")
    }
}
