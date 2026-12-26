# 0032 · Agent usage: one-click connect, Codex, month stats and running sessions

Accepted December 26, 2026. Builds on [0025](0025-claude-usage.md) (Claude Code usage from local logs), whose reading rules still apply, and [0020](0020-agent-activity-api.md) (the hook-based activity API), which is unchanged. Supersedes 0025's opt-in switch, its week-only ledger and its cadence.

## Context

Usage in the Agents module took two steps (turn on a setting, then find a hidden folder in a panel), covered only Claude Code, and showed only today and this week. People who also run Codex want one place for both tools, with the month, a daily trend, and where the tokens go, the way command-line tools such as codeburn report it. The module also showed running sessions only to people who'd installed hooks.

Eave stays sandboxed with only `com.apple.security.files.user-selected.read-only`, so it still can't read `~/.claude` or `~/.codex` without the person's choice in an open panel.

## Decision

### Connecting

- The Agents module's empty state and Settings → Notch → Modules → Agent usage show **Connect Claude Code** and **Connect Codex**. Each opens an `NSOpenPanel` already inside the tool's folder (the real home from `getpwuid`, then `.claude` or `.codex`), showing hidden files, folders only, with the prompt **Allow Access** and a message that Eave reads only token counts. Since the panel opens in the right folder, the person just clicks Allow Access.
- `UsageFolderAccess` (in `EaveDomain`, tested) accepts only the tool's folder by name (`.claude`, `.codex`), which is scanned at its log folder (`projects`, `sessions`), or the log folder itself inside the tool's folder. Anything else (the home folder, the other tool's folder, a file) is refused with a message that names the folder to choose and never a path.
- Each is kept as its own read-only security-scoped bookmark: `notch.agents.claudeUsageFolder` (unchanged) and `notch.agents.codexUsageFolder`. Connected means a bookmark is kept; there's no separate switch. **Disconnect** removes the bookmark and drops the in-memory totals.
- A tool whose folder doesn't exist in the home folder shows "Not installed on this Mac" instead of Connect. Checking that is a metadata lookup, which the sandbox allows; nothing inside the folder is opened.
- **Migration.** The old `notch.agents.claudeUsage` switch is read once and removed. With it on, the kept Claude folder stays connected. With it off, a kept folder is forgotten, since the person had turned usage off. The first-run setup's existing Claude Code toggle keeps working: turning it on opens the same panel, turning it off disconnects.
- No new entitlement, dependency or network destination.

### Codex logs

Codex writes `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`, one JSON object per line with `timestamp`, `type` and `payload`. Observed key names (no values were read): `session_meta` and `turn_context` carry `payload.cwd` and (`turn_context`) `payload.model`; `token_usage_record` carries `payload.response_id`, `payload.model` and `payload.usage`; `event_msg` with `payload.type` `token_count` carries `payload.info.total_token_usage` and `payload.info.last_token_usage`. Each usage object has `input_tokens`, `cached_input_tokens`, `cache_write_input_tokens`, `output_tokens`, `reasoning_output_tokens` and `total_tokens`. Cached and cache-write tokens are part of input, and reasoning is part of output.

- `CodexUsageParser` decodes only those fields. Every field is optional and tolerant of a different type, so a format change loses a field rather than the line. Messages, reasoning, tool calls, instructions, rate limits and account fields are never decoded. A line must contain one of the four type names to be decoded at all, and the payload is decoded only for those types.
- **No double counting.** Newer Codex writes a `token_usage_record` per response, followed by a `token_count` event repeating it as a running total. Older Codex writes only `token_count`. A record counts once by its response ID. A `token_count` right after a record is skipped. Any other `token_count` counts only its increase over the previous running total in the same file, or its `last_token_usage` when there's no previous total (a resumed session's first total includes earlier usage) or the total went down. A repeated event adds nothing. The running total is part of each file's state, kept between passes and reset when the file is replaced.
- The model comes from the record, else the latest `turn_context`. The project is the last folder name of `cwd` from `session_meta` or `turn_context`, or "Other". The path itself is never kept.
- **Compressed sessions.** Codex's background "rollout compression" rewrites finished sessions as `.jsonl.zst` (zstd). Apple's Compression framework has no zstd decoder, so Eave vendors Zstandard's own decoder (see the amendment below). Each compressed file is decoded once, whole, with its output capped at 256 MB and its window at 128 MB, and is skipped entirely on any error. Its records keep the positions of the uncompressed `.jsonl` it replaced, so a session read while it ran doesn't count again once Codex compresses it. Compressed sessions are never listed as running.
- Year, month and day folders that ended more than a month before the retained window are skipped by name.

### One scanner for both

`UsageLogScanner<Format>` in `EaveDomain` is 0025's incremental scanner made generic over a `UsageLogFormat` (`ClaudeLogFormat`, `CodexLogFormat`): byte offsets and file numbers per file, only appended whole lines, at most 32 MB a pass, at most 4 folders deep, and a cap of 20,000 log files walked. Each tool has its own `UsageLogReader` actor, run at utility priority off the main actor inside the bookmark's security scope. Claude Code's reading rules are unchanged from 0025.

