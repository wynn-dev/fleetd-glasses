import AVFoundation
import Speech

/// The two permissions voice needs. The app's Info.plist must hold `NSMicrophoneUsageDescription` and
/// `NSSpeechRecognitionUsageDescription`: the system ends an app that asks without them.
public enum VoicePermissions {
    public enum Status: Sendable, Equatable {
        case granted, denied, undetermined
    }

    public static var microphone: Status {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        default: .undetermined
        }
    }

    public static var speechRecognition: Status {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: .granted
        case .denied, .restricted: .denied
        default: .undetermined
        }
    }

    /// Asks for both, the microphone first, showing the system's prompts only where the person hasn't answered yet.
    /// `true` when both are allowed. The listener asks by itself on first use; call this to ask at a better moment.
    @discardableResult
    public static func request() async -> Bool {
        guard await requestMicrophone() else { return false }
        return await requestSpeechRecognition()
    }

    @discardableResult
    public static func requestMicrophone() async -> Bool {
        switch microphone {
        case .granted: true
        case .denied: false
        case .undetermined: await AVAudioApplication.requestRecordPermission()
        }
    }

    @discardableResult
    public static func requestSpeechRecognition() async -> Bool {
        switch speechRecognition {
        case .granted: return true
        case .denied: return false
        case .undetermined:
            // The system answers on a queue of its own.
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        }
    }
}
