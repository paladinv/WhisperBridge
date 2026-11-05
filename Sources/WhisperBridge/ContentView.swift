import SwiftUI
import AVKit
import UniformTypeIdentifiers
import WhisperBridgeCore

struct LegacyContentView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showAdvanced = false
    @State private var showSpeakers = false
    @State private var showModels = false
    @State private var isDropTarget = false

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 8) {
                HStack {
                    Image("BrandIcon").resizable().frame(width: 34, height: 34)
                    Text("Transcript Studio").font(.headline)
                }.padding(.top, 10)
                TextField("Search text or speakers", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.searchLibrary() }
                    .padding(.horizontal)
                    .onChange(of: model.searchText) { _, _ in model.scheduleSearch() }
                TextField("Filter by speaker", text: $model.speakerSearch)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)
                    .onChange(of: model.speakerSearch) { _, _ in model.scheduleSearch() }
                List(selection: Binding(get: { model.currentDocument?.id }, set: { if let id = $0 { model.selectTranscript(id) } })) {
                    if model.searchText.isEmpty && model.speakerSearch.isEmpty {
                        ForEach(model.library) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).lineLimit(1)
                                Text(item.speakerNames.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                            }.tag(item.id)
                        }
                    } else {
                        ForEach(model.searchResults) { result in
                            Button { model.selectSearchResult(result) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(result.title).font(.headline)
                                    Text(result.speakerName ?? "Transcript").font(.caption)
                                    Text(result.snippet).lineLimit(3).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if !model.batchJobs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Text("Batch Queue").font(.headline); Spacer(); Button("Cancel") { model.cancelBatch() } }
                        ForEach(model.batchJobs) { job in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(job.displayName).lineLimit(1)
                                ProgressView(value: job.progress)
                                Text(job.error ?? job.state.label).font(.caption).foregroundStyle(job.state == .failed ? .red : .secondary)
                            }
                        }
                    }.padding(10)
                }
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 280)
        } detail: {
            VStack(spacing: 0) {
                toolbar
                Divider()
                if let document = model.currentDocument {
                    editor(document)
                } else if let selection = model.selection {
                    audioReady(selection)
                } else {
                    welcome
                }
                status
            }
        }
        .frame(minWidth: 980, minHeight: 650)
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 4, dash: [10, 6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                    .padding(8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTarget) { providers in
            model.receiveDrop(providers)
        }
        .sheet(isPresented: $showModels) { ModelManagerView(model: model) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, model.isProjectDirty { model.saveProject() }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button("Import Audio…") { model.chooseAudio() }
                .accessibilityIdentifier("ImportAudioButton")
            Button(model.isRecording ? "Stop Recording" : "Record", systemImage: model.isRecording ? "stop.circle.fill" : "mic") { model.toggleRecording() }
                .tint(model.isRecording ? .red : nil)
                .accessibilityIdentifier("RecordButton")
            Button("Import Transcript…") { model.importTranscriptFile() }
            Button("YouTube…", systemImage: "link") { model.importYouTube() }
            Button(model.selectedModel?.shortName ?? "Speech Model") { showModels = true }
                .help("Choose, download, or remove a local speech model")
                .accessibilityIdentifier("ModelsButton")
            Picker("Language", selection: $model.language) {
                ForEach(LanguageOption.allCases) { Text($0.title).tag($0) }
            }.frame(width: 155)
            Button("Play/Pause", systemImage: "playpause") { model.playPause() }.disabled(model.selection == nil)
            Slider(value: Binding(get: { model.playbackTime }, set: { model.seek(to: $0) }), in: 0...max(model.selection?.duration ?? 0.01, 0.01))
                .frame(width: 120)
            Picker("Speed", selection: $model.playbackSpeed) {
                ForEach([0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3], id: \.self) { Text("\($0, specifier: "%g")×").tag($0) }
            }.frame(width: 78)
            Divider().frame(height: 20)
            Button("Transcribe All") { model.transcribe() }.disabled(!model.canTranscribe)
            Button("Transcribe Selection") { model.transcribeSelection() }.disabled(!model.canTranscribe || model.rangeEnd <= model.rangeStart)
            if model.isBusy { Button("Cancel") { model.cancelWork() } }
            Spacer()
            Toggle("Compact", isOn: $model.compactMode).toggleStyle(.button)
            Toggle("Hide fillers", isOn: Binding(get: { model.hideFillers }, set: { model.setFillersHidden($0) })).toggleStyle(.button)
            Button(model.currentProjectURL == nil ? "Save Project…" : "Save Project") { model.saveProject() }
                .disabled(model.currentDocument == nil || model.isProjectSaving)
                .accessibilityIdentifier("SaveProjectButton")
            Button("Export…") { model.exportDocument() }.disabled(model.currentDocument == nil)
            Button("Copy Selected") { model.copySelectedSegments() }.disabled(model.selectedSegmentIDs.isEmpty)
            Button("Copy for LM Studio") { model.copyDocumentForLMStudio() }.buttonStyle(.borderedProminent).disabled(model.currentDocument == nil)
        }.padding(12)
    }

    private var welcome: some View {
        VStack(spacing: 20) {
            Image("BrandIcon").resizable().frame(width: 88, height: 88)
            Text("WhisperBridge Transcript Studio").font(.largeTitle.bold())
            Text("Import a recording to create a searchable, editable local transcript.").foregroundStyle(.secondary)
            if !model.isModelInstalled {
                Button("Choose Speech Model…") { showModels = true }.buttonStyle(.borderedProminent)
            } else {
                Button("Choose Audio…") { model.chooseAudio() }.buttonStyle(.borderedProminent)
            }
            audioDropZone
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var audioDropZone: some View {
        Label("Drop audio or video files here", systemImage: "square.and.arrow.down")
            .font(.headline)
            .foregroundStyle(isDropTarget ? Color.accentColor : Color.secondary)
            .frame(maxWidth: 420, minHeight: 72)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(isDropTarget ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isDropTarget ? Color.accentColor : Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
            )
            .contentShape(Rectangle())
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTarget) { providers in
                model.receiveDrop(providers)
            }
            .accessibilityIdentifier("AudioDropZone")
    }

    private func audioReady(_ selection: AudioSelection) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 72))
                .foregroundStyle(.tint)
            VStack(spacing: 6) {
                Text("Audio ready")
                    .font(.largeTitle.bold())
                Text(selection.displayName)
                    .font(.title3)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text(selection.detail)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)

            VStack(spacing: 8) {
                HStack {
                    Text("Start")
                    Slider(value: $model.rangeStart, in: 0...max(selection.duration, 0.01))
                    Text(TranscriptFormatting.timestamp(model.rangeStart))
                        .monospacedDigit()
                        .frame(width: 72, alignment: .trailing)
                }
                HStack {
                    Text("End")
                    Slider(value: $model.rangeEnd, in: 0...max(selection.duration, 0.01))
                    Text(TranscriptFormatting.timestamp(model.rangeEnd))
                        .monospacedDigit()
                        .frame(width: 72, alignment: .trailing)
                }
            }
            .frame(maxWidth: 560)

            HStack(spacing: 12) {
                Button("Choose Another…") { model.chooseAudio() }
                Toggle("Detect speakers", isOn: $model.diarizationEnabled)
                    .accessibilityIdentifier("detect-speakers-toggle")
                    .help(model.diarizationUnavailableReason ?? "Automatically label different speakers after transcription")
                if model.isModelInstalled {
                    Button("Transcribe All") { model.transcribe() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canTranscribe)
                    Button("Transcribe Selection") { model.transcribeSelection() }
                        .disabled(!model.canTranscribe || model.rangeEnd <= model.rangeStart)
                } else {
                    Button("Choose Speech Model…") { showModels = true }
                        .buttonStyle(.borderedProminent)
                }
            }
            audioDropZone
            Text("You can also adjust the language, timestamps, or transcription range before starting.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("AudioReadyView")
    }

    private func editor(_ document: TranscriptDocument) -> some View {
        VStack(spacing: 0) {
            if ["mov", "mp4"].contains(model.selection?.url.pathExtension.lowercased() ?? "") {
                VideoPlayer(player: model.player)
                    .frame(minHeight: 180, idealHeight: 240, maxHeight: 320)
                    .onAppear { if model.player == nil { model.seek(to: model.playbackTime) } }
            }
            HStack {
                VStack(alignment: .leading) {
                    Text(document.title).font(.title2.bold())
                    Text("\(document.sourceFilename) · \(Int(document.duration / 60)):\(String(format: "%02d", Int(document.duration) % 60))")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Preset", selection: Binding(get: { model.decodingPreset }, set: { model.applyPreset($0) })) {
                    ForEach(DecodingPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                }.frame(width: 170)
                Picker("Timestamps", selection: $model.timestampGranularity) {
                    Text("None").tag(TimestampGranularity.none)
                    Text("Segment").tag(TimestampGranularity.segment)
                    Text("Word").tag(TimestampGranularity.word)
                        .disabled(model.selectedModel?.supportsWordTimestamps != true)
                }.frame(width: 160)
                Toggle("Detect speakers", isOn: $model.diarizationEnabled)
                    .accessibilityIdentifier("detect-speakers-toggle")
                    .help(model.selectedModel?.engine == .nemotron
                          ? "Detect speakers with Nemotron's bundled speaker encoder"
                          : model.diarizationUnavailableReason ?? "Detect and label speakers with the installed local FluidAudio model")
                Button("Speakers…") { showSpeakers.toggle() }
                    .popover(isPresented: $showSpeakers) { speakerEditor(document).padding().frame(width: 380) }
                Button("Advanced…") { showAdvanced.toggle() }
                    .disabled(model.selectedModel?.supportsAdvancedDecoding != true)
                    .help(model.selectedModel?.supportsAdvancedDecoding == true ? "Adjust Whisper decoding" : "Advanced decoding is available for Whisper models")
                    .popover(isPresented: $showAdvanced) { advanced.padding().frame(width: 360) }
            }.padding()

            VStack(spacing: 5) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 6).fill(.secondary.opacity(0.12))
                        ForEach(0..<80, id: \.self) { index in
                            let height = 5 + CGFloat((index * 37) % 25)
                            Capsule().fill(.teal.opacity(0.6)).frame(width: 2, height: height)
                                .offset(x: CGFloat(index) / 80 * proxy.size.width, y: (proxy.size.height - height) / 2)
                        }
                    }
                }.frame(height: 42).accessibilityLabel("Audio waveform overview")
                HStack {
                    Text("Start"); Slider(value: $model.rangeStart, in: 0...max(document.duration, 0.01))
                    Text(TranscriptFormatting.timestamp(model.rangeStart))
                    Text("End"); Slider(value: $model.rangeEnd, in: 0...max(document.duration, 0.01))
                    Text(TranscriptFormatting.timestamp(model.rangeEnd))
                }.font(.caption.monospacedDigit())
            }.padding(.horizontal)

            HStack {
                TextField("Find in transcript", text: $model.transcriptSearchText).textFieldStyle(.roundedBorder).frame(width: 190)
                Text(model.transcriptMatchStatus).font(.caption).foregroundStyle(.secondary)
                Button("Previous", systemImage: "chevron.up") { model.selectNextTranscriptMatch(reverse: true) }.labelStyle(.iconOnly).disabled(model.transcriptMatches.isEmpty)
                Button("Next", systemImage: "chevron.down") { model.selectNextTranscriptMatch() }.labelStyle(.iconOnly).disabled(model.transcriptMatches.isEmpty)
                Menu("Assign Speaker") {
                    Button("Unassigned") { model.assignSpeaker(nil) }
                    ForEach(document.speakers) { speaker in Button(speaker.name) { model.assignSpeaker(speaker.id) } }
                    Divider(); Button("Add Speaker") { model.addSpeaker() }
                }.disabled(model.selectedSegmentIDs.isEmpty)
                Button("Merge") { model.mergeSelectedSegments() }.disabled(model.selectedSegmentIDs.count < 2)
                Button("Split at midpoint") { model.splitSelectedSegment() }.disabled(model.selectedSegmentIDs.count != 1)
                Button("Delete") { model.deleteSelectedSegments() }.disabled(model.selectedSegmentIDs.isEmpty)
                Button("Restore") { model.restoreSelectedSegments() }.disabled(model.selectedSegmentIDs.isEmpty)
                Spacer()
                Text("\(document.segments.filter { !$0.isDeleted }.count) segments").foregroundStyle(.secondary)
            }.padding(10)

            List(selection: $model.selectedSegmentIDs) {
                ForEach(document.segments) { segment in
                    HStack(alignment: .top, spacing: 12) {
                        if !model.compactMode {
                            Text(TranscriptFormatting.timestamp(segment.start)).font(.caption.monospacedDigit()).frame(width: 86, alignment: .leading)
                        }
                        Text(document.speakers.first(where: { $0.id == segment.speakerID })?.name ?? "—")
                            .frame(width: 100, alignment: .leading).foregroundStyle(.secondary)
                        TextField("Transcript segment", text: Binding(get: { segment.editedText }, set: { model.updateSegment(id: segment.id, text: $0) }), axis: .vertical)
                            .textFieldStyle(.plain)
                        Button { model.toggleFavorite(segment.id) } label: {
                            Image(systemName: segment.isFavorite ? "star.fill" : "star")
                                .foregroundStyle(segment.isFavorite ? .yellow : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(segment.isFavorite ? "Remove favorite" : "Favorite segment")
                        if segment.hasOverlappingSpeech { Image(systemName: "person.2.wave.2").help("Overlapping speech") }
                        if segment.isDeleted { Text("Deleted").foregroundStyle(.red).font(.caption) }
                    }
                    .tag(segment.id)
                    .opacity(segment.isDeleted ? 0.5 : 1)
                    .listRowBackground(
                        segment.displayText.localizedCaseInsensitiveContains(model.transcriptSearchText) && !model.transcriptSearchText.isEmpty
                            ? Color.yellow.opacity(0.18)
                            : (model.playbackTime >= segment.start && model.playbackTime < segment.end ? Color.accentColor.opacity(0.12) : Color.clear)
                    )
                    .contextMenu {
                        Button("Play from here") { model.seek(to: segment.start); model.playPause() }
                        Button("Copy Segment") { model.selectedSegmentIDs = [segment.id]; model.copySelectedSegments() }
                        Button(segment.isFavorite ? "Remove Favorite" : "Favorite") { model.toggleFavorite(segment.id) }
                    }
                }
            }
        }
    }

    private var advanced: some View {
        Form {
            Picker("Strategy", selection: $model.decodingOptions.strategy) {
                Text("Greedy").tag(DecodingStrategy.greedy); Text("Beam search").tag(DecodingStrategy.beam)
            }
            Stepper("Beam size: \(model.decodingOptions.beamSize)", value: $model.decodingOptions.beamSize, in: 1...10)
            Stepper("Greedy best-of: \(model.decodingOptions.greedyBestOf)", value: $model.decodingOptions.greedyBestOf, in: 1...10)
            LabeledContent("Temperature") { TextField("", value: $model.decodingOptions.temperature, format: .number).frame(width: 80) }
            LabeledContent("No-speech threshold") { TextField("", value: $model.decodingOptions.noSpeechThreshold, format: .number).frame(width: 80) }
            TextField("Initial prompt", text: Binding(get: { model.decodingOptions.initialPrompt ?? "" }, set: { model.decodingOptions.initialPrompt = $0.isEmpty ? nil : $0 }))
        }
    }

    private func speakerEditor(_ document: TranscriptDocument) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Speakers").font(.headline)
                Spacer()
                Button("Add") { model.addSpeaker() }
            }
            if document.speakers.isEmpty {
                Text("Add a speaker, then assign selected transcript segments.").foregroundStyle(.secondary)
            }
            ForEach(document.speakers) { speaker in
                SpeakerEditorRow(
                    speaker: speaker,
                    destinations: document.speakers.filter { $0.id != speaker.id },
                    rename: { model.renameSpeaker(speaker.id, name: $0) },
                    merge: { model.mergeSpeaker(speaker.id, into: $0) }
                )
            }
        }
    }

    private var status: some View {
        HStack {
            if model.isBusy { ProgressView(value: model.progress).frame(width: 140) }
            if model.isProjectSaving { ProgressView().controlSize(.small).accessibilityLabel("Saving project") }
            Text(model.errorMessage ?? model.statusMessage).foregroundStyle(model.errorMessage == nil ? Color.secondary : Color.red)
            if model.isProjectDirty { Text("Unsaved project changes").foregroundStyle(.secondary) }
            Spacer()
        }.font(.caption).padding(10).background(.bar)
    }
}

