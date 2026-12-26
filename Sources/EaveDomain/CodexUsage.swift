import Foundation

// Codex usage (ADR 0032). Codex writes one rollout log per session, `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`:
// one JSON object per line with `timestamp`, `type` and `payload`. Only four kinds of line are decoded, and only these
// fields of them:
//
// - `session_meta` and `turn_context`: `payload.cwd` (reduced to one folder name at once) and `payload.model`;
// - `token_usage_record`: `payload.response_id`, `payload.model` and the counts in `payload.usage`;
// - `event_msg` whose `payload.type` is `token_count`: the counts in `payload.info.total_token_usage` and
//   `payload.info.last_token_usage`.
//
// Counts are `input_tokens` (which includes `cached_input_tokens` and `cache_write_input_tokens`), `output_tokens`
// (which includes `reasoning_output_tokens`). Messages, reasoning, tool calls, instructions, rate limits and account
// fields are never decoded.
//
// Newer Codex versions write a `token_usage_record` for each response, followed by a `token_count` event that repeats
// it as a running total. Older ones write only `token_count`. So a record counts once by its response ID, a
// `token_count` right after a record is skipped, and any other `token_count` counts only its increase over the
// previous running total in the same file (its `last_token_usage` when there is no previous one, as in a resumed
// session whose total starts with earlier usage). A repeated event with the same total adds nothing.

/// Token counts as Codex reports them.
public struct CodexTokenUsage: Equatable, Sendable {
    public var input: Int
    public var cachedInput: Int
    public var cacheWrite: Int
    public var output: Int

    public init(input: Int = 0, cachedInput: Int = 0, cacheWrite: Int = 0, output: Int = 0) {
        self.input = input
        self.cachedInput = cachedInput
        self.cacheWrite = cacheWrite
        self.output = output
    }

    /// In Eave's billing classes: uncached input, cache reads (and cache writes, when reported), and output.
    public var counts: ClaudeTokenCounts {
        let read = min(max(0, cachedInput), max(0, input))
        let write = min(max(0, cacheWrite), max(0, input - read))
        return ClaudeTokenCounts(input: max(0, input - read - write), output: max(0, output), cacheWrite5m: write,
                                 cacheRead: read)
    }

    var total: Int { input + output }

    /// The increase from `earlier`, or nil when any count went down (a reset or a different session).
    func increase(over earlier: CodexTokenUsage) -> CodexTokenUsage? {
        let delta = CodexTokenUsage(input: input - earlier.input, cachedInput: cachedInput - earlier.cachedInput,
                                    cacheWrite: cacheWrite - earlier.cacheWrite, output: output - earlier.output)
        guard delta.input >= 0, delta.cachedInput >= 0, delta.cacheWrite >= 0, delta.output >= 0 else { return nil }
        return delta
    }
}

public enum CodexUsageParser {
    static let maximumCount = 1_000_000_000

    /// What a file's earlier lines said, which later lines need.
    public struct FileState: Equatable, Sendable {
        /// From the latest `turn_context`.
        public var model: String?
        /// The working directory's folder name, from `session_meta` or `turn_context`.
        public var project: String?
        /// The latest `token_count` running total.
        var lastTotal: CodexTokenUsage?
        /// A `token_usage_record` was counted since the last `token_count`, so that event repeats it.
        var recordPending = false

        public init() {}
    }

    /// Lines that can carry what Eave reads; anything else is skipped without decoding.
    static let markers = ["\"token_usage_record\"", "\"token_count\"", "\"turn_context\"", "\"session_meta\""]
        .map { Data($0.utf8) }

    private struct Line: Decodable {
        var type: String?
        var timestamp: String?
        var payload: Payload?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            type = try? container.decodeIfPresent(String.self, forKey: .type)
            timestamp = try? container.decodeIfPresent(String.self, forKey: .timestamp)
            // Decode the payload only for the kinds of line that are read.
            if let type, ["token_usage_record", "event_msg", "turn_context", "session_meta"].contains(type) {
                payload = try? container.decodeIfPresent(Payload.self, forKey: .payload)
            }
        }

