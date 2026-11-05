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
                .navigationSplitViewColumnWidth(min: 280, ideal: 300, max: 360)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 1200, minHeight: 700)
        .toolbar { studioToolbar }
        .safeAreaInset(edge: .bottom, spacing: 0) { transportBar }
        .overlay { dropOverlay }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTarget) { model.receiveDrop($0) }
        .sheet(isPresented: $showModels) { ModelManagerView(model: model) }
        .sheet(isPresented: $showPrivacyStorage) { PrivacyStorageView(model: model) }
        .sheet(item: Binding(get: { model.presentedLibraryDetails }, set: { if $0 == nil { model.dismissLibraryInfo() } })) { details in
            LibraryInfoView(details: details)
        }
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

            Picker("Library View", selection: $model.libraryView) {
                ForEach(LibraryView.allCases) { view in Label(view.title, systemImage: view.systemImage).tag(view) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 12)
            .accessibilityIdentifier("LibraryViewPicker")

            HStack(spacing: 6) {
                TextField("Filter names and files", text: $model.libraryFilterText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("LibraryFilterField")
                librarySortMenu
            }
            .padding(.horizontal, 12)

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
                                Text(item.speakerNames.isEmpty ? item.sourceFilename : item.speakerNames.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
            Divider()
            Button("Export…") { model.selectedLibraryIDs = [item.id]; model.exportLibrarySelection() }
            Button("Get Info") { model.showLibraryInfo(item.id) }
            Button("Reveal Managed Audio") { model.revealManagedAudio(item.id) }.disabled(!item.hasManagedAudio)
            Divider()
            Button("Move to Trash", role: .destructive) { model.selectedLibraryIDs = [item.id]; model.moveLibrarySelectionToTrash() }
        }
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
                        Button("Transcribe Selected Range", systemImage: "text.bubble") { model.transcribe() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(!model.canTranscribe || model.rangeEnd <= model.rangeStart)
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
                    Section("Status") {
                        Picker("Status", selection: $model.transcriptFilterState.status) {
                            Text("All Segments").tag(TranscriptFilterStatus.all)
                            Text("Active Only").tag(TranscriptFilterStatus.active)
                            Text("Deleted Only").tag(TranscriptFilterStatus.deleted)
                        }
                    }
                    Section("Speakers") {
                        ForEach(document.speakers) { speaker in
                            Button {
                                model.toggleTranscriptSpeakerFilter(speaker.id)
                            } label: {
                                Label(speaker.name, systemImage: model.transcriptFilterState.speakerIDs.contains(speaker.id) ? "checkmark" : "person")
                            }
                        }
                        Toggle("Unassigned", isOn: $model.transcriptFilterState.includesUnassignedSpeaker)
                    }
                    Section("Flags") {
                        Toggle("Favorites Only", isOn: $model.transcriptFilterState.favoritesOnly)
                        Toggle("Overlapping Speech Only", isOn: $model.transcriptFilterState.overlappingSpeechOnly)
                        Toggle("Approximate Timing Only", isOn: $model.transcriptFilterState.approximateTimingOnly)
                        Toggle("Selected Time Range Only", isOn: $model.transcriptFilterState.selectedRangeOnly)
                    }
                    Divider()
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
            if let error = model.transcriptQueryError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("TranscriptSearchError")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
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
                    Text(document.speakers.first(where: { $0.id == segment.speakerID })?.name ?? "—")
                        .font(.subheadline).frame(width: 90, alignment: .leading).foregroundStyle(.secondary)
                    if let match = model.activeTranscriptMatch, match.segmentID == segment.id {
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
                Toggle("Detect speakers", isOn: Binding(get: { model.diarizationEnabled }, set: { model.setDiarizationEnabled($0) }))
                    .accessibilityIdentifier("detect-speakers-toggle")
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
                Button("Transcribe", systemImage: "text.bubble.fill") { model.transcribe() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canTranscribe || model.rangeEnd <= model.rangeStart)
                    .accessibilityIdentifier("TranscribeButton")
            }
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Import Transcript…") { model.importTranscriptFile() }
                Button("Import from YouTube…") { model.importYouTube() }
                Divider()
                Button("Choose Speech Model…") { showModels = true }
                Button("Privacy & Storage…") { showPrivacyStorage = true }
                    .accessibilityIdentifier("PrivacyStorageMenuItem")
                if model.isBusy { Button("Cancel Current Operation") { model.cancelWork() } }
            }
        }
    }

    private var transportBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Button(model.isStudioPlaying || (model.player?.rate ?? 0) > 0 ? "Pause" : "Play", systemImage: model.isStudioPlaying || (model.player?.rate ?? 0) > 0 ? "pause.fill" : "play.fill") {
                    model.playPause()
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).font(.title3)
                .disabled(model.selection == nil)
                Text(TranscriptFormatting.timestamp(model.playbackTime))
                    .monospacedDigit().frame(width: 64, alignment: .trailing)
                Slider(value: Binding(get: { model.playbackTime }, set: { model.seek(to: $0) }), in: 0...max(model.audioTimeline?.duration ?? model.selection?.duration ?? 0.01, 0.01))
                    .disabled(model.selection == nil)
                Text(TranscriptFormatting.timestamp(model.audioTimeline?.duration ?? model.selection?.duration ?? 0))
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                HStack(spacing: 7) {
                    Text("Speed").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $model.playbackSpeed, in: 0.5...3.0, step: 0.05)
                        .frame(width: 120)
                        .accessibilityIdentifier("PlaybackSpeedSlider")
                    Text("\(model.playbackSpeed, specifier: "%.2g")×")
                        .monospacedDigit().frame(width: 42, alignment: .trailing)
                }
                Divider().frame(height: 20)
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
            .padding(.horizontal, 14).frame(height: 46).background(.bar)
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
    let details: LibraryDetails
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(details.name, systemImage: details.isFavorite ? "star.fill" : "waveform")
                    .font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Form {
                LabeledContent("Source", value: details.sourceFilename)
                LabeledContent("Duration", value: TranscriptFormatting.timestamp(details.duration))
                LabeledContent("Created", value: details.createdAt.formatted(date: .long, time: .shortened))
                LabeledContent("Modified", value: details.updatedAt.formatted(date: .long, time: .shortened))
                LabeledContent("Language", value: details.detectedLanguage ?? "Not detected")
                LabeledContent("Model", value: details.modelID)
                LabeledContent("Speakers", value: details.speakerNames.isEmpty ? "None" : details.speakerNames.joined(separator: ", "))
                LabeledContent("Segments", value: "\(details.segmentCount)")
                LabeledContent("Favorite", value: details.isFavorite ? "Yes" : "No")
                if let trashedAt = details.trashedAt {
                    LabeledContent("Moved to Trash", value: trashedAt.formatted(date: .long, time: .shortened))
                }
                if let audioURL = details.audioURL {
                    LabeledContent("Managed Audio", value: audioURL.path)
                    if let audioSize = details.audioSize {
                        LabeledContent("Audio Size", value: ByteCountFormatter.string(fromByteCount: audioSize, countStyle: .file))
                    }
                } else {
                    LabeledContent("Managed Audio", value: "Not available")
                }
            }
            .formStyle(.grouped)
        }
        .padding(20)
        .frame(width: 540)
        .accessibilityIdentifier("LibraryInfoSheet")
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
                    Text("Drag either handle to choose what will be transcribed.").font(.caption).foregroundStyle(.secondary)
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
                .frame(width: 98).focused($focusedField, equals: field)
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
                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(.teal.opacity(0.58)))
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
