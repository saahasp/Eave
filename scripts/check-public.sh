#!/bin/bash
# Scan the files git tracks for personal data before publishing: real-looking email addresses and phone numbers,
# home-folder paths, credentials, signing identifiers, and any terms in your local denylist.
#
# Usage: scripts/check-public.sh [--untracked] [--strict] [--quiet-warnings]
#   --untracked       also scan untracked files that aren't ignored (useful before `git add`)
#   --strict          treat warnings as failures
#   --quiet-warnings  print the warning count only
#
# Exit status: 0 when nothing fails, 1 when a failure is found (or a warning with --strict), 2 on a usage error.
#
# Categories
#   FAIL  personal or secret data that must not be published
#   WARN  app identifiers that embed a personal name or Apple team ID (bundle IDs, Keychain services, Logger
#         subsystems, queue labels, DEVELOPMENT_TEAM). These are owned by the release configuration and reported
#         separately so they can be migrated without blocking other work.
#
# Configuring the denylist
#   - Personal terms (your name, school, employer, anything you don't want published) live only on your Mac, in
#     the ignored file `.public-denylist.local` or in a file named by $EAVE_PUBLIC_DENYLIST. Nothing personal is
#     stored in this script. One entry per line, `#` comments allowed:
#       hash:<16 hex>       a lowercase word or hyphenated pair, hashed with
#                           printf '%s' 'term' | shasum -a 256 | cut -c1-16
#       team-hash:<16 hex>  the same, for an Apple team ID (reported as a warning)
#       anything else       an extended regular expression, matched case-insensitively
#   - A line containing `check-public: allow` is skipped. Use it sparingly, for synthetic data that only looks real.
set -euo pipefail
cd "$(dirname "$0")/.."

untracked=0
strict=0
quiet_warnings=0
for argument in "$@"; do
    case "$argument" in
        --untracked) untracked=1 ;;
        --strict) strict=1 ;;
        --quiet-warnings) quiet_warnings=1 ;;
        -h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $argument" >&2; exit 2 ;;
    esac
done

extra=()
[[ -f .public-denylist.local ]] && extra+=(".public-denylist.local")
[[ -n "${EAVE_PUBLIC_DENYLIST:-}" ]] && extra+=("$EAVE_PUBLIC_DENYLIST")

if [[ "$untracked" == 1 ]]; then
    files_command=(git ls-files -z --cached --others --exclude-standard)
else
    files_command=(git ls-files -z)
fi

command -v python3 > /dev/null || { echo "check-public.sh needs python3 (included with Xcode)." >&2; exit 2; }

"${files_command[@]}" | EAVE_PUBLIC_STRICT="$strict" EAVE_PUBLIC_QUIET_WARNINGS="$quiet_warnings" \
    python3 -I -c '
import hashlib, os, re, sys

# Hashed personal terms and team IDs come from the local denylist files (see the header).
PERSONAL, TEAM = set(), set()

TOKEN = re.compile(r"[a-z0-9]+")
PAIR = re.compile(r"(?<![a-z0-9])(?=([a-z0-9]+-[a-z0-9]+))")
IDENTIFIER = re.compile(r"\b(?:com|org|net|io|dev)\.[A-Za-z0-9-]+\.eave[A-Za-z0-9.-]*", re.I)

EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}")
EMAIL_OK = re.compile(r"@(?:[A-Za-z0-9-]+\.)*-?(?:example(?:\.[a-z]{2,3})+|example|test|invalid|localhost)$"
                      r"|^noreply@anthropic\.com$|@users\.noreply\.github\.com$|^git@github\.com$", re.I)
PHONE = re.compile(r"(?<![\w.:/-])(?:\+?1[ .-]?)?\(?[2-9]\d{2}\)?[ .-]\d{3}[ .-]\d{4}(?![\w-])"
                   r"|(?<![\w.:/-])\+\d{1,3}[ .-]\d{2,4}[ .-]\d{3,4}[ .-]\d{3,4}(?![\w-])")
