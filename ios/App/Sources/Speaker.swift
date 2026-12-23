import AVFoundation
import MediaPlayer
import SwiftUI

/// Reads an article aloud with the device's own voices, which need no network: paragraph by
/// paragraph, a section at a time to skip by, carrying on with the screen off (the `audio`
/// background mode) and answering the Lock Screen's controls.
///
/// The text is taken from the page once, when listening starts (`WebController.readableText`), so
/// nothing has to stay open: the app lets go of Wikipedia when it is out of sight.
@MainActor
final class Speaker: NSObject, ObservableObject {
    /// One thing to say: a heading, which starts a section, or a paragraph or list item.
    struct Part {
        let text: String
        let isHeading: Bool
    }

    /// Whether there is anything to listen to, playing or paused.
    @Published private(set) var active = false
    @Published private(set) var paused = false
    /// The part being said; the web view scrolls to it.
    @Published private(set) var current = 0
    /// The heading of the section being said, or the article's title before the first heading.
    @Published private(set) var section = ""
    @Published var rate: Rate = .normal {
        didSet { if active { say(from: current) } }
    }

    enum Rate: Float, CaseIterable, Identifiable {
        case slow = 0.8, normal = 1, fast = 1.25, faster = 1.5
        var id: Float { rawValue }
        var name: String { rawValue == 1 ? "1×" : String(format: "%g×", rawValue) }
    }

    private let synthesizer = AVSpeechSynthesizer()
    private var parts: [Part] = []
    private var title = ""
    private var language = "en"
    /// Bumped whenever speech is restarted, so that the callbacks of what was stopped are ignored.
    private var generation = 0
    private var queued: [ObjectIdentifier: (generation: Int, index: Int)] = [:]

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// Starts reading `parts` from the top.
    func start(_ parts: [Part], title: String, language: String) {
        guard !parts.isEmpty else { return }
        self.parts = parts
        self.title = title
        self.language = language
        active = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        takeRemoteCommands()
        say(from: 0)
    }

    func pause() {
        guard active, !paused else { return }
        synthesizer.pauseSpeaking(at: .word)
        paused = true
        showNowPlaying()
    }

    func resume() {
        guard active, paused else { return }
        if !synthesizer.continueSpeaking() { say(from: current) }
        paused = false
        showNowPlaying()
    }

    func stop() {
        guard active else { return }
        generation += 1
        synthesizer.stopSpeaking(at: .immediate)
        active = false
        paused = false
        parts = []
        queued = [:]
        letGoOfRemoteCommands()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The start of the next section, or of this one (or the one before, if this one has only
    /// just started).
    func nextSection() {
        guard active, let next = parts.indices.first(where: { $0 > current && parts[$0].isHeading }) else { return }
        say(from: next)
    }

    func previousSection() {
        guard active else { return }
        let starts = parts.indices.filter { parts[$0].isHeading && $0 <= current }
        let here = starts.last ?? 0
        say(from: current - here <= 1 ? (starts.dropLast().last ?? 0) : here)
    }

    /// Speaks everything from part `index` on, one utterance a part, so that progress is known.
    private func say(from index: Int) {
        generation += 1
        synthesizer.stopSpeaking(at: .immediate)
        queued = [:]
        current = max(0, min(index, parts.count - 1))
        section = heading(at: current)
        paused = false
        let voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode().hasPrefix(language)
                                           ? AVSpeechSynthesisVoice.currentLanguageCode() : language)
        // For tests: they would otherwise talk out loud.
        let volume = (UserDefaults.standard.object(forKey: "speechVolume") as? NSNumber)?.floatValue ?? 1
        for i in current..<parts.count {
            let utterance = AVSpeechUtterance(string: parts[i].text)
            utterance.voice = voice
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * rate.rawValue
            utterance.volume = volume
            if parts[i].isHeading {
                utterance.preUtteranceDelay = 0.3
                utterance.postUtteranceDelay = 0.2
            }
            queued[ObjectIdentifier(utterance)] = (generation, i)
            synthesizer.speak(utterance)
        }
        showNowPlaying()
    }

    private func heading(at index: Int) -> String {
        parts[...index].last(where: \.isHeading)?.text ?? title
    }

    // MARK: The Lock Screen

    private func showNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: section == title ? "Offgrid Encyclopedia" : section,
            MPNowPlayingInfoPropertyPlaybackRate: paused ? 0.0 : 1.0,
        ]
    }

    private func takeRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            if self.paused { self.resume() } else { self.pause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.nextSection(); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.previousSection(); return .success }
    }

    private func letGoOfRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand,
                        center.nextTrackCommand, center.previousTrackCommand] {
            command.removeTarget(nil)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

extension Speaker: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let (generation, index) = self.queued[key], generation == self.generation else { return }
            self.current = index
            let section = self.heading(at: index)
            if section != self.section {
                self.section = section
                self.showNowPlaying()
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let (generation, index) = self.queued.removeValue(forKey: key), generation == self.generation else { return }
            if index == self.parts.count - 1 { self.stop() } // the end of the article
        }
    }
}
