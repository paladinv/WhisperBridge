import SwiftUI
import WhisperBridgeCore

struct AudioTimelineEditorView: View {
    @ObservedObject var model: AppModel
    private let headerWidth: CGFloat = 188
    private let rowHeight: CGFloat = 82

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if let timeline = model.audioTimeline, !timeline.tracks.isEmpty {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(spacing: 1) {
                        ruler(timeline)
                        ForEach(timeline.tracks) { track in trackRow(track, timeline: timeline) }
                    }
                }
                .accessibilityIdentifier("AudioTimeline")
            } else {
                ContentUnavailableView("No Audio Tracks", systemImage: "waveform",
                                       description: Text("Add a track or import audio to begin editing."))
                    .frame(minHeight: 180)
            }
        }
        .background(.quaternary.opacity(0.25))
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button("Add Track", systemImage: "plus.rectangle.on.rectangle") { model.addEmptyAudioTrack() }
                .accessibilityIdentifier("AddAudioTrack")
            Button("Add Audio", systemImage: "waveform.badge.plus") { model.importAudioToTimeline() }
                .accessibilityIdentifier("AddAudioToTimeline")
            Divider().frame(height: 18)
            Button("Split", systemImage: "scissors") { model.splitSelectedClip() }
                .disabled(model.selectedAudioClipID == nil)
                .keyboardShortcut("b", modifiers: .command)
                .accessibilityIdentifier("SplitAudioClip")
            Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicateSelectedClip() }
                .disabled(model.selectedAudioClipID == nil)
            Menu("More Editing", systemImage: "slider.horizontal.3") {
                Button("Copy Clip") { model.copySelectedAudioClip() }
                    .disabled(model.selectedAudioClipID == nil)
                Button("Paste Clip at Playhead") { model.pasteAudioClip() }
                Button("Trim Clip to Selected Range") { model.trimSelectedClipToRange() }
                    .disabled(model.selectedAudioClipID == nil)
                Button("Crossfade with Next Clip") { model.crossfadeSelectedWithNext() }
                    .disabled(model.selectedAudioClipID == nil)
                Button("Concatenate Track Clips") { model.concatenateSelectedTrack() }
                    .disabled(model.selectedAudioTrackID == nil)
            }
            Menu("Delete", systemImage: "trash") {
                Button("Lift Delete") { model.deleteSelectedClip(ripple: false) }
                Button("Ripple Delete") { model.deleteSelectedClip(ripple: true) }
            }.disabled(model.selectedAudioClipID == nil)
            Button("Insert Silence", systemImage: "speaker.slash") { model.insertSilence() }
            Button("Marker", systemImage: "bookmark") { model.addMarker() }
            Spacer()
            Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
            Slider(value: $model.timelineZoom, in: 0.5...8, step: 0.25).frame(width: 120)
                .accessibilityIdentifier("TimelineZoom")
            Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
            Button("Export Mix", systemImage: "square.and.arrow.up") { model.exportAudioMix() }
                .disabled(model.audioTimeline?.duration == 0 || model.isAudioRendering)
                .accessibilityIdentifier("ExportAudioMix")
        }
        .buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func ruler(_ timeline: AudioTimeline) -> some View {
        let width = timelineWidth(timeline)
        return HStack(spacing: 0) {
            Text("TRACKS").font(.caption2.bold()).foregroundStyle(.secondary)
                .frame(width: headerWidth, alignment: .leading).padding(.leading, 10)
            ZStack(alignment: .leading) {
                Rectangle().fill(.clear)
                ForEach(Array(stride(from: 0, through: Int(ceil(timeline.duration)), by: rulerStep).enumerated()), id: \.offset) { _, second in
                    VStack(spacing: 2) {
                        Text(TranscriptFormatting.timestamp(Double(second))).font(.caption2).monospacedDigit()
                        Rectangle().frame(width: 1, height: 8)
                    }
                    .foregroundStyle(.secondary)
                    .offset(x: x(Double(second)))
                }
                playhead(height: 26)
            }.frame(width: width, height: 26)
        }
    }

    private func trackRow(_ track: AudioTrack, timeline: AudioTimeline) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Track name", text: Binding(get: { track.name }, set: { model.renameTrack(track.id, $0) }))
                    .textFieldStyle(.plain).font(.callout.bold()).lineLimit(1)
                HStack(spacing: 5) {
                    trackButton("M", active: track.isMuted, id: "MuteTrack-\(track.id)") { model.toggleTrackMute(track.id) }
                    trackButton("S", active: track.isSoloed, id: "SoloTrack-\(track.id)") { model.toggleTrackSolo(track.id) }
                    trackButton("R", active: track.isRecordArmed, color: .red, id: "ArmTrack-\(track.id)") { model.toggleTrackArm(track.id) }
                    Spacer()
                    Text("\(track.volumeDB, specifier: "%+.1f") dB").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(9).frame(width: headerWidth, height: rowHeight).background(track.id == model.selectedAudioTrackID ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
            .contentShape(Rectangle()).onTapGesture { model.selectAudio(trackID: track.id) }

            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color(nsColor: .textBackgroundColor).opacity(0.65))
                grid(timeline)
                ForEach(track.clips) { clip in clipView(clip, track: track) }
                ForEach(timeline.markers) { marker in
                    Rectangle().fill(.orange.opacity(0.75)).frame(width: 1).offset(x: x(marker.time))
                        .accessibilityLabel("\(marker.name) at \(TranscriptFormatting.timestamp(marker.time))")
                }
                playhead(height: rowHeight)
            }
            .frame(width: timelineWidth(timeline), height: rowHeight)
            .clipped()
        }
    }

    private func clipView(_ clip: AudioClip, track: AudioTrack) -> some View {
        let selected = clip.id == model.selectedAudioClipID
        return Button {
            model.selectAudio(trackID: track.id, clipID: clip.id)
            model.seek(to: min(max(model.playbackTime, clip.timelineStart), clip.timelineEnd))
        } label: {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(clip.isMuted ? 0.22 : 0.62))
                Canvas { context, size in
                    let mid = size.height / 2
                    var path = Path(); path.move(to: CGPoint(x: 0, y: mid))
                    let count = max(8, Int(size.width / 3))
                    for index in 0..<count {
                        let normalized = abs(sin(Double(index) * 0.73 + Double(clip.id.hashValue % 17)))
                        let height = max(2, normalized * Double(size.height * 0.72))
                        let x = CGFloat(index) / CGFloat(count - 1) * size.width
                        path.move(to: CGPoint(x: x, y: mid - CGFloat(height) / 2)); path.addLine(to: CGPoint(x: x, y: mid + CGFloat(height) / 2))
                    }
                    context.stroke(path, with: .color(.white.opacity(0.62)), lineWidth: 1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(sourceName(clip.sourceID)).font(.caption.bold()).lineLimit(1)
                    Text("\(clip.gainDB, specifier: "%+.1f") dB  •  \(clip.speed, specifier: "%.2f")×")
                        .font(.caption2).monospacedDigit()
                }.foregroundStyle(.white).padding(7)
            }
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Color.yellow : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .frame(width: max(18, x(clip.duration)), height: rowHeight - 12)
        .offset(x: x(clip.timelineStart), y: 6)
        .accessibilityLabel("Audio clip \(sourceName(clip.sourceID))")
        .accessibilityValue("Starts \(TranscriptFormatting.timestamp(clip.timelineStart)), duration \(TranscriptFormatting.timestamp(clip.duration))")
        .accessibilityIdentifier("AudioClip-\(clip.id)")
    }

    private func grid(_ timeline: AudioTimeline) -> some View {
        Canvas { context, size in
            for second in stride(from: 0, through: Int(ceil(timeline.duration)), by: rulerStep) {
                let x = x(Double(second)); var path = Path(); path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(.secondary.opacity(0.15)), lineWidth: 1)
            }
        }
    }

    private func playhead(height: CGFloat) -> some View {
        Rectangle().fill(Color.red).frame(width: 1.5, height: height).offset(x: x(model.playbackTime)).allowsHitTesting(false)
    }

    private func trackButton(_ title: String, active: Bool, color: Color = .accentColor, id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(.caption2.bold()).frame(width: 24, height: 20)
            .background(active ? color : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(active ? .white : .primary).accessibilityIdentifier(id)
    }

    private var pixelsPerSecond: CGFloat { 40 * model.timelineZoom }
    private var rulerStep: Int { model.timelineZoom >= 4 ? 1 : model.timelineZoom >= 1.5 ? 5 : 10 }
    private func x(_ seconds: Double) -> CGFloat { CGFloat(seconds) * pixelsPerSecond }
    private func timelineWidth(_ timeline: AudioTimeline) -> CGFloat { max(900, x(max(timeline.duration, 10)) + 80) }
    private func sourceName(_ id: UUID) -> String { model.audioTimeline?.sources.first(where: { $0.id == id })?.displayName ?? "Missing Source" }
}

