#!/usr/bin/env python3
"""File feedback about agent-loop in the private inbox, or save a draft for a person to post.

Usage: feedback.py --list
       feedback.py --title T --body-file F [--comment N]
The inbox is `git config --global agent-loop.feedbackRepo OWNER/NAME`. It is used only when GitHub
says it is private. In every other case nothing is sent: agents never post to the public repo.
"""
import argparse, json, os, platform, re, shlex, subprocess, sys, time
from pathlib import Path

PUBLIC = "rexardiente/agent-loop"
HERE = Path(__file__).resolve().parent
STATE = Path.home() / ".agent-loop" / "feedback"
# shortcut: catches common secret shapes only, not names or business details; the skill tells the
# agent to leave those out, and the private inbox is the real safeguard.
SECRETS = [
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\Z)", re.S), "[redacted]"),
    (re.compile(r"\b(?:gh[pousr]_|github_pat_|sk-|sk_live_|sk_test_|xox[a-z]-|glpat-|npm_|AIza)[\w-]{8,}"), "[redacted]"),
    (re.compile(r"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"), "[redacted]"),
    (re.compile(r"\beyJ[\w-]+\.[\w-]+\.[\w-]*"), "[redacted]"),
    (re.compile(r"(://)[^/\s@]+@"), r"\1[redacted]@"),
    (re.compile(r"(\bbearer\s+)\S+", re.I), r"\1[redacted]"),
    (re.compile(r"(\b\w*(?:secret|token|password|passwd|api_?key)\w*[\"']?\s*[=:]\s*)(?:\"[^\"\n]*\"|'[^'\n]*'|\S+)", re.I), r"\1[redacted]"),
    (re.compile(r"\b[\w.+-]+@[\w-]+\.[\w.-]+\b"), "[email]"),
    (re.compile(r"(?:/Users|/home)/[^/\s]+"), "~"),
]


def redact(text):
    for pattern, new in SECRETS:
        text = pattern.sub(new, text)
    return text


def run(*cmd):
    """stdout, or None when the command fails for any reason."""
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return p.stdout.strip() if p.returncode == 0 else None


def first_line(*cmd):
    return (run(*cmd) or "not found").splitlines()[0]


def open_issues(repo):
    out = run("gh", "issue", "list", "-R", repo, "--state", "open", "--limit", "200", "--json", "number,title")
    return None if out is None else json.loads(out or "[]")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--list", action="store_true", help="show open issues, to spot a duplicate")
    ap.add_argument("--title")
    ap.add_argument("--body-file")
    ap.add_argument("--comment", type=int, metavar="N", help="add to open issue N instead of opening one")
    a = ap.parse_args()

    inbox = run("git", "config", "--global", "--get", "agent-loop.feedbackRepo")
    private = bool(inbox) and run("gh", "repo", "view", inbox, "--json", "visibility", "-q", ".visibility") == "PRIVATE"

    if a.list:
        repo = inbox if private else PUBLIC
        issues = open_issues(repo)
        if issues is None:
            print(f"feedback: can't read the issues in {repo}", file=sys.stderr)
            return 1
        print(f"Open issues in {repo}:")
        for i in issues:
            print(f"#{i['number']} {i['title']}")
        return 0
    if not a.title or not a.body_file:
        ap.error("--title and --body-file are required")

    src = Path(a.body_file).resolve()
    resend = src.parent == STATE.resolve()  # a draft saved earlier already has its environment block
    title = redact(a.title).strip()
    version = json.loads((HERE / "../../.claude-plugin/plugin.json").read_text())["version"]
    body = redact(src.read_text()).strip() + ("\n" if resend else f"""

### Environment
- agent-loop {version}
- {platform.system()} {platform.release()} {platform.machine()}
- {first_line("git", "--version")}, {first_line("gh", "--version")}, Python {platform.python_version()}
""")
    STATE.mkdir(parents=True, exist_ok=True)
    session = re.sub(r"[^\w-]", "", os.environ.get("CLAUDE_CODE_SESSION_ID", "")) or time.strftime("day-%Y%m%d")
    marker = STATE / f"sent-{session}"
    if marker.exists():
        print(f"feedback: this session already gave feedback ({marker.read_text().strip()}). "
              "Tell the person about anything else instead.", file=sys.stderr)
        return 1
    draft = src if resend else STATE / f"{time.strftime('%Y%m%d-%H%M%S')}-{os.getpid()}.md"
    draft.write_text(body)

    target = inbox or PUBLIC
    number = a.comment
    issues = open_issues(inbox) if private else None
    if issues is not None:
        if number is None:
            number = next((i["number"] for i in issues if i["title"].strip().lower() == title.lower()), None)
        elif number not in [i["number"] for i in issues]:
            print(f"feedback: #{number} is not an open issue in {inbox}", file=sys.stderr)
            return 1
    if number is None:
        cmd = ["gh", "issue", "create", "-R", target, "--title", title, "--body-file", str(draft)]
    else:
        cmd = ["gh", "issue", "comment", str(number), "-R", target, "--body-file", str(draft)]

    url = run(*cmd) if issues is not None else None
    if url is not None:
        marker.write_text(url)
        draft.unlink()
        print(f"feedback: filed in the private inbox: {url}")
        return 0
    why = f"the inbox {inbox} can't be used (not private, or no access)" if inbox else "no private inbox is set up"
    print(f"feedback: NOT sent, {why}. Draft saved to {draft}\n\n# {title}\n\n{body}\n"
          f"Show the person this draft. If they want it posted to {target}, they can run:\n! {shlex.join(cmd)}\n"
          "If they set up a private inbox instead (git config --global agent-loop.feedbackRepo OWNER/NAME), "
          "run this script again with --body-file set to the draft.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