### Stats

- The ledger keeps records from the earliest of the week's start, the month's start and 30 days ago (`ClaudeUsageWindow.retentionStart`); files last modified before that are never opened.
- `ClaudeUsageSummary` has today, this week and this month, the last 30 days (oldest first), and for each period the projects and models ranked by tokens. Summaries for different tools merge by name for the combined view.
- **Projects** are one folder name. Claude Code's is derived from the encoded project folder under `projects` (`-Users-name-Projects-app`): the home prefix and one common container folder (Projects, Developer, code, and so on) are dropped, and a worktree (`<repo>--claude-worktrees-<name>`) becomes its repository. The encoding can't be reversed exactly, so a nested folder can keep part of its parent's name. The home folder itself shows as "Home", never the account name. Names are stripped of control and bidirectional characters and capped at 60 characters.
- **Prices** stay in one table, `ClaudeModelPrice`: 0025's Anthropic rows plus OpenAI list prices for the GPT-5 family and its Codex variants, GPT-4.1, o3 and o4-mini, recorded December 2026. OpenAI models match a whole family (`gpt-5` and a dated `gpt-5-2025-08-07`, not `gpt-5-3-codex`), so a newer model is left unpriced rather than given an older price. OpenAI's cached input is discounted and cache writes cost input price. A model without a price counts tokens only and shows no cost.

### Display

- The module's usage card: Today, Week and Month chips; All, Claude and Codex chips when both are connected; tokens with "~$" and an **est.** badge whose tooltip explains the estimate; the input, output and cache split; a bar sparkline of the last 7 days (30 for Month) with today in the accent color; and the top three projects and models with their share.
- Settings shows each tool's connection with Connect, Reconnect or Disconnect, and, once one is connected, a fuller breakdown: all three periods, 30 days of bars, the split, and the top six projects and models with bars.
- The closed tab's running-agent detail ("1.2M today") now adds up every connected tool.

### Running now, without hooks

- A log written to within the last 2 minutes is a running session (`UsageLiveSession`). Claude Code subagent logs join their parent session. The module lists them under **Running now** with the project, tool and model.
- A session that a hook already reports as an active run for the same tool and project isn't listed twice. The hook-based API (0020) is unchanged, and still the only source of waiting, done and failed.
- Running sessions show in the module only. The closed tab still shows only hook-reported runs, since outside the module usage is read every 15 minutes.

### Cadence

Unchanged from 0025 except that, while the Agents module is on screen, passes run every 20 seconds (from 60) so running sessions appear promptly. A pass with nothing new reads no bytes. After a Codex or Claude Code run reports done or failed through the activity API, that tool is read again 3 seconds later.

Measured on this Mac in a debug build: the first Claude Code scan of the 30-day window read 627 MB in 20 passes in about 5.7 s of scanning, and a rescan with nothing new took 16 ms.

## Alternatives considered

- **A temporary-exception entitlement for `~/.claude` and `~/.codex`.** Rejected in 0025 for the same reasons: a broad, permanent grant the person never chose.
- **Reading Codex's SQLite state (`state_5.sqlite` has a per-thread `tokens_used`).** It has no input, output or cache split and no per-day detail, sits beside tables that hold prompts and titles, and is an internal schema in WAL mode that a read-only reader can't open reliably.
- **A hand-written zstd decompressor.** Rejected: it would parse untrusted input with none of upstream's fuzzing.
- **Persisting the ledger** across launches. Still rejected: it would store derived data about the person's sessions.

## Consequences

- Connecting is one click per tool, and people who'd connected Claude Code stay connected.
- Codex totals cover compressed sessions too. The first pass after connecting decodes them all; on a test Mac, 50 sessions (113 MB decoded) took about a second in a debug build.
- The first scan reads up to a month of logs instead of a week, which takes a few seconds in the background on a heavy Claude Code user's Mac.
- The render gallery uses synthetic usage (`AgentUsageMonitor.previewSample()`) and never reads either folder.

## Amendment: vendored Zstandard decoder

The maintainer chose to read compressed Codex sessions. `Sources/CZstd` holds the decoder half of zstd 1.5.7 (BSD license): the upstream single-file `zstddeclib.c`, generated unchanged from the verified release tarball, and the release's `zstd.h` and `zstd_errors.h`. It has no compressor, no legacy formats and no assembly, is built as a SwiftPM C target that only `EaveDomain` links, and adds no network use, entitlement or runtime download. `Sources/CZstd/README.md` records the tarball checksum and how to update it. The license is in `THIRD_PARTY_NOTICES.md`.

## Amendment: running agents first (2.9.1)

The module leads with a one-line spending summary (today's estimated cost and tokens, with this week and month) and the running sessions and hook runs. The full usage card (period and tool pickers, sparkline, projects, models) is collapsed behind that line by default and remembered in `notch.agents.usageDetails`. With usage connected and nothing running, the module says so instead of showing the set-up help.

