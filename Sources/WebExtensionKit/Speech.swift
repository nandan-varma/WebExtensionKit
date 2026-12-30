// This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL
// was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Foundation

/// `chrome.tts` on macOS speech. Each utterance gets an ID; `finished(_:)` answers once it ends with Chrome's event
/// type for how it ended (`end`, `interrupted` or `cancelled`).
@MainActor
final class Speech: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var nextID = 1
    private var utterances: [ObjectIdentifier: (id: Int, owner: ObjectIdentifier)] = [:]
    private var outcomes: [Int: String] = [:]
    private var waiters: [Int: [CheckedContinuation<String, Never>]] = [:]

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    var isSpeaking: Bool { synthesizer.isSpeaking }

    /// Starts speaking `text` and returns its ID. Without `enqueue` it interrupts whatever is being said.
    func speak(_ text: String, enqueue: Bool, voiceName: String?, language: String?, rate: Double?, pitch: Double?,
               volume: Double?, owner: ObjectIdentifier) throws -> Int {
        guard text.count <= 32_768 else { throw ExtensionHostError.invalidArguments("Utterance is longer than 32,768 characters.") }
        if !enqueue, synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        let utterance = AVSpeechUtterance(string: text)
        if let voiceName, let voice = AVSpeechSynthesisVoice.speechVoices().first(where: { $0.name == voiceName }) {
            utterance.voice = voice
        } else if let language {
            utterance.voice = AVSpeechSynthesisVoice(language: language)
        }
        // Chrome's rate is 0.1…10 with 1 as normal; AVSpeech's is 0…1 with 0.5 as normal.
        if let rate { utterance.rate = Float(min(max(0.5 * rate, 0.1), 1)) * AVSpeechUtteranceMaximumSpeechRate }
        if let pitch { utterance.pitchMultiplier = Float(min(max(pitch, 0.5), 2)) }
        if let volume { utterance.volume = Float(min(max(volume, 0), 1)) }
        let id = nextID
        nextID += 1
        utterances[ObjectIdentifier(utterance)] = (id, owner)
        synthesizer.speak(utterance)
        return id
    }

    /// Waits for utterance `id` to end and answers how it ended.
    func finished(_ id: Int) async -> String {
        if let outcome = outcomes.removeValue(forKey: id) { return outcome }
        guard utterances.values.contains(where: { $0.id == id }) else { return "cancelled" }
        return await withCheckedContinuation { waiters[id, default: []].append($0) }
    }

    /// Stops speech `owner` started.
    func stop(owner: ObjectIdentifier) {
        guard utterances.values.contains(where: { $0.owner == owner }) else { return }
        synthesizer.stopSpeaking(at: .immediate)
    }

    func pause() { synthesizer.pauseSpeaking(at: .word) }
    func resume() { synthesizer.continueSpeaking() }

    /// Chrome's `tts.getVoices()` for the voices installed on the Mac.
    static func voices() -> [[String: Any]] {
        AVSpeechSynthesisVoice.speechVoices().map { voice in
            ["voiceName": voice.name, "lang": voice.language, "remote": false,
             "eventTypes": ["start", "end", "interrupted", "cancelled", "pause", "resume"]]
        }
    }

    private func finish(_ utterance: ObjectIdentifier, as outcome: String) {
        guard let (id, _) = utterances.removeValue(forKey: utterance) else { return }
        if let waiting = waiters.removeValue(forKey: id) {
            for waiter in waiting { waiter.resume(returning: outcome) }
        } else {
            outcomes[id] = outcome
            if outcomes.count > 64, let oldest = outcomes.keys.min() { outcomes.removeValue(forKey: oldest) }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in finish(key, as: "end") }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in finish(key, as: "interrupted") }
    }
}
