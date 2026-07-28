import Foundation

struct RecordingFeedback: Equatable {
    let elapsed: TimeInterval
    let levels: [Double]
}

enum DictationState: Equatable {
    case idle
    case recording(RecordingFeedback, mode: DictationMode)
    case processing(DictationMode)
    case inserted
    case usedRawTranscription
    case copiedToClipboard
    case cancelled
    /// Composition failed after a successful transcription. The raw spoken
    /// request was saved to history and nothing was inserted.
    case composeFailed(String)
    case fatalFailure(String)
}

@MainActor
protocol PillPresenting: AnyObject {
    func present(_ state: DictationState)
}
