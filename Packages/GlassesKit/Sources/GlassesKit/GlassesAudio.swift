import AVFAudio

@MainActor
public enum GlassesAudio {
    public static func configure(glassesName: String? = nil) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker])
        try session.setActive(true)
        if let glassesName, let mic = session.availableInputs?.first(where: {
            $0.portType == .bluetoothHFP && matches($0.portName, glassesName)
        }) {
            try session.setPreferredInput(mic)
        }
    }

    public static func activeRoute(glassesName: String) -> (microphone: Bool, speakers: Bool) {
        let route = AVAudioSession.sharedInstance().currentRoute
        return (
            route.inputs.contains { $0.portType == .bluetoothHFP && matches($0.portName, glassesName) },
            route.outputs.contains {
                ($0.portType == .bluetoothHFP || $0.portType == .bluetoothA2DP) && matches($0.portName, glassesName)
            }
        )
    }

    private static func matches(_ portName: String, _ glassesName: String) -> Bool {
        !glassesName.isEmpty && portName.caseInsensitiveCompare(glassesName) == .orderedSame
    }
}
