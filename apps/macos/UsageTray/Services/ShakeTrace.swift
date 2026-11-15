import CoreGraphics
import Foundation

/// A recording of what the pointing device actually sent.
///
/// The reason this exists is `design.md` §10.3 and §10.5: twice now, a green
/// test suite has certified a dead feature, because both times the tests
/// built their input out of the same assumption the code was wrong about — a
/// square wave no device produces, and a unit derived from the function under
/// test. Synthetic input can only confirm what we already believe.
///
/// A trace is evidence we did not invent. Replaying one is the only way to
/// assert that a gesture a person actually performed is one the recognizer
/// actually fires on.
struct ShakeTrace: Codable, Equatable {
    struct Sample: Codable, Equatable {
        let x: Double
        let y: Double
        /// Seconds from the start of the recording, so a trace is comparable
        /// across machines and reboots.
        let t: TimeInterval
    }

    /// What the person was doing — "brisk shake", "dragging a slider".
    /// Half the value of the corpus is that each trace says what it is.
    var label: String
    var recordedAt: Date
    var samples: [Sample]

    var duration: TimeInterval {
        guard let last = samples.last, let first = samples.first else { return 0 }
        return last.t - first.t
    }

    /// Events per second, as delivered. The number every per-event threshold
    /// is silently a function of.
    var eventRate: Double {
        guard duration > 0 else { return 0 }
        return Double(samples.count - 1) / duration
    }

    /// Replays the trace through a recognizer and returns how many times it
    /// fired.
    func replay(into recognizer: ShakeGestureRecognizer) -> Int {
        var fires = 0
        for sample in samples where recognizer.feed(position: CGPoint(x: sample.x, y: sample.y), timestamp: sample.t) {
            fires += 1
        }
        return fires
    }

    /// The same physical motion, redelivered at a different event rate.
    ///
    /// This is what makes rate-invariance testable (`docs/dropsini-prd.md` §7.3): one
    /// recorded gesture, replayed as a 60 Hz mouse, a 125 Hz mouse and a
    /// 1000 Hz one, must produce the same verdict. Positions are linearly
    /// interpolated — the cursor path is unchanged, only how often it is
    /// sampled.
    func resampled(to rate: Double) -> ShakeTrace {
        guard rate > 0, samples.count > 1, duration > 0 else { return self }

        let start = samples[0].t
        let step = 1.0 / rate
        var resampled: [Sample] = []
        var index = 0
        var t = start

        while t <= samples[samples.count - 1].t {
            while index < samples.count - 2, samples[index + 1].t < t {
                index += 1
            }
            let a = samples[index]
            let b = samples[index + 1]
            let span = b.t - a.t
            let progress = span > 0 ? (t - a.t) / span : 0
            resampled.append(Sample(
                x: a.x + (b.x - a.x) * progress,
                y: a.y + (b.y - a.y) * progress,
                t: t
            ))
            t += step
        }

        return ShakeTrace(label: "\(label) @\(Int(rate))Hz", recordedAt: recordedAt, samples: resampled)
    }
}
