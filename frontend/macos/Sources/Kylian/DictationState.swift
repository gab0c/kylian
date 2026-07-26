import Foundation

struct RecordingFeedback: Equatable {
    let elapsed: TimeInterval
    let levels: [Double]
}

enum DictationState: Equatable {
    case idle
    case recording(RecordingFeedback)
    case processing
    case inserted
    case usedRawTranscription
    case copiedToClipboard
    case cancelled
    case fatalFailure(String)
}

@MainActor
protocol PillPresenting: AnyObject {
    func present(_ state: DictationState)
}
