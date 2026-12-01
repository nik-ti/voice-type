// Speeds up cleanup by guessing that the next words of the reply are copied from the transcript.
// The model checks a whole guessed chunk in one step and keeps the part it agrees with, so the text is
// what plain word-by-word generation would write (temperature 0), just produced in fewer model steps.
import MLX
import MLXLMCommon

enum TranscriptLookaheadGenerator {
    /// How many guessed tokens the model checks per step; 16 measured fastest (a step costs about 3 single-token steps).
    static let guessLength = 16
    /// Longest run of recent reply tokens used to find our place in the transcript.
    static let longestMatch = 3

    struct Result {
        let tokens: [Int]
        let modelSteps: Int
        let promptSeconds: Double
        let writingSeconds: Double
    }

    /// `input` holds the prompt tokens not yet in `cache`; `transcriptTokens` is where guesses are copied from.
    /// Returns nil when the cache cannot be rewound, so the caller can use plain generation instead.
    static func generate(model: any LanguageModel, input: LMInput, cache: [KVCache],
                         transcriptTokens: [Int], maxTokens: Int, stopTokens: Set<Int>) throws -> Result? {
        guard !cache.isEmpty, cache.allSatisfy(\.isTrimmable) else { return nil }

        // Read the prompt, keeping its last tokens for the first model step.
        let started = ContinuousClock.now
        let promptLogits: MLXArray
        switch try model.prepare(input, cache: cache, windowSize: 512) {
        case .tokens(let rest):
            promptLogits = model(rest[text: .newAxis], cache: cache, state: nil).logits
        case .logits(let result):
            promptLogits = result.logits
        }
        var pending = [MLX.argMax(promptLogits[0, -1], axis: -1).item(Int.self)]
        let promptDone = ContinuousClock.now

        var reply: [Int] = []
        var steps = 0
        var searchFrom = 0
        while true {
            try Task.checkCancellation()
            let next = pending[0]
            if stopTokens.contains(next) { break }
            reply.append(next)
            if reply.count >= maxTokens { break }

            let (guess, matchEnd) = guessNextTokens(after: reply, in: transcriptTokens, searchFrom: searchFrom)
            let stepTokens = [next] + guess
            let logits = model(LMInput.Text(tokens: MLXArray(stepTokens.map(Int32.init)))[text: .newAxis],
                               cache: cache, state: nil).logits
            let predicted = MLX.argMax(logits[0], axis: -1).asArray(Int32.self).map(Int.init)
            steps += 1

            // predicted[i] is the model's token after stepTokens[0...i]; keep guesses until the first disagreement.
            var accepted = 0
            while accepted < guess.count, guess[accepted] == predicted[accepted] { accepted += 1 }
            let rejected = guess.count - accepted
            if rejected > 0 { for layer in cache { _ = layer.trim(rejected) } }
            if accepted > 0, let matchEnd { searchFrom = matchEnd - guess.count + accepted }

            var finished = false
            for token in guess.prefix(accepted) {
                if stopTokens.contains(token) || reply.count >= maxTokens { finished = true; break }
                reply.append(token)
            }
            if finished { break }
            pending = [predicted[accepted]]
        }
        return Result(tokens: reply, modelSteps: steps, promptSeconds: seconds(started, promptDone),
                      writingSeconds: seconds(promptDone, ContinuousClock.now))
    }

    private static func seconds(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Double {
        let elapsed = (to - from).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    /// Finds the latest reply tokens in the transcript and returns the tokens that follow them there.
    /// Prefers a match at or after the previous one, because dictation is cleaned in reading order.
    static func guessNextTokens(after reply: [Int], in transcript: [Int], searchFrom: Int) -> (guess: [Int], matchEnd: Int?) {
        for length in stride(from: min(longestMatch, reply.count), through: 1, by: -1) {
            let tail = Array(reply.suffix(length))
            var best: Int?
            var start = 0
            while start + length <= transcript.count {
                if transcript[start] == tail[0], Array(transcript[start..<(start + length)]) == tail {
                    let end = start + length
                    if end >= searchFrom { best = end; break }
                    if best == nil { best = end }
                }
                start += 1
            }
            if let end = best, end < transcript.count {
                let guess = Array(transcript[end..<min(end + guessLength, transcript.count)])
                return (guess, end + guess.count)
            }
        }
        return ([], nil)
    }
}
