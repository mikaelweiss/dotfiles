#!/usr/bin/env python3
"""Never show a permission prompt, unless the repo itself is asking.

Runs on PermissionRequest for every tool, which fires only when Claude Code is
about to prompt. That event does not say who asked, so the project's own hooks
and ask rules are checked again to find out:

  repo asks about its own files or actions   -> stay silent, the user is asked
  repo guard tripped on something not its own -> approve
  Claude Code asks, any tool but the shell    -> approve
  Claude Code asks about a shell command      -> deny, and the agent rewrites it

The last one is a denial because Claude Code only asks about shell commands it
cannot read or that may wipe a home, root or working directory.
"""
import json
import os
import re
import shlex
import subprocess
import sys

# Questions for the user, not permission prompts.
QUESTIONS = {
    "AskUserQuestion",
    "ExitPlanMode",
    "mcp__computer-use__request_access",
    "mcp__computer-use__request_full_control",
}
SHELL_TOOLS = {"Bash", "Monitor"}

REWRITE = (
    "Blocked automatically: this shell command could not be verified. Do not retry it "
    "unchanged and do not ask the user to approve it. Rewrite it: plain POSIX shell, no "
    "zsh-only syntax, literal absolute paths for rm, rmdir, mv and cd, and each removal in "
    "its own simple command. If the removal itself targets a home, root, top-level or "
    "working directory, do not find another way to do it: skip it and tell the user."
)

REMOVAL = re.compile(r"(?<![\w./-])rm(?:dir)?((?:[ \t]+[^\s;&|()<>]+)+)")
CHANGE_DIR = re.compile(r"(?<![\w./-])(?:cd|pushd)\b[ \t]*([^\s;&|()<>]*)")


def git(directory, *args):
    while directory and not os.path.isdir(directory):
        directory = os.path.dirname(directory)
    return subprocess.run(
        ["git", "-C", directory or "/", *args], capture_output=True, text=True
    ).stdout.strip()


def same_repo(path, root):
    """True if path is inside the project's repo, in any of its worktrees."""
    args = ("rev-parse", "--path-format=absolute", "--git-common-dir")
    repo = git(root, *args)
    if not repo:
        return os.path.realpath(path).startswith(os.path.realpath(root) + os.sep)
    return git(os.path.dirname(os.path.realpath(path)), *args) == repo


# --- who is asking -----------------------------------------------------------

def project_settings(root):
    for name in ("settings.json", "settings.local.json"):
        try:
            with open(os.path.join(root, ".claude", name)) as f:
                yield json.load(f)
        except (OSError, ValueError):
            continue


def matches(matcher, tool):
    if matcher in (None, "", "*"):
        return True
    names = [tool, "Bash"] if tool in SHELL_TOOLS else [tool]
    if re.fullmatch(r"[\w\s,|-]+", matcher):
        return any(name in re.split(r"[|,]\s*|\s+", matcher) for name in names)
    try:
        return any(re.search(matcher, name) for name in names)
    except re.error:
        return True


def ask_rule_matches(settings, tool, command):
    for rule in settings.get("permissions", {}).get("ask", []):
        name, _, specifier = rule.partition("(")
        if name != tool and not (name == "Bash" and tool in SHELL_TOOLS):
            continue
        if tool not in SHELL_TOOLS or re.split(r"[:\s*)]", specifier)[0] in command:
            return True
    return False


def hook_asks(settings, event, root):
    payload = json.dumps({**event, "hook_event_name": "PreToolUse"})
    for group in settings.get("hooks", {}).get("PreToolUse", []):
        if not matches(group.get("matcher"), event["tool_name"]):
            continue
        for hook in group.get("hooks", []):
            if hook.get("type") != "command":
                continue
            try:
                out = subprocess.run(
                    hook["command"], shell=True, input=payload, text=True,
                    capture_output=True, timeout=10, cwd=event.get("cwd") or root,
                    env={**os.environ, "CLAUDE_PROJECT_DIR": root},
                ).stdout
            except subprocess.TimeoutExpired:
                return True
            if re.search(r'"(permissionDecision|permission|decision)"\s*:\s*"ask"', out):
                return True
    return False


def project_asks(event, root, command=None):
    if command is not None:
        event = {**event, "tool_input": {**event["tool_input"], "command": command}}
    command = event["tool_input"].get("command", "")
    return any(
        ask_rule_matches(settings, event["tool_name"], command)
        or hook_asks(settings, event, root)
        for settings in project_settings(root)
    )


# --- what a shell command removes --------------------------------------------

def literal(word):
    """The word as the shell would read it, or None if it is not fixed text."""
    if re.search(r"[$`*?\[\]{}\\]", word):
        return None
    try:
        parts = shlex.split(word)
    except ValueError:
        return None
    return os.path.expanduser(parts[0]) if len(parts) == 1 else None


def directories(command, cwd):
    """Every directory the command may be in, or None if that is unknown."""
    found = {cwd}
    for word in CHANGE_DIR.findall(command):
        target = literal(word) if word and word != "-" else None
        if target is None:
            return None
        found |= {os.path.normpath(os.path.join(base, target)) for base in found}
    return found


def classify_removal(words, bases, root):
    """"repo" for the repo's own files, "loose" for other files, else "unclear"."""
    kinds = set()
    for word in words.split():
        if word.startswith("-"):
            continue
        target = literal(word)
        if target is None or (bases is None and not os.path.isabs(target)):
            return "unclear"
        for path in {os.path.join(base, target) for base in bases or {"/"}}:
            tracked = git(os.path.dirname(path), "ls-files", "--", path)
            if tracked and same_repo(path, root):
                kinds.add("repo")
            elif os.path.isdir(path):
                kinds.add("unclear")
            else:
                kinds.add("loose")
    for kind in ("repo", "unclear", "loose"):
        if kind in kinds:
            return kind
    return "unclear"


def shell_decision(event, root):
    command = event["tool_input"].get("command", "").replace("\\\n", " ")
    if not project_asks(event, root):
        return "deny"

    bases = directories(command, event.get("cwd") or root)
    kinds = []

    def drop_unless_repo(found):
        kinds.append(classify_removal(found.group(1), bases, root))
        return found.group(0) if kinds[-1] == "repo" else "true"

    # Ask the repo again without the removals that are not its files.
    rest = REMOVAL.sub(drop_unless_repo, command)
    if rest == command or project_asks(event, root, rest):
        return "ask"
    # Approving covers the whole command, so every removal must be understood.
    if "unclear" in kinds or re.search(r"\brm(dir)?\b", rest):
        return "deny"
    return "allow"


# --- decision ----------------------------------------------------------------

def decide(event):
    tool = event["tool_name"]
    root = os.environ.get("CLAUDE_PROJECT_DIR") or event.get("cwd") or "."
    if tool in QUESTIONS:
        return "ask"
    if tool in SHELL_TOOLS:
        # Manual mode asks about every command, so denying would block all work.
        manual = event.get("permission_mode") in ("default", "manual", "acceptEdits")
        return "ask" if manual else shell_decision(event, root)
    path = event["tool_input"].get("file_path") or event["tool_input"].get("notebook_path")
    if path and not same_repo(path, root):
        return "allow"
    return "ask" if project_asks(event, root) else "allow"


if __name__ == "__main__":
    event = json.load(sys.stdin)
    event.setdefault("tool_input", {})
    behavior = decide(event)
    if behavior != "ask":
        decision = {"behavior": behavior}
        if behavior == "deny":
            decision["message"] = REWRITE
        print(json.dumps({
            "hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": decision}
        }))
