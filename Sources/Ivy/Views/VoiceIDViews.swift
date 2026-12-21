import SwiftUI
import IvyCore

/// Settings › Voice: set up, turn off or forget Voice ID. Hidden when this build has no voice model.
struct VoiceIDRow: View {
    @ObservedObject var voiceID: VoiceID
    let wakeWord: WakeWordController
    @State private var settingUp = false
    @State private var confirmingForget = false

    var body: some View {
        if voiceID.isAvailable {
            Group {
                if let profile = voiceID.profile {
                    Toggle(isOn: Binding(get: { profile.enabled }, set: { voiceID.setEnabled($0) })) {
                        Text("Wake Only for My Voice")
                        Text("“Hey Ivy” from a TV or someone else is ignored. Set up \(profile.createdAt.formatted(date: .abbreviated, time: .omitted)).")
                    }
                    Button("Forget My Voice…", role: .destructive) { confirmingForget = true }
                } else {
                    LabeledContent {
                        Button("Set Up…") { settingUp = true }
                    } label: {
                        Text("Recognize My Voice")
                        Text("“Hey Ivy” wakes Ivy only for you. You say it four times; only a voice fingerprint is kept, on this Mac.")
                    }
                }
                if let notice = voiceID.notice {
                    Label(notice, systemImage: IvyTheme.attentionSymbol).foregroundStyle(IvyTheme.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .sheet(isPresented: $settingUp) {
                VoiceIDEnrolmentView(voiceID: voiceID, wakeWord: wakeWord, recorder: SystemVoiceClipRecorder())
            }
            .confirmationDialog("Forget your voice?", isPresented: $confirmingForget) {
                Button("Forget My Voice", role: .destructive, action: voiceID.forget)
            } message: {
                Text("Ivy deletes your voice fingerprint, and “Hey Ivy” wakes it for anyone again.")
            }
        }
    }
}

/// Four recordings of "Hey Ivy". Wake listening is paused while each one records.
struct VoiceIDEnrolmentView: View {
    @StateObject private var enrolment: VoiceIDEnrolment
    @Environment(\.dismiss) private var dismiss

    init(voiceID: VoiceID, wakeWord: WakeWordController, recorder: any VoiceClipRecording) {
        _enrolment = StateObject(wrappedValue: VoiceIDEnrolment(voiceID: voiceID, recorder: recorder) { [weak wakeWord] busy in
            wakeWord?.setSuspended(busy, reason: "voice-id-setup")
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set Up Voice ID").font(IvyTheme.titleFont)
            Text("Press Record and say “Hey Ivy” the way you normally would. Do it four times. Ivy keeps only a voice fingerprint on this Mac, never the recording.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ProgressView(value: Double(enrolment.clips), total: Double(VoiceID.enrolmentClips)) {
                Text(enrolment.saving ? "Saving…" : "\(enrolment.clips) of \(VoiceID.enrolmentClips)")
            }
            .tint(IvyTheme.ivy)
            if let problem = enrolment.problem {
                Label(problem, systemImage: IvyTheme.attentionSymbol).foregroundStyle(IvyTheme.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button(enrolment.recording ? "Listening…" : "Record") { Task { await enrolment.record() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(enrolment.recording || enrolment.saving)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onChange(of: enrolment.finished) { if enrolment.finished { dismiss() } }
    }
}
