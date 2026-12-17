import Foundation

/// Character counts of streamed text. Tools stream text, not token counts.
public struct TextUnits: Sendable, Equatable {
    public var latin: Int
    public var cjk: Int
    public var toolCalls: Int

    public init(latin: Int = 0, cjk: Int = 0, toolCalls: Int = 0) {
        self.latin = latin
        self.cjk = cjk
        self.toolCalls = toolCalls
    }

    public var isEmpty: Bool { latin == 0 && cjk == 0 && toolCalls == 0 }

    public init(counting text: String) {
        self.init()
        for scalar in text.unicodeScalars {
            if Self.isCJK(scalar.value) { cjk += 1 } else { latin += 1 }
        }
    }

    /// CJK ideographs, kana, hangul and full-width punctuation.
    static func isCJK(_ value: UInt32) -> Bool {
        (0x2E80...0x9FFF).contains(value) || (0xAC00...0xD7AF).contains(value)
            || (0xF900...0xFAFF).contains(value) || (0xFF00...0xFFEF).contains(value)
            || (0x20000...0x3FFFF).contains(value)
    }
}

/// Turns character counts into tokens, and corrects itself per model whenever a request
/// ends and the tool reports the exact count.
public struct TokenEstimator: Sendable {
    struct Weights: Sendable {
        var latin, cjk, toolCall: Double
        /// How many tokens of evidence the fitted weights are worth against what is learned later.
        var confidence: Double
    }

    /// What finished requests taught about one model.
    public struct Correction: Codable, Sendable, Equatable {
        /// Exact tokens ÷ estimated tokens.
        public var factor: Double
        /// Tokens of evidence behind it.
        public var evidence: Double
    }

    /// Older evidence than this fades, so a model that changes is followed.
    static let maximumEvidence = 20_000.0

    public private(set) var corrections: [String: Correction]

    public init(corrections: [String: Correction] = [:]) {
        self.corrections = corrections.filter { (0.2...5).contains($0.value.factor) && $0.value.evidence > 0 }
    }

    /// Fitted on two weeks of local logs (first half) and checked on the second half:
    /// median error 9% (Opus 5.5) and 6% (Fable 5.2) per reply.
    static func weights(for model: String?) -> Weights {
        let model = (model ?? "").lowercased()
        if model.contains("fable") { return Weights(latin: 0.505, cjk: 1.20, toolCall: 57, confidence: 4000) }
        if model.contains("claude") || model.contains("opus") || model.contains("sonnet") || model.contains("haiku") {
            return Weights(latin: 0.476, cjk: 1.33, toolCall: 65, confidence: 4000)
        }
        return Weights(latin: 0.27, cjk: 0.65, toolCall: 20, confidence: 200)
    }

    private func base(_ units: TextUnits, model: String?) -> Double {
        let weights = Self.weights(for: model)
        return Double(units.latin) * weights.latin + Double(units.cjk) * weights.cjk
            + Double(units.toolCalls) * weights.toolCall
    }

    public func tokens(_ units: TextUnits, model: String?) -> Double {
        base(units, model: model) * (corrections[model ?? ""]?.factor ?? 1)
    }

    /// Learns from a finished request. Short replies are too noisy to learn from.
    /// Returns true when the stored factor moved.
    @discardableResult
    public mutating func learn(exact: Int, units: TextUnits, model: String?) -> Bool {
        guard let model else { return false }
        return learn(exact: exact, estimate: base(units, model: model), key: model, confidence: Self.weights(for: model).confidence)
    }

    /// CodeX sends about a token at a time. How close that is depends on the model.
    private static func pieceKey(_ model: String) -> String { "codex/" + model }

    public func tokens(pieces: Double, model: String) -> Double { pieces * (corrections[Self.pieceKey(model)]?.factor ?? 1) }

    @discardableResult
    public mutating func learn(exact: Int, pieces: Int, model: String) -> Bool {
        learn(exact: exact, estimate: Double(pieces), key: Self.pieceKey(model), confidence: 1000)
    }

    private mutating func learn(exact: Int, estimate: Double, key: String, confidence: Double) -> Bool {
        guard exact >= 80, estimate >= 40 else { return false }
        let ratio = min(max(Double(exact) / estimate, 0.2), 5)
        let known = corrections[key] ?? Correction(factor: 1, evidence: confidence)
        // Each reply counts as much as it is long.
        let weight = Double(exact) / (known.evidence + Double(exact))
        corrections[key] = Correction(
            factor: known.factor + (ratio - known.factor) * weight,
            evidence: min(known.evidence + Double(exact), Self.maximumEvidence)
        )
        return true
    }
}
