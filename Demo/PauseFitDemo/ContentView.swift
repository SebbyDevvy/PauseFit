import PauseFit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var model = DemoModel()
    @State private var isChoosing = false
    @State private var fileToSave: AudioFile?
    @State private var isSaving = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let recording = model.recording, let plan = model.plan {
                    controls(recording, plan)
                } else if let activity = model.activity {
                    ProgressView(activity)
                        .frame(maxWidth: .infinity, minHeight: 280)
                }
                sources
            }
            .padding(24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .task { if model.recording == nil { model.loadSample() } }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { model.open(url) }
        }
        .fileExporter(
            isPresented: $isSaving, document: fileToSave, contentType: .m4a, defaultFilename: savedName
        ) { result in
            if case .failure = result { model.problem = "The new version couldn't be saved." }
            fileToSave = nil
        }
        .alert(model.problem ?? "", isPresented: Binding { model.problem != nil } set: { if !$0 { model.problem = nil } }) {
            Button("OK") {}
        }
    }

    @ViewBuilder
    private func controls(_ recording: DemoModel.Recording, _ plan: TimelinePlan) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(recording.name).font(.headline).foregroundStyle(.secondary)
            Text(clock(plan.duration))
                .font(.largeTitle.bold())
                .monospacedDigit()
            Text(change(recording, plan)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)

        // a11y:ignore: the playhead shows where playback is
        TimelineView(.animation(minimumInterval: 0.1, paused: !model.isPlaying)) { _ in
            TimelineBars(
                map: recording.map, range: recording.range, plan: plan,
                version: model.version, place: model.currentPlace
            )
        }

        if recording.isAdjustable {
            Slider(
                value: Binding { model.length } set: { model.length = $0.rounded() },
                in: recording.seconds
            ) {
                Text("Length")
            } minimumValueLabel: {
                Text(clock(.seconds(recording.seconds.lowerBound)))
            } maximumValueLabel: {
                Text(clock(.seconds(recording.seconds.upperBound)))
            }
            .labelsHidden()
            .font(.subheadline.monospacedDigit())
            // VoiceOver would read the slider as a percentage, not a length.
            .accessibilityRepresentation {
                Text("Length")
                    .accessibilityValue(spoken(.seconds(model.length)))
                    .accessibilityAdjustableAction { direction in
                        let range = recording.seconds
                        let step = max(1, ((range.upperBound - range.lowerBound) / 20).rounded())
                        let length = model.length + (direction == .increment ? step : -step)
                        model.length = min(max(length, range.lowerBound), range.upperBound)
                    }
            }
        } else {
            Text("This recording has no pauses that can change, so it keeps its length.")
        }

        VStack(spacing: 16) {
            Picker("Version", selection: Binding { model.version } set: { model.choose($0) }) {
                Text("Original").tag(DemoModel.Version.original)
                Text("New").tag(DemoModel.Version.new)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Button {
                model.togglePlayback()
            } label: {
                Label(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 32)
                    // White on the light accent is hard to read in dark mode.
                    .foregroundStyle(.background)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.space, modifiers: [])
        }
        .disabled(model.activity != nil)
    }

    private var sources: some View {
        ViewThatFits(in: .horizontal) {
            HStack { sourceButtons }
            VStack(alignment: .leading) { sourceButtons }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    @ViewBuilder
    private var sourceButtons: some View {
        Button("Choose a Recording…", systemImage: "folder") { isChoosing = true }
        if model.recording != nil {
            Button("Save…", systemImage: "square.and.arrow.down") {
                Task {
                    guard let url = await model.makeFileToSave() else { return }
                    fileToSave = AudioFile(url: url)
                    isSaving = true
                }
            }
            .disabled(model.activity != nil)
        }
        if model.recording != nil, model.activity != nil { ProgressView().controlSize(.small) }
    }

    private var savedName: String {
        guard let recording = model.recording, let plan = model.plan else { return "Recording" }
        let (minutes, seconds) = Int(plan.duration.seconds.rounded()).quotientAndRemainder(dividingBy: 60)
        return "\(recording.name) \(minutes) min\(seconds > 0 ? " \(seconds) sec" : "")"
    }

    private func change(_ recording: DemoModel.Recording, _ plan: TimelinePlan) -> String {
        let difference = plan.duration.seconds.rounded() - recording.natural
        if difference == 0 { return "The original length" }
        let amount = spoken(.seconds(abs(difference)))
        return "\(amount) \(difference > 0 ? "longer" : "shorter"), all of it in the pauses"
    }
}

extension UTType {
    /// `mpeg4Audio` would save the file as .mp4, which looks like a video.
    static let m4a = UTType(filenameExtension: "m4a", conformingTo: .audio) ?? .mpeg4Audio
}

/// A finished audio file, for the save panel.
struct AudioFile: FileDocument {
    static let readableContentTypes = [UTType.m4a]
    let data: Data

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

#Preview {
    ContentView()
}