struct AudioStudioInspector: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let track = model.audioTimeline?.tracks.first(where: { $0.id == model.selectedAudioTrackID }) {
            Section("Selected Track") {
                LabeledContent("Level") { Text("\(track.volumeDB, specifier: "%+.1f") dB").monospacedDigit() }
                Slider(value: Binding(get: { track.volumeDB }, set: { model.setTrackVolume(track.id, $0) }), in: -60...12, step: 0.5)
                    .accessibilityIdentifier("TrackVolume")
                LabeledContent("Pan") { Text("\(track.pan, specifier: "%+.2f")").monospacedDigit() }
                Slider(value: Binding(get: { track.pan }, set: { model.setTrackPan(track.id, $0) }), in: -1...1, step: 0.05)
                    .accessibilityIdentifier("TrackPan")
                HStack { meter("Peak", model.masterMeter.peakDBFS); meter("LUFS", model.masterMeter.shortTermLUFS) }
            }
            Section("Voice Processing") {
                Toggle("Bypass all effects", isOn: Binding(get: { track.effects.bypassed }, set: { _ in model.toggleTrackEffectsBypass(track.id) }))
                Toggle("Noise gate", isOn: Binding(get: { !track.effects.gate.bypassed }, set: { _ in model.toggleNoiseGate(track.id) }))
                Toggle("De-esser", isOn: Binding(get: { !track.effects.deEsser.bypassed }, set: { _ in model.toggleDeEsser(track.id) }))
                Toggle("Compressor", isOn: Binding(get: { !track.effects.compressor.bypassed }, set: { _ in model.toggleCompressor(track.id) }))
                Toggle("Limiter", isOn: Binding(get: { !track.effects.limiter.bypassed }, set: { _ in model.toggleLimiter(track.id) }))
                Text("4-band EQ · 80 Hz high-pass · speech presence and air bands").font(.caption).foregroundStyle(.secondary)
                Button("Reset Processing") { model.resetTrackEffects(track.id) }
            }
        }
        if let clip = selectedClip {
            Section("Selected Clip") {
                Toggle("Muted", isOn: Binding(get: { clip.isMuted }, set: { _ in model.toggleSelectedClipMute() }))
                LabeledContent("Gain") { Text("\(clip.gainDB, specifier: "%+.1f") dB").monospacedDigit() }
                Slider(value: Binding(get: { clip.gainDB }, set: { model.setSelectedClipGain($0) }), in: -60...24, step: 0.5)
                    .accessibilityIdentifier("ClipGain")
                LabeledContent("Speed") { Text("\(clip.speed, specifier: "%.2f")×").monospacedDigit() }
                Slider(value: Binding(get: { clip.speed }, set: { model.setSelectedClipSpeed($0) }), in: 0.25...4, step: 0.05)
                    .accessibilityIdentifier("ClipSpeed")
                LabeledContent("Pitch") { Text("\(clip.pitchSemitones, specifier: "%+.1f") st").monospacedDigit() }
                Slider(value: Binding(get: { clip.pitchSemitones }, set: { model.setSelectedClipPitch($0) }), in: -24...24, step: 0.5)
                    .accessibilityIdentifier("ClipPitch")
                LabeledContent("Fade in") { Text("\(clip.fadeIn, specifier: "%.2f") s").monospacedDigit() }
                Slider(value: Binding(get: { clip.fadeIn }, set: { model.setSelectedClipFade(inward: true, value: $0) }),
                       in: 0...max(clip.duration / 2, 0.01), step: 0.01)
                LabeledContent("Fade out") { Text("\(clip.fadeOut, specifier: "%.2f") s").monospacedDigit() }
                Slider(value: Binding(get: { clip.fadeOut }, set: { model.setSelectedClipFade(inward: false, value: $0) }),
                       in: 0...max(clip.duration / 2, 0.01), step: 0.01)
                Button(clip.isReversed ? "Restore Forward Playback" : "Reverse Audio") { model.reverseSelectedClip() }
                Toggle("Invert polarity", isOn: Binding(get: { clip.isPolarityInverted }, set: { _ in model.toggleSelectedClipPolarity() }))
                Toggle("Remove DC offset", isOn: Binding(get: { clip.removeDCOffset }, set: { _ in model.toggleSelectedClipDCRemoval() }))
                Picker("Channels", selection: Binding(get: { clip.channelMode }, set: { model.setSelectedClipChannelMode($0) })) {
                    Text("Source").tag(AudioChannelMode.source); Text("Mono").tag(AudioChannelMode.mono); Text("Stereo").tag(AudioChannelMode.stereo)
                }
                HStack { Button("Trim to Range") { model.trimSelectedClipToRange() }; Button("Crossfade Next") { model.crossfadeSelectedWithNext() } }
            }
        }
        if model.audioTimeline != nil {
            Section("Audio Delivery") {
                Picker("Format", selection: Binding(get: { model.audioExportSettings.container }, set: { model.setAudioExportContainer($0) })) {
                    Text("WAV").tag(AudioExportContainer.wav); Text("AIFF").tag(AudioExportContainer.aiff); Text("M4A / AAC").tag(AudioExportContainer.m4a)
                }
                Picker("Sample rate", selection: $model.audioExportSettings.sampleRate) {
                    Text("44.1 kHz").tag(44_100.0); Text("48 kHz").tag(48_000.0); Text("96 kHz").tag(96_000.0)
                }
                Picker("Channels", selection: $model.audioExportSettings.channelCount) { Text("Mono").tag(1); Text("Stereo").tag(2) }
                if model.audioExportSettings.container != .m4a {
                    Picker("Bit depth", selection: $model.audioExportSettings.pcmDepth) {
                        Text("16-bit PCM").tag(AudioPCMDepth.int16); Text("24-bit PCM").tag(AudioPCMDepth.int24)
                        if model.audioExportSettings.container == .wav { Text("32-bit float").tag(AudioPCMDepth.float32) }
                    }
                } else {
                    Picker("AAC bitrate", selection: $model.audioExportSettings.aacBitRate) {
                        ForEach([128_000, 192_000, 256_000, 320_000], id: \.self) { value in Text("\(value / 1_000) kbps").tag(value) }
                    }
                }
                Toggle("Normalize loudness", isOn: $model.audioExportSettings.normalizeLoudness)
                HStack { Button("Export Mix…") { model.exportAudioMix() }; Button("Export Stems…") { model.exportAudioStems() } }
                    .disabled(model.isAudioRendering)
            }
        }
    }
    private var selectedClip: AudioClip? {
        model.audioTimeline?.tracks.flatMap(\.clips).first(where: { $0.id == model.selectedAudioClipID })
    }
    private func meter(_ label: String, _ value: Double) -> some View {
        VStack(alignment: .leading) { Text(label).font(.caption2).foregroundStyle(.secondary); Text("\(value, specifier: "%.1f")").monospacedDigit() }
    }
}
