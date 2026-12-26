import FoundationModels
import EaveDomain
import Observation

// The daily brief's optional Apple Intelligence phrasing (ADR 0016).
//
// FoundationModels is an Apple system framework. Eave uses the on-device `SystemLanguageModel.default` only, passes
// it nothing but the brief's display-safe facts, never logs the prompt or the output, and never acts on the output.

enum DailyBriefSettings {
    static let enabledKey = "today.brief.enabled"
    static let appleIntelligenceKey = "today.brief.apple-intelligence"
}

/// Whether the on-device model can write the brief, and why not.
enum BriefModelAvailability: Equatable {
    case available
    case unavailable(String)

    static var current: BriefModelAvailability {
        switch SystemLanguageModel.default.availability {
        case .available: .available
        case .unavailable(.deviceNotEligible): .unavailable("This Mac doesn’t support Apple Intelligence.")
        case .unavailable(.appleIntelligenceNotEnabled):
            .unavailable("Apple Intelligence is turned off. Turn it on in System Settings to use it here.")
        case .unavailable(.modelNotReady): .unavailable("Apple Intelligence is still getting ready. Try again later.")
        case .unavailable: .unavailable("Apple Intelligence isn’t available right now.")
        }
    }
}

/// Polishes the template with the on-device system model. Uses only macOS 26 API.
struct AppleIntelligenceBriefWriter: BriefWriter {
    struct Unavailable: Error {}

    func write(_ facts: DailyBrief.Facts) async throws -> String {
        guard BriefModelAvailability.current == .available, let prompt = DailyBrief.writerPrompt(facts) else {
            throw Unavailable()
        }
        let session = LanguageModelSession(instructions: DailyBrief.instructions)
        let response = try await session.respond(to: prompt,
                                                 options: GenerationOptions(temperature: 0.4, maximumResponseTokens: 120))
        return response.content
    }
}

/// Model-written briefs, cached per (day, facts) for the life of the workspace window.
@Observable
@MainActor
final class DailyBriefStore {
    private var cache = DailyBrief.Cache()
    @ObservationIgnored private let writer: any BriefWriter

    init(writer: any BriefWriter = AppleIntelligenceBriefWriter()) {
        self.writer = writer
    }

    /// The model's text for these facts, once written and validated.
    func text(for facts: DailyBrief.Facts) -> String? { cache.text(for: facts) }

    /// Writes the brief for `facts` unless it has been tried already. Off the render path; any failure, timeout or
    /// invalid output keeps the template. A rejection is cached for these facts. Unavailability and timeouts
    /// aren't, so the model is tried again once it's ready or loaded.
    func generate(_ facts: DailyBrief.Facts) async {
        guard cache.entry(for: facts) == nil, BriefModelAvailability.current == .available else { return }
        let outcome = await DailyBrief.attempt(facts, with: writer)
        guard !Task.isCancelled else { return }
        switch outcome {
        case .written(let text): cache.store(.written(text), for: facts)
        case .rejected: cache.store(.template, for: facts)
        case .timedOut: break
        }
    }
}
