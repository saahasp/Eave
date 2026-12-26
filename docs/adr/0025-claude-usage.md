# 0025 · Claude Code usage from local logs

Accepted December 25, 2026, for Eave 2.6 · Notch Platform. Builds on [0020](0020-agent-activity-api.md), whose Agents module shows the runs, and [0017](0017-notch-platform.md) for module and settings structure.

Partly superseded by [0032](0032-agent-usage-codex-and-connect.md) on December 26, 2026: the opt-in switch is replaced by one-click Connect and Disconnect buttons, Codex is read too, the ledger keeps this month and the last 30 days instead of this week, and the module refreshes every 20 seconds while it's open. What's read from Claude Code's logs, the incremental reading, the bookmark and the cost estimate below still apply.

## Context

People who run Claude Code all day want to see roughly how much they're using: today's and this week's tokens, with a cost figure for scale. Claude Code already writes every API response's token counts to its session logs, `~/.claude/projects/<project>/<session>.jsonl`, plus subagent logs in `<session>/subagents/*.jsonl`. Atoll's equivalent feature also reads other apps' Keychain items and OAuth tokens to call quota endpoints. Eave won't do that.

Eave is sandboxed (`com.apple.security.app-sandbox`), so it can't read `~/.claude` by path. It already has `com.apple.security.files.user-selected.read-only`.

## Decision

### Opt-in and scope

- Off by default. **Show Claude Code token usage** is in Settings → Notch → Agents, in the Agents settings section that `AgentActivity.swift` owns.
- Turning it on opens an `NSOpenPanel` at `~/.claude` (the real home folder from `getpwuid`, since the sandbox's home is the container), showing hidden files, choosing folders only. The person's choice in the panel is the sandbox's user-selected access. Eave accepts the `.claude` folder (and scans its `projects` subfolder) or `.claude/projects` itself. Any other folder is refused, so choosing the home folder by mistake doesn't scan it.
- The access is kept as a read-only security-scoped bookmark (`.withSecurityScope`, `.securityScopeAllowOnlyReadAccess`) in `notch.agents.claudeUsageFolder`. A stale bookmark is refreshed on resolve. **Forget** removes it. Turning the setting off stops reading and drops the in-memory totals.
- **No new entitlement.** Tested on macOS 27.2 with a throwaway sandboxed app: creating and resolving a security-scoped bookmark failed with only `app-sandbox` ("ScopedBookmarksAgent did not return error domain"), and succeeded with `app-sandbox` plus `files.user-selected.read-only`. The system profile (`/System/Library/Sandbox/Profiles/application.sb`) grants the bookmarks agent lookup to apps with either a bookmarks entitlement or a user-selected one, so `com.apple.security.files.bookmarks.app-scope` isn't needed.

### What's read

- Only files ending in `.jsonl` under the scan root, at most 4 folders deep and at most 5,000 files, skipping hidden files, packages and symbolic links.
- A line is decoded only if it contains both `"usage"` and `"assistant"`. Only these fields are decoded: `type`, `timestamp`, `requestId`, `message.id`, `message.model` and the token counts in `message.usage` (`input_tokens`, `output_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`, and the `cache_creation` 5-minute and 1-hour split). Prompts, replies, tool results, paths, working directories and session IDs are never kept, shown, logged or sent. A count outside 0…10⁹ rejects the line, and the model name is capped at 80 characters.
- Eave never opens `~/.claude.json`, credential files or any Keychain item, and makes no network request for this feature.
- Claude Code writes one line per content block, each repeating the response's usage, so records are de-duplicated by message ID plus request ID (or by file position for a line with neither). Local `<synthetic>` messages and zero-token lines are skipped.

### Incremental reading

- `ClaudeUsageScanner` in `EaveDomain` keeps a byte offset and file number per file. Each pass reads only what was appended since the last one and parses whole lines; a partial last line is read again next time. A file that got shorter, or whose file number changed, is read from its start (de-duplication prevents double counting). Files last modified before the start of the current week are never opened. A line over 8 MB is skipped.
- Each pass reads at most 32 MB; a larger backlog continues in passes 250 ms apart. Measured on this Mac's real folder: the first scan read 241 MB in 8 passes in about 1.1 s; a rescan with nothing new took 9 ms and read nothing.
- The ledger keeps only this week's records. The week follows the locale's calendar; today is the local calendar day.
- `ClaudeUsageReader` is an actor; passes run at utility priority, off the main actor, inside `startAccessingSecurityScopedResource()`/`stop…` on the resolved bookmark.

### Cadence

Only between `notchDidStart()` and `notchDidStop()`, only while the setting is on and a folder is chosen:

- once when it starts, and when the Agents module opens;
- every 60 s while the Agents module is on screen, and every 15 minutes otherwise;
- 3 s after a Claude Code run reports done or failed through the agent activity API.

### Cost estimate

- A local price table (`ClaudeModelPrice`) of Anthropic's first-party list prices per million tokens, recorded December 2026: input, output, cache writes at 1.25× input for 5 minutes and 2× for an hour, and each model's cache-read rate. Model IDs are matched by family, most specific first, so Bedrock and Vertex IDs (`bedrock-claude-opus-5-5`, `us.anthropic.claude-…`) match too.
- The module labels the figure **Estimate**, and its tooltip and the settings footer say that Claude subscriptions, Amazon Bedrock, Google Vertex AI and negotiated rates bill differently. Tokens from a model the table doesn't know are counted but left out of the cost, and the tooltip says so.
- Prices change; the table is a constant updated by hand with a new date.

### Display

- The Agents module shows a strip under its header: today's and this week's tokens, each with "~$" cost, and the Estimate label. The tooltips break tokens down by billing class. Before a folder is chosen the strip offers **Choose Folder…**.
- The closed tab's running-agent activity adds "1.2M today" to its detail (the floating tab's secondary text) once usage is ready. Nothing else on the closed tab changes.
- Nothing is persisted beyond the setting and the bookmark: totals are rebuilt from the logs after a relaunch.

## Alternatives considered

- **Quota endpoints with Claude Code's OAuth token** (Atoll's approach). Reading another app's credentials is a security line Eave doesn't cross, and it would send data off the Mac.
- **A temporary-exception entitlement for `~/.claude`.** It would read without asking, but it's a broader, permanent grant that the person never chose, and App Review-style exceptions are the wrong habit for a personal app.
- **Parsing every line with a full JSON model.** Slower and keeps content in memory. The marker prefilter and the narrow `Decodable` keep both down.
- **Persisting the ledger.** Faster after relaunch, but it would store derived data about the person's sessions. The incremental first scan is fast enough.

## Consequences

- The person has to choose the folder once; after a move or rename of `~/.claude` the strip asks again.
- Totals are approximate: they depend on Claude Code's log format, which is undocumented and may change. Parsing fails closed (an unrecognized line counts as nothing) and is covered by synthetic fixtures in `SystemUtilitiesTests.swift`.
- The ad-hoc build and the signed build use the same entitlements, so both work the same way. The render gallery uses synthetic totals and never reads the folder.
