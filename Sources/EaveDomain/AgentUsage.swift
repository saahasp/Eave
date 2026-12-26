import Foundation

// Coding-agent usage (ADR 0025, ADR 0032): which tools Eave reads, which folders it accepts for each, and the display
// names it derives for projects. Pure and tested; the app's connect flow is in Eave/ClaudeUsage.swift.

/// A coding tool whose local session logs Eave can read for token usage.
public enum UsageTool: String, CaseIterable, Sendable, Codable {
    case claudeCode = "claude-code"
    case codex

    public var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// The tool's folder in the person's home folder.
    public var folderName: String {
        switch self {
        case .claudeCode: ".claude"
        case .codex: ".codex"
        }
    }

    /// The subfolder that holds the session logs.
    public var logFolderName: String {
        switch self {
        case .claudeCode: "projects"
        case .codex: "sessions"
        }
    }

    /// The matching agent activity source (ADR 0020).
    public var source: AgentSource {
        switch self {
        case .claudeCode: .claudeCode
        case .codex: .codex
        }
    }
}

/// Which folder a person may allow for each tool.
public enum UsageFolderAccess {
    /// The folder to scan for a folder the person allowed: the log folder inside the tool's folder
    /// (`.claude` → `.claude/projects`, `.codex` → `.codex/sessions`), or the log folder itself. Anything else is
    /// refused, so allowing the home folder (or another tool's folder) by mistake never gets it scanned. The log folder
    /// may not exist yet for a tool that hasn't run; scanning an absent folder finds nothing.
    public static func scanRoot(for folder: URL, tool: UsageTool) -> URL? {
        let folder = folder.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { return nil }
        let name = folder.lastPathComponent
        if name == tool.folderName {
            return folder.appendingPathComponent(tool.logFolderName, isDirectory: true)
        }
        if name == tool.logFolderName, folder.deletingLastPathComponent().lastPathComponent == tool.folderName {
            return folder
        }
        return nil
    }

    /// A short message for a refused folder. Never includes the folder's path.
    public static func refusal(for tool: UsageTool) -> String {
        "That isn’t the \(tool.title) folder. Choose \(tool.folderName) in your home folder."
    }
}

/// Display names for where tokens were spent: one folder name at most, never a full path.
public enum UsageProjectName {
    public static let other = "Other"
    public static let home = "Home"
    static let maximumLength = 60

    /// The working directory's last folder name. Inside a Claude Code worktree (`<repo>/.claude/worktrees/<name>`)
    /// it's the repository's name; the home folder itself is "Home", so the account name isn't shown.
    public static func fromPath(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let last = parts.last else { return other }
        if parts.count == 2, parts[0] == "Users" { return home }
        if let index = parts.lastIndex(of: "worktrees"), index >= 2, parts[index - 1] == ".claude" {
            return clean(parts[index - 2])
        }
        return clean(last)
    }

    /// The project from Claude Code's folder name for it, which is the working directory with every `/` and `.`
    /// turned into `-` (`-Users-name-Projects-app`). That can't be reversed exactly, so the home prefix and one common
    /// container folder are removed and the rest is kept: `-Users-name-Projects-my-app` → `my-app`.
    public static func fromClaudeFolder(_ name: String) -> String {
        var rest = name
        // A worktree: `<repo>/.claude/worktrees/<name>` is encoded `<repo>--claude-worktrees-<name>`.
        if let range = rest.range(of: "--claude-worktrees-") { rest = String(rest[..<range.lowerBound]) }
        if rest.hasPrefix("-Users-") {
            let afterUsers = rest.dropFirst("-Users-".count)
            guard let dash = afterUsers.firstIndex(of: "-") else { return home }
            rest = String(afterUsers[afterUsers.index(after: dash)...])
            if rest.isEmpty { return home }
        } else if rest.hasPrefix("-") {
            rest.removeFirst()
        }
        for container in containers where rest.hasPrefix(container + "-") && rest.count > container.count + 1 {
            rest = String(rest.dropFirst(container.count + 1))
            break
        }
        return clean(rest)
    }

    /// Folders people keep projects in, removed from the front of an encoded Claude Code project name.
    static let containers = ["Projects", "projects", "Developer", "Documents", "Desktop", "Code", "code", "src",
                             "Source", "repos", "Repos", "GitHub", "github", "git", "dev", "Dev", "workspace",
                             "Workspace", "Sites", "work", "Work"]

    /// Control and bidirectional characters removed, trimmed and capped; empty becomes "Other".
    static func clean(_ name: String) -> String {
        let scalars = name.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format
        }
        let text = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return other }
        return text.count > maximumLength ? String(text.prefix(maximumLength - 1)) + "…" : text
    }
}
