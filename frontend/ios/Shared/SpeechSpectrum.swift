import Accelerate
import Foundation

/// Splits speech into frequency bands for the equalizer, lowest first, each from 0 to 1.
public struct SpeechSpectrum {
    public static let bandCount = 16
    private static let size = 1024
    private static let sampleRate = 16_000.0

    private let transform = try? vDSP.DiscreteFourierTransform(
        count: size, direction: .forward, transformType: .complexComplex, ofType: Float.self
    )
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    private var recent = [Float](repeating: 0, count: size)
    private var bands = [Float](repeating: 0, count: bandCount)
    /// The loudest recent band, so a quiet voice moves the bars as much as a loud one.
    private var peak: Float = -30

    public init() {}

    /// - Parameter pcm: 16 kHz mono 16-bit samples, as they arrive from the microphone.
    public mutating func add(_ pcm: Data) -> [Float] {
        let samples = pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        guard !samples.isEmpty, let transform else { return bands }
        recent.append(contentsOf: vDSP.multiply(1 / 32_768, vDSP.integerToFloatingPoint(samples, floatingPointType: Float.self)))
        recent.removeFirst(recent.count - Self.size)

        let output = transform.transform(
            real: vDSP.multiply(recent, window), imaginary: [Float](repeating: 0, count: Self.size)
        )
        var levels = [Float](repeating: -90, count: Self.bandCount)
        for band in levels.indices {
            let range = Self.bins(of: band)
            let power = range.reduce(Float(0)) { max($0, output.real[$1] * output.real[$1] + output.imaginary[$1] * output.imaginary[$1]) }
            levels[band] = 10 * log10(power / Float(Self.size * Self.size / 16) + 1e-9)
        }
        // Follow a louder voice at once, and a quieter one over a few seconds.
        peak = max(levels.max() ?? peak, peak - 0.25, -42)
        for band in bands.indices {
            let level = min(max((levels[band] - (peak - 32)) / 32, 0), 1)
            // Rise quickly and fall slowly, like a real one.
            bands[band] += (level - bands[band]) * (level > bands[band] ? 0.75 : 0.35)
        }
        return bands
    }

    /// Evenly spaced to the ear, over the range a voice uses.
    private static func bins(of band: Int) -> ClosedRange<Int> {
        let edge = { (step: Int) in 90.0 * pow(5_200.0 / 90.0, Double(step) / Double(bandCount)) }
        let width = sampleRate / Double(size)
        let first = Int((edge(band) / width).rounded())
        return first...max(first, Int((edge(band + 1) / width).rounded()) - 1)
    }
}