PHONE_OK = re.compile(r"555[ .-]01\d\d")
HOME = re.compile(r"(?:/Users|/home)/([^/\s\"'"'"'`<>$)]+)")
HOME_OK = {"student", "you", "example", "shared", "username", "name", "me", "user", "runner"}
GENERIC = [
    ("personal email domain", re.compile(r"@(?:gmail|googlemail|icloud|me|mac|outlook|hotmail|yahoo|proton(?:mail)?)\.(?:com|me)\b", re.I)),
    ("Google OAuth client secret", re.compile(r"GOCSPX-[A-Za-z0-9_-]{10,}")),
    ("Google OAuth client ID", re.compile(r"\b\d{6,}-[a-z0-9]{20,}\.apps\.googleusercontent\.com")),
    # A bundled client set in a tracked xcconfig, env file or workflow (ADR 0028). Empty values, YOUR_ placeholders,
    # quoted or $-expanded references and shell defaults such as ${EAVE_GOOGLE_CLIENT_ID:-} are fine.
    ("Google OAuth client setting", re.compile(r"EAVE_GOOGLE_CLIENT_(?:ID|SECRET)\s*[=:]\s*(?![\"'"'"'$}\-]|YOUR_|\s*$|//)\S")),
    ("Google access token", re.compile(r"\bya29\.[A-Za-z0-9_-]{20,}")),
    ("Google refresh token", re.compile(r"\b1//0[A-Za-z0-9_-]{20,}")),
    ("Google API key", re.compile(r"\bAIza[0-9A-Za-z_-]{35}")),
    ("private key", re.compile(r"^\s*-----BEGIN [A-Z ]*PRIVATE KEY-----")),  # a PEM file, not a string fixture
    ("API token", re.compile(r"\b(?:sk-ant-[A-Za-z0-9_-]{10,}|ghp_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,}|xox[abp]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16})")),
    ("Canvas feed token", re.compile(r"/feeds/calendars/user_[A-Za-z0-9]{30,}")),
]
TEAM_SETTING = re.compile(r"DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}\b")

extra = []
for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("hash:"):
                PERSONAL.add(line[5:].strip().lower())
            elif line.startswith("team-hash:"):
                TEAM.add(line[10:].strip().lower())
            else:
                extra.append(re.compile(line, re.I))

def digest(token):
    return hashlib.sha256(token.encode()).hexdigest()[:16]

failures, warnings = [], []
names = [name for name in sys.stdin.buffer.read().decode("utf-8", "surrogateescape").split("\0") if name]
SELF = "scripts/check-public.sh"
for name in names:
    if name == SELF or not os.path.isfile(name):
        continue
    with open(name, "rb") as handle:
        data = handle.read()
    if b"\0" in data[:8192]:
        continue
    text = data.decode("utf-8", "replace")
    for number, line in enumerate(text.splitlines(), 1):
        if "check-public: allow" in line:
            continue
        where = f"{name}:{number}"
        shown = line.strip()[:160]
        spans = [m.span() for m in IDENTIFIER.finditer(line)]
        lowered = line.lower()
        tokens = [(m.group(), m.start(), m.end()) for m in TOKEN.finditer(lowered)]
        tokens += [(m.group(1), m.start(), m.start() + len(m.group(1))) for m in PAIR.finditer(lowered)]
        for token, token_start, token_end in tokens:
            hashed = digest(token)
            if hashed in TEAM:
                warnings.append((where, "Apple team ID", shown))
            elif hashed in PERSONAL:
                inside = any(start <= token_start and token_end <= end for start, end in spans)
                (warnings if inside else failures).append(
                    (where, "personal identifier in app identifier" if inside else "local denylist term", shown))
        if TEAM_SETTING.search(line):
            warnings.append((where, "DEVELOPMENT_TEAM setting", shown))
        for match in EMAIL.finditer(line):
            if match.start() > 0 and line[match.start() - 1] in ":/":
                continue  # URL userinfo, such as https://user:secret@host
            if not EMAIL_OK.search(match.group()):
                failures.append((where, "email address", shown))
        for match in PHONE.finditer(line):
            if not PHONE_OK.search(match.group()):
                failures.append((where, "phone number", shown))
        for match in HOME.finditer(line):
            if match.group(1).lower() not in HOME_OK:
                failures.append((where, "home folder path", shown))
        for label, pattern in GENERIC:
            if pattern.search(line):
                failures.append((where, label, shown))
        for pattern in extra:
            if pattern.search(line):
                failures.append((where, "local denylist", shown))

def unique(rows):
    seen, result = set(), []
    for row in rows:
        if (row[0], row[1]) not in seen:
            seen.add((row[0], row[1]))
            result.append(row)
    return result

failures, warnings = unique(failures), unique(warnings)
strict = os.environ.get("EAVE_PUBLIC_STRICT") == "1"
quiet = os.environ.get("EAVE_PUBLIC_QUIET_WARNINGS") == "1"
for where, label, shown in failures:
    print(f"FAIL {where}: {label}: {shown}")
if warnings and not quiet:
    for where, label, shown in warnings:
        print(f"WARN {where}: {label}: {shown}")
print(f"check-public: scanned {len(names)} files, {len(failures)} failure(s), {len(warnings)} warning(s)"
      + (" (strict)" if strict else ""))
sys.exit(1 if failures or (strict and warnings) else 0)
' "${extra[@]+"${extra[@]}"}"
