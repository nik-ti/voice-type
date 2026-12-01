// Speeds up cleanup by guessing that the next words of the reply are copied from the transcript.
// The model checks a whole guessed chunk in one step and keeps the part it agrees with, so the text is
// what plain word-by-word generation would write (temperature 0), just produced in fewer model steps.
import MLX
import MLXLMCommon

enum TranscriptLookaheadGenerator {
    /// On this Mac a step checking 1–2 tokens costs about the same as plain generation (~45 ms), while 8 to 33
    /// tokens all cost about 120 ms. So guesses are either full size (32) when the last one matched,
    /// or a single cheap token right after a miss.
    static let guessLength = 32
    static let cautiousGuessLength = 1
    /// Longest run of recent reply words (punctuation ignored) used to find our place in the transcript.
    static let longestMatch = 3

    struct Result {
        let tokens: [Int]
        let modelSteps: Int
        let promptSeconds: Double
        let writingSeconds: Double
    }

    /// `input` holds the prompt tokens not yet in `cache`; guesses are copied from `transcriptTokens`.
    /// `isPunctuation` marks punctuation/whitespace-only tokens, which place-finding ignores, so a comma the model
    /// adds or drops does not lose our place. Returns nil when the cache cannot be rewound (use plain generation).
    static func generate(model: any LanguageModel, input: LMInput, cache: [KVCache],
                         transcriptTokens: [Int], maxTokens: Int, stopTokens: Set<Int>,
                         isPunctuation: (Int) -> Bool) throws -> Result? {
        guard !cache.isEmpty, cache.allSatisfy(\.isTrimmable) else { return nil }

        // Read the prompt and take the model's first reply token.
        let started = ContinuousClock.now
        let promptLogits: MLXArray
        switch try model.prepare(input, cache: cache, windowSize: 512) {
        case .tokens(let rest):
            promptLogits = model(rest[text: .newAxis], cache: cache, state: nil).logits
        case .logits(let result):
            promptLogits = result.logits
        }
        var pending = MLX.argMax(promptLogits[0, -1], axis: -1).item(Int.self)
        let promptDone = ContinuousClock.now

        let transcript = WordIndex(tokens: transcriptTokens, isPunctuation: isPunctuation)
        var reply: [Int] = []
        var steps = 0
        var searchFrom = 0
        var guessLimit = guessLength
        while true {
            try Task.checkCancellation()
            if stopTokens.contains(pending) { break }
            reply.append(pending)
            if reply.count >= maxTokens { break }

            let (fullGuess, fullMatchEnd) = guessNextTokens(after: reply, in: transcript, searchFrom: searchFrom,
                                                            isPunctuation: isPunctuation)
            let guess = Array(fullGuess.prefix(guessLimit))
            let stepTokens = [pending] + guess
            let logits = model(LMInput.Text(tokens: MLXArray(stepTokens.map(Int32.init)))[text: .newAxis],
                               cache: cache, state: nil).logits
            let predicted = MLX.argMax(logits[0], axis: -1).asArray(Int32.self).map(Int.init)
            steps += 1

            // predicted[i] is the model's token after stepTokens[0...i]; keep guesses until the first disagreement.
            var accepted = 0
            while accepted < guess.count, guess[accepted] == predicted[accepted] { accepted += 1 }
            let rejected = guess.count - accepted
            if rejected > 0 { for layer in cache { _ = layer.trim(rejected) } }
            if accepted > 0, let fullMatchEnd { searchFrom = fullMatchEnd - fullGuess.count + accepted }
            if !guess.isEmpty { guessLimit = accepted == guess.count ? guessLength : cautiousGuessLength }

            var finished = false
            for token in guess.prefix(accepted) {
                if stopTokens.contains(token) || reply.count >= maxTokens { finished = true; break }
                reply.append(token)
            }
            if finished { break }
            pending = predicted[accepted]
        }
        return Result(tokens: reply, modelSteps: steps, promptSeconds: seconds(started, promptDone),
                      writingSeconds: seconds(promptDone, ContinuousClock.now))
    }

    private static func seconds(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Double {
        let elapsed = (to - from).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    /// The transcript's tokens plus the positions of its word tokens (everything except punctuation and whitespace).
    struct WordIndex {
        let tokens: [Int]
        let wordPositions: [Int]

        init(tokens: [Int], isPunctuation: (Int) -> Bool) {
            self.tokens = tokens
            wordPositions = tokens.indices.filter { !isPunctuation(tokens[$0]) }
        }
    }

    /// Finds the reply's latest words in the transcript and returns the tokens that follow them there.
    /// A match at or after the previous one is preferred, because dictation is cleaned in reading order.
    static func guessNextTokens(after reply: [Int], in transcript: WordIndex, searchFrom: Int,
                                isPunctuation: (Int) -> Bool) -> (guess: [Int], matchEnd: Int?) {
        var recentWords: [Int] = []
        for token in reply.reversed() where !isPunctuation(token) {
            recentWords.insert(token, at: 0)
            if recentWords.count == longestMatch { break }
        }
        let replyEndsWithPunctuation = reply.last.map(isPunctuation) ?? false
        for length in stride(from: recentWords.count, through: 1, by: -1) {
            guard var end = matchEnd(of: Array(recentWords.suffix(length)), in: transcript, searchFrom: searchFrom) else { continue }
            // The reply already has its own punctuation here; continue from the transcript's next word.
            if replyEndsWithPunctuation {
                while end < transcript.tokens.count, isPunctuation(transcript.tokens[end]) { end += 1 }
            }
            guard end < transcript.tokens.count else { continue }
            let guess = Array(transcript.tokens[end..<min(end + guessLength, transcript.tokens.count)])
            return (guess, end + guess.count)
        }
        return ([], nil)
    }

    /// Transcript position just after `words`, preferring the first match at or after `searchFrom`.
    private static func matchEnd(of words: [Int], in transcript: WordIndex, searchFrom: Int) -> Int? {
        let positions = transcript.wordPositions
        guard !words.isEmpty, words.count <= positions.count else { return nil }
        var fallback: Int?
        for start in 0...(positions.count - words.count) {
            guard (0..<words.count).allSatisfy({ transcript.tokens[positions[start + $0]] == words[$0] }) else { continue }
            let end = positions[start + words.count - 1] + 1
            if end >= searchFrom { return end }
            if fallback == nil { fallback = end }
        }
        return fallback
    }
}