        enum Keys: String, CodingKey { case type, timestamp, payload }
    }

    /// Every field optional and tolerant of a different type, so a format change loses a field, not the line.
    private struct Payload: Decodable {
        var type: String?
        var model: String?
        var cwd: String?
        var responseID: String?
        var usage: Usage?
        var info: Info?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            type = try? container.decodeIfPresent(String.self, forKey: .type)
            model = try? container.decodeIfPresent(String.self, forKey: .model)
            cwd = try? container.decodeIfPresent(String.self, forKey: .cwd)
            responseID = try? container.decodeIfPresent(String.self, forKey: .response_id)
            usage = try? container.decodeIfPresent(Usage.self, forKey: .usage)
            info = try? container.decodeIfPresent(Info.self, forKey: .info)
        }

        enum Keys: String, CodingKey { case type, model, cwd, response_id, usage, info }
    }

    private struct Info: Decodable {
        var total: Usage?
        var last: Usage?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            total = try? container.decodeIfPresent(Usage.self, forKey: .total_token_usage)
            last = try? container.decodeIfPresent(Usage.self, forKey: .last_token_usage)
        }

        enum Keys: String, CodingKey { case total_token_usage, last_token_usage }
    }

    private struct Usage: Decodable {
        var input_tokens: Int?
        var cached_input_tokens: Int?
        var cache_write_input_tokens: Int?
        var output_tokens: Int?

        /// Nil when a count is negative or implausibly large.
        var value: CodexTokenUsage? {
            func count(_ value: Int?) -> Int? {
                guard let value else { return 0 }
                return (0...CodexUsageParser.maximumCount).contains(value) ? value : nil
            }
            guard let input = count(input_tokens), let cached = count(cached_input_tokens),
                  let write = count(cache_write_input_tokens), let output = count(output_tokens) else { return nil }
            return CodexTokenUsage(input: input, cachedInput: cached, cacheWrite: write, output: output)
        }
    }

    /// The usage on one rollout line, updating `state` with the model, the project and the running total. Nil for any
    /// other line, a malformed one, or one that adds no tokens.
    public static func record(from line: Data, position: String, state: inout FileState) -> ClaudeUsageRecord? {
        guard markers.contains(where: { line.range(of: $0) != nil }),
              let decoded = try? JSONDecoder().decode(Line.self, from: line), let payload = decoded.payload
        else { return nil }
        switch decoded.type {
        case "session_meta":
            if let cwd = payload.cwd { state.project = UsageProjectName.fromPath(cwd) }
            return nil
        case "turn_context":
            if let cwd = payload.cwd { state.project = UsageProjectName.fromPath(cwd) }
            if let model = payload.model.flatMap(cleanModel) { state.model = model }
            return nil
        case "token_usage_record":
            guard let usage = payload.usage?.value, usage.total > 0,
                  let date = decoded.timestamp.flatMap(ClaudeUsageParser.date) else { return nil }
            state.recordPending = true
            let model = payload.model.flatMap(cleanModel) ?? state.model ?? "unknown"
            let key = payload.responseID.flatMap { $0.isEmpty ? nil : "x:r:" + $0 } ?? "x:p:" + position
            return ClaudeUsageRecord(key: String(key.prefix(ClaudeUsageParser.maximumKeyLength)), model: model,
                                     date: date, tokens: usage.counts, project: state.project ?? UsageProjectName.other)
        case "event_msg":
            guard payload.type == "token_count", let info = payload.info else { return nil }
            let total = info.total?.value
            let previous = state.lastTotal
            if let total { state.lastTotal = total }
            if state.recordPending {
                // The record just before this event already counted this response.
                state.recordPending = false
                return nil
            }
            let added: CodexTokenUsage?
            if let total, let previous {
                added = total.increase(over: previous) ?? info.last?.value
            } else {
                added = info.last?.value ?? total
            }
            guard let added, added.total > 0, let date = decoded.timestamp.flatMap(ClaudeUsageParser.date) else {
                return nil
            }
            return ClaudeUsageRecord(key: String(("x:p:" + position).prefix(ClaudeUsageParser.maximumKeyLength)),
                                     model: state.model ?? "unknown", date: date, tokens: added.counts,
                                     project: state.project ?? UsageProjectName.other)
        default:
            return nil
        }
    }

    static func cleanModel(_ model: String) -> String? {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(ClaudeUsageParser.maximumModelLength))
    }
}

/// Codex's `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`.
public enum CodexLogFormat: UsageLogFormat {
    public typealias FileState = CodexUsageParser.FileState

    public static var tool: UsageTool { .codex }
    public static func newState() -> FileState { FileState() }

    public static func record(from line: Data, position: String, state: inout FileState) -> ClaudeUsageRecord? {
        CodexUsageParser.record(from: line, position: position, state: &state)
    }

    public static func project(relative: [String], state: FileState) -> String {
        state.project ?? UsageProjectName.other
    }

    public static func session(relative: [String]) -> String { relative.joined(separator: "/") }

    /// Year, month and day folders that ended more than a month before `start`. A session resumed after that long is
    /// rare enough to leave out, and skipping keeps a years-old sessions folder cheap to walk.
    public static func skipsFolder(relative: [String], before start: Date, calendar: Calendar) -> Bool {
        let numbers = relative.compactMap { Int($0) }
        guard numbers.count == relative.count, (1...3).contains(numbers.count), (1970...9999).contains(numbers[0])
        else { return false }
        var components = DateComponents(year: numbers[0], month: numbers.count > 1 ? numbers[1] : 1,
                                        day: numbers.count > 2 ? numbers[2] : 1)
        components.hour = 0
        let unit: Calendar.Component = numbers.count == 1 ? .year : numbers.count == 2 ? .month : .day
        guard let begin = calendar.date(from: components),
              let end = calendar.dateInterval(of: unit, for: begin)?.end,
              let cutoff = calendar.date(byAdding: .month, value: -1, to: start) else { return false }
        return end < cutoff
    }
}

public typealias CodexUsageScanner = UsageLogScanner<CodexLogFormat>
