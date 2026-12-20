import AVFoundation
import Foundation

/// Priorité du son. La musique ou le podcast de l’utilisateur garde son volume normal ;
/// il n’est baissé que pendant qu’une voix parle (annonce, guidage, ami à l’intercom, sirène),
/// puis remonte dès qu’elle se tait.
@MainActor
enum AudioFocus {
    private static var category: AVAudioSession.Category = .playback
    private static var mode: AVAudioSession.Mode = .default
    private static var options: AVAudioSession.CategoryOptions = [.mixWithOthers]
    private static var holders: Set<String> = []
    /// Sons de l’appli : arrêtés un instant quand il faut rendre le volume aux autres applis.
    static weak var sounds: SoundEngine?

    /// Configuration de base (lecture seule, ou intercom avec micro). Jamais d’atténuation ici.
    static func configure(_ c: AVAudioSession.Category, mode m: AVAudioSession.Mode = .default,
                          options o: AVAudioSession.CategoryOptions = [], activate: Bool = true) {
        category = c; mode = m
        options = o.subtracting(.duckOthers).union(.mixWithOthers)
        apply()
        if activate { try? AVAudioSession.sharedInstance().setActive(true) }
    }

    /// Une voix commence : la musique des autres applis est baissée.
    static func hold(_ who: String) {
        guard holders.insert(who).inserted, holders.count == 1 else { return }
        apply()
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    /// Une voix se tait : quand plus aucune ne parle, la musique revient à son volume normal.
    static func release(_ who: String) {
        guard holders.remove(who) != nil, holders.isEmpty else { return }
        apply()
        // iOS ne remonte le volume des autres applis qu’à la désactivation de la session.
        // Pendant l’intercom (micro ouvert), on ne coupe rien : le changement d’options suffit.
        guard category == .playback else { return }
        let wasRunning = sounds?.pauseForSession() ?? false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if wasRunning { sounds?.resumeAfterSession() }
    }

    private static func apply() {
        let o = holders.isEmpty ? options : options.union(.duckOthers)
        try? AVAudioSession.sharedInstance().setCategory(category, mode: mode, options: o)
    }
}

/// Sons de l’appli, synthétisés en direct : moteur virtuel, bips de marge, sirène, klaxon.
@MainActor
final class SoundEngine {
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let state = SynthState()

    init() {
        // Moteur virtuel et bips se mélangent à la musique sans la baisser.
        AudioFocus.configure(.playback, activate: false)
        let format = engine.outputNode.inputFormat(forBus: 0)
        let sr = format.sampleRate > 0 ? format.sampleRate : 48000
        let node = Self.makeSource(state: state, sampleRate: sr)
        source = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1))
        // L’intercom ou le casque changent la configuration audio : iOS arrête le moteur, on le relance.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.state.lock.lock(); let on = self.state.engineOn || self.state.sirenOn || !self.state.beeps.isEmpty; self.state.lock.unlock()
                if on { self.run() }
            }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            guard let code = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  code == AVAudioSession.InterruptionType.ended.rawValue,
                  let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                  AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) else { return }
            Task { @MainActor in self?.resumeAfterSession() }
        }
        AudioFocus.sounds = self
    }

    /// Hors acteur principal : le bloc de rendu tourne sur le fil audio temps réel.
    nonisolated private static func makeSource(state st: SynthState, sampleRate sr: Double) -> AVAudioSourceNode {
        AVAudioSourceNode { _, _, frameCount, ablPointer -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(ablPointer)
            for frame in 0..<Int(frameCount) {
                let s = st.next(sampleRate: sr)
                for buf in abl { buf.mData?.assumingMemoryBound(to: Float.self)[frame] = s }
            }
            return noErr
        }
    }

    /// Arrêt bref pendant que la session audio rend le volume aux autres applis.
    func pauseForSession() -> Bool {
        guard engine.isRunning else { return false }
        engine.pause()
        return true
    }

    /// Relancé seulement si un son continu en a besoin (moteur virtuel, sirène) ; un bip relance tout seul.
    func resumeAfterSession() {
        state.lock.lock(); let on = state.engineOn || state.sirenOn || !state.beeps.isEmpty; state.lock.unlock()
        if on { run() }
    }

    private func run() {
        try? AVAudioSession.sharedInstance().setActive(true)
        if !engine.isRunning { try? engine.start() }
    }

    func setEngine(on: Bool, style: EngineStyle) {
        state.lock.lock(); state.engineOn = on; state.style = style; state.lock.unlock()
        if on { run() }
    }

    func updateEngine(speed: Double) {
        state.lock.lock(); state.speed = speed; state.lock.unlock()
    }

    func beep(frequency: Double = 990, duration: Double = 0.08, volume: Float = 0.25) {
        run()
        state.lock.lock()
        state.beeps.append(.init(freq: frequency, remaining: duration, volume: volume))
        state.lock.unlock()
    }

    func horn() {
        beep(frequency: 440, duration: 0.45, volume: 0.35)
        beep(frequency: 554, duration: 0.45, volume: 0.35)
    }

    func siren(_ on: Bool) {
        if on { AudioFocus.hold("siren"); run() } else { AudioFocus.release("siren") }
        state.lock.lock(); state.sirenOn = on; state.lock.unlock()
    }
}

