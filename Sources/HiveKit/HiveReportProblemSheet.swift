#if canImport(SwiftUI)
import SwiftUI
#if canImport(PhotosUI)
import PhotosUI
#endif

/// Shared "Report a problem" sheet (Hive build 7, 2026-12-06): captures a note, optional screenshot, and app/version
/// metadata, then files a task through the supplied `HiveProblemSink`.
public struct HiveReportProblemSheet: View {
    public let app: String
    public let version: String
    public let appState: [String: String]
    public let sink: any HiveProblemSink
    public let onSubmitted: (@Sendable (HiveProblemTask) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var screenshotData: Data?
    #if canImport(PhotosUI)
    @State private var selectedPhoto: PhotosPickerItem?
    #endif
    @State private var submitting = false
    @State private var errorMessage: String?

    public init(
        app: String,
        version: String,
        appState: [String: String] = [:],
        sink: any HiveProblemSink,
        onSubmitted: (@Sendable (HiveProblemTask) -> Void)? = nil
    ) {
        self.app = app
        self.version = version
        self.appState = appState
        self.sink = sink
        self.onSubmitted = onSubmitted
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("App") {
                    LabeledContent("Name", value: HiveApp.shown(app))
                    LabeledContent("Version", value: version)
                }

                Section("What went wrong?") {
                    TextEditor(text: $note)
                        .frame(minHeight: 120)
                        .accessibilityIdentifier("report-problem-note")
                }

                #if canImport(PhotosUI)
                Section("Screenshot (optional)") {
                    let hasScreenshot = screenshotData != nil
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label(
                            hasScreenshot ? "Change screenshot" : "Attach screenshot",
                            systemImage: "photo"
                        )
                    }
                    .onChange(of: selectedPhoto) { _, item in
                        guard let item else { return }
                        Task {
                            screenshotData = try? await item.loadTransferable(type: Data.self)
                        }
                    }

                    if screenshotData != nil {
                        HStack {
                            Label("Screenshot attached", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Remove", role: .destructive) {
                                screenshotData = nil
                                selectedPhoto = nil
                            }
                        }
                    }
                }
                #endif

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("report-problem-error")
                    }
                }
            }
            .navigationTitle("Report a problem")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(submitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(submitting ? "Sending…" : "Send") {
                        submit()
                    }
                    .disabled(submitting || note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("report-problem-send")
                }
            }
        }
    }

    private func submit() {
        submitting = true
        errorMessage = nil
        let report = HiveProblemReport(
            app: app,
            version: version,
            note: note,
            screenshotData: screenshotData,
            appState: appState
        )
        Task {
            do {
                let task = try await sink.submit(report)
                onSubmitted?(task)
                dismiss()
            } catch {
                errorMessage = HiveErrorText.words(error)
                submitting = false
            }
        }
    }
}
#endif
