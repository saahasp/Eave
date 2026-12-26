# 0016 · On-device daily brief

Accepted December 23, 2026. Builds on [0009](0009-deadline-presentation-and-today-focus.md) for Today's header and [0014](0014-plan-my-day.md) for free study time, the "No focus yet" ranking and the workload outlook.

## Context

Today already knows the facts that matter for the day: free study time, the most urgent work and whether it has been started, the workload outlook, focus against the daily goal, planned sessions and the next event. They are spread over the header, the week strip, Up next and the schedule. The person wants one short, calm sentence or two at the top that puts them together, for example "3 h 15 min free for study today. Hash Table Lab is due tomorrow at 11:59 PM with no focus yet."

macOS 26 ships Apple's on-device language model through the FoundationModels framework. It can phrase facts more naturally than a template, but it isn't available on every Mac, can be turned off, can be slow, and can make things up.

## Decision

### A deterministic brief by default

- `DailyBrief` in `EaveDomain` is pure. `DailyBrief.Facts` is built from data Today already has: free study time from today's study windows (only when calendar availability is complete), planned sessions today, the next event today, focus today against the daily goal, up to three ranked open items, and the workload shortfall line.
- Facts are coarse on purpose, so they change only when something meaningful changes: free time is rounded down to 15 minutes, due phrases are civil-day phrases ("tomorrow at 11:59 PM", "Friday", "overdue"), and the next event is a clock time, not a countdown.
- `DailyBrief.template` renders at most two sentences, chosen in priority order: the workload shortfall, the top item, a reached focus goal, the time sentence (free and planned time, or the next event), then focus progress. It is the text Today shows first and whenever the model isn't used.

### Optional Apple Intelligence phrasing

- **Framework.** FoundationModels is an Apple system framework that ships with macOS 26. It is not a third-party dependency, has no package, account, cost or network service, and needs no entitlement. Eave uses only APIs available in macOS 26 (`SystemLanguageModel.default.availability`, `LanguageModelSession(instructions:)`, `respond(to:options:)` and `GenerationOptions(temperature:maximumResponseTokens:)`), so the deployment target is unchanged.
- **On-device only.** Eave uses `SystemLanguageModel.default`. It never uses Private Cloud Compute or any server model.
- **Boundary.** The `BriefWriter` protocol lives in `EaveDomain`. The FoundationModels implementation lives in the app target. The model never writes data: it receives text and returns text, and nothing it returns is stored beyond an in-memory cache or acted on.
- **Privacy.** The prompt contains only the structured facts as text: titles passed through `NudgeText.sanitize` (no URLs, emails or token-shaped text, at most 80 characters), course codes, durations, clock times and relative due phrases. No notes, descriptions, URLs, record or connection IDs, account names or emails. Eave never logs the prompt or the output.
- **Validation.** Output is used only when, after trimming and collapsing whitespace, it is non-empty, at most 280 characters, has no URLs, emails, markup or refusal phrasing, and every number in it appears in the facts. Otherwise Today keeps the template.
- **Caching and timing.** Results are cached in memory per (day, facts), so the model runs again only when the facts change, not on every render. Generation runs asynchronously off the render path with a 4-second timeout. Today shows the template at once and swaps in the model text with a short crossfade, or with no animation under Reduce Motion.
- **Fallback.** When the model is unavailable (`deviceNotEligible`, `appleIntelligenceNotEnabled`, `modelNotReady`), throws, times out or fails validation, Today silently keeps the template. A thrown error or rejected output is cached for those facts, so it isn't retried on every render. A timeout (for example while the model loads) and unavailability aren't cached, so the model is tried again once it's ready.

### Settings

Settings → General gets **Daily brief** (on by default) and **Use Apple Intelligence for the brief** (on by default; disabled with the reason when the model is unavailable). Both are `UserDefaults` preferences through `@AppStorage`, not snapshot state.

## Alternatives and consequences

- **A server model.** Rejected: it would send personal schedule data off the Mac and need an account or a paid service.
- **Model-only text.** Rejected: the brief must work on every Mac and be predictable. The template is always correct, and the model only rephrases it.
- **Structured generation (`@Generable`).** Unnecessary for one or two sentences and harder to validate as free text. Plain text with strict validation is simpler.
- **Regenerating on every render or every minute.** Too costly. Coarse facts and the per-facts cache keep generation to a few times a day.
- The model's wording can vary between days with the same facts. The number check and the length cap bound how wrong it can be, but it can still choose an awkward emphasis. Turning the setting off always restores the template.
- Reminders aren't part of the brief, because they aren't part of Up next's open work.