/// État partagé avec le fil audio temps réel (protégé par un verrou).
final class SynthState: @unchecked Sendable {
    struct Beep { var freq: Double; var remaining: Double; var volume: Float; var phase: Double = 0 }
    let lock = NSLock()
    var engineOn = false
    var style = EngineStyle.electric
    var speed = 0.0
    var sirenOn = false
    var beeps: [Beep] = []
    private var p1 = 0.0, p2 = 0.0, lfo = 0.0, sirenPhase = 0.0, sirenT = 0.0, gain: Float = 0

    func next(sampleRate sr: Double) -> Float {
        lock.lock(); defer { lock.unlock() }
        var out: Float = 0
        if engineOn {
            let base: (Double, Double) = {
                switch style {
                case .electric: (180, 26)
                case .vtwin: (38, 5.5)
                case .turbine: (420, 48)
                case .retro: (120, 14)
                }
            }()
            let f = base.0 + min(speed, 30) * base.1
            p1 += f / sr; p2 += f * 1.5 / sr; lfo += 9 / sr
            p1 -= floor(p1); p2 -= floor(p2); lfo -= floor(lfo)
            var s: Double
            switch style {
            case .vtwin: s = (2 * p1 - 1) * (0.5 + 0.5 * sin(2 * .pi * lfo))
            case .turbine: s = (abs(4 * p1 - 2) - 1) * 0.7 + sin(2 * .pi * p2) * 0.3
            case .retro: s = (p1 < 0.5 ? 1 : -1) * 0.5 + sin(2 * .pi * p2) * 0.3
            case .electric: s = sin(2 * .pi * p1) * 0.7 + sin(2 * .pi * p2) * 0.3
            }
            let target = Float(0.05 + min(speed, 25) / 25 * 0.12)
            gain += (target - gain) * 0.001
            out += Float(s) * gain
        }
        if sirenOn {
            sirenT += 1 / sr
            let f = 700 + 700 * (0.5 + 0.5 * sin(2 * .pi * sirenT / 0.9))
            sirenPhase += f / sr; sirenPhase -= floor(sirenPhase)
            out += Float(2 * sirenPhase - 1) * 0.22
        }
        for i in beeps.indices {
            beeps[i].phase += beeps[i].freq / sr
            beeps[i].phase -= floor(beeps[i].phase)
            out += (beeps[i].phase < 0.5 ? 1 : -1) * beeps[i].volume * 0.5
            beeps[i].remaining -= 1 / sr
        }
        beeps.removeAll { $0.remaining <= 0 }
        return max(-1, min(1, out))
    }
}

/// Annonces vocales : volume qui monte avec la vitesse.
@MainActor
final class VoiceAnnouncer: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var releaseTask: Task<Void, Never>?
    /// Faux : plus aucune annonce ; celle en cours s’arrête.
    var enabled = true {
        didSet { if !enabled { synth.stopSpeaking(at: .immediate) } }
    }

    override init() {
        super.init()
        synth.delegate = self
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        Task { @MainActor in self.releaseTask?.cancel(); AudioFocus.hold("voice") }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    /// Petite attente : deux annonces qui se suivent ne font pas remonter puis redescendre la musique.
    private func finished() {
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled, !self.synth.isSpeaking else { return }
            AudioFocus.release("voice")
        }
    }

    func say(_ text: String, speed: Double = 0, urgent: Bool = false) {
        guard enabled, !text.isEmpty else { return }
        if urgent { synth.stopSpeaking(at: .immediate) }
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: L10n.language.speechCode)
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        u.volume = Float(max(0.55, min(1, 0.55 + speed / 25 * 0.45)))
        synth.speak(u)
    }
}