struct ModelManagerView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showAdvancedWhisper = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Speech Models").font(.title2.bold())
                    Text("Models download only when you ask and stay on this Mac.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                LazyVStack(spacing: 10) {
                    diarizationRow
                    Divider().padding(.vertical, 4)
                    ForEach(ModelCatalog.curatedModels) { descriptor in modelRow(descriptor) }
                    DisclosureGroup("Advanced Whisper models", isExpanded: $showAdvancedWhisper) {
                        LazyVStack(spacing: 10) {
                            ForEach(ModelCatalog.advancedWhisperModels) { descriptor in modelRow(descriptor) }
                        }.padding(.top, 8)
                    }.padding(.top, 6)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 690, minHeight: 560)
        .task {
            await model.refreshDiarizationAvailability()
            await model.refreshModelStates()
        }
    }

    private var diarizationRow: some View {
        let descriptor = ModelCatalog.diarizationModel
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: model.isDiarizationModelInstalled ? "person.2.fill" : "person.2")
                .foregroundStyle(model.isDiarizationModelInstalled ? Color.accentColor : Color.secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text("Automatic speaker detection").font(.headline)
                Text("\(descriptor.formattedDownloadSize) download · ~\(descriptor.formattedMemory) memory · \(descriptor.license)")
                    .font(.caption).foregroundStyle(.secondary)
                Text(descriptor.attribution).font(.caption2).foregroundStyle(.secondary)
                if let reason = model.diarizationUnavailableReason {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.isDiarizationModelInstalled {
                Button("Remove", role: .destructive) { model.removeDiarizationModel() }.disabled(model.isBusy)
            } else {
                Button("Download") { model.downloadDiarizationModel() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy || ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 15)
            }
        }
        .padding(12)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }

    private func modelRow(_ descriptor: SpeechModelDescriptor) -> some View {
        let state = model.modelStates[descriptor.id] ?? (descriptor.available ? .checking : .unavailable(descriptor.unavailableReason ?? "Unavailable"))
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: model.selectedModelID == descriptor.id ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(model.selectedModelID == descriptor.id ? Color.accentColor : Color.secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text(descriptor.shortName).font(.headline)
                if descriptor.id == ModelCatalog.defaultModelID {
                    Text("Recommended starting model")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                Text("\(descriptor.formattedDownloadSize) download · ~\(descriptor.formattedMemory) memory · \(descriptor.license)")
                    .font(.caption).foregroundStyle(.secondary)
                Text(descriptor.attribution).font(.caption2).foregroundStyle(.secondary)
                if case .unavailable(let reason) = state { Text(reason).font(.caption).foregroundStyle(.orange) }
                if case .failed(let reason) = state { Text(reason).font(.caption).foregroundStyle(.red) }
                if case .downloading(let value) = state { ProgressView(value: value) }
            }
            Spacer()
            controls(descriptor, state: state)
        }
        .padding(12)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func controls(_ descriptor: SpeechModelDescriptor, state: ModelInstallationState) -> some View {
        switch state {
        case .installed:
            if model.selectedModelID != descriptor.id { Button("Use") { model.selectModel(descriptor.id) } }
            Button("Remove", role: .destructive) { model.removeModel(descriptor) }.disabled(model.isBusy)
        case .notInstalled, .failed:
            Button("Select") { model.selectModel(descriptor.id) }
            if model.selectedModelID == descriptor.id { Button("Download") { model.downloadModel() }.buttonStyle(.borderedProminent) }
        case .downloading:
            if model.selectedModelID == descriptor.id { Button("Cancel") { model.cancelWork() } }
        case .checking:
            ProgressView().controlSize(.small)
        case .unavailable:
            Text("Unavailable").foregroundStyle(.secondary)
        }
    }
}

private struct SpeakerEditorRow: View {
    let speaker: TranscriptSpeaker
    let destinations: [TranscriptSpeaker]
    let rename: (String) -> Void
    let merge: (UUID) -> Void
    @State private var draft: String

    init(speaker: TranscriptSpeaker, destinations: [TranscriptSpeaker], rename: @escaping (String) -> Void, merge: @escaping (UUID) -> Void) {
        self.speaker = speaker
        self.destinations = destinations
        self.rename = rename
        self.merge = merge
        _draft = State(initialValue: speaker.name)
    }

    var body: some View {
        HStack {
            TextField("Speaker name", text: $draft)
                .onSubmit { if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { rename(draft) } }
            Menu("Merge into") {
                ForEach(destinations) { destination in
                    Button(destination.name) { merge(destination.id) }
                }
            }.disabled(destinations.isEmpty)
        }
    }
}
