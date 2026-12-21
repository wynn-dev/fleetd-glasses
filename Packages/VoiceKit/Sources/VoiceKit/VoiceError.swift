import Foundation

/// Why listening couldn't start or stopped early.
public enum VoiceError: Error, Sendable, Equatable, LocalizedError {
    /// The person hasn't allowed the microphone.
    case microphoneDenied
    /// The person hasn't allowed speech recognition.
    case speechRecognitionDenied
    /// There is no microphone to hear from: no input route, or an audio session that can't record.
    case noMicrophone
    /// This device can't transcribe the language on its own.
    case recognitionUnavailable
    /// The microphone was cut off mid-utterance, such as the glasses disconnecting. What was heard is dropped.
    case interrupted
    /// Anything else, in the system's words.
    case failed(String)

    init(_ error: any Error) {
        self = error as? VoiceError ?? .failed(error.localizedDescription)
    }

    /// One plain sentence the app can show or say.
    public var errorDescription: String? {
        switch self {
        case .microphoneDenied: "Allow the microphone in Settings to talk to your leads."
        case .speechRecognitionDenied: "Allow speech recognition in Settings to talk to your leads."
        case .noMicrophone: "No microphone is connected."
        case .recognitionUnavailable: "This device can't turn speech into text for your language yet."
        case .interrupted: "The microphone cut out. Say that again."
        case .failed(let reason): reason
        }
    }
}
