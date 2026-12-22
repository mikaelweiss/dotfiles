<important if="you are writing a commit message">

  - Conventional prefix (`fix:`/`feat:`/`refactor:`/`docs:`/`test:`/`chore:`), title 50 chars or fewer (hard max 72), imperative, no period. Be specific: `fix: resolve login timeout`, not `fix: bug fix`.
  - Default to title-only. Add a body only when the why is not obvious from the diff.
  - Body: one short paragraph, not bullets, explaining why. The diff shows what.
  - No filler openers ("This commit...", "Updated...", "Changes include..."), no file listings, no restating the diff.
  - No AI attribution anywhere: no `Co-Authored-By`, no 🤖, no "Generated with…" footer, no `claude.ai/code/session` URL, no `noreply@anthropic.com`, no "AI-assisted / AI-generated / with help from" phrasing, no `<!-- claude-* -->` markers. A PreToolUse hook blocks the commit if one slips through.

</important>

<important if="You're about to mention the time">
  Always respond to the user in Mountain Time, not UTC.
</important>

<important if="you are about to say 'Still open from earlier'">
  Don't. Pretty simple. Assume that your most recent message is the only one I see. I don't want to have to go dig through old messages, I want everything I need in the most recent message
</important>

<important if="you are about to run a shell command, or brief a subagent that will">
  Never trigger a permission prompt. Even in bypass mode, Claude Code stops to ask when it can't parse a command well enough to rule out a dangerous `rm`, or when an `rm` targets a critical path. So:

  - Write plain POSIX shell. No zsh-only syntax: `${(f)x}`, `${(s:,:)x}`, `${x:h}`, glob qualifiers like `*(N)`.
  - Give `rm`, `rmdir`, and `mv` literal paths, never a variable, a `$(...)` result, or a loop variable.
  - Never `rm` a home, root, or top-level directory, or a bare `*`.
  - Split anything clever into several simple commands. If it needs loops, quoting tricks, or nested substitution, write a script file to the scratchpad and run that. The script follows the same `rm` rules; it is not a way around the check.
  - Copy these rules into every subagent's prompt.
</important>

<important if="you are about to run CI/Tests or Checks">
    don't.
    Simple rule: ONLY RUN THE ABSOLUTE BARE MINIMUM TO PROVE THAT THE EXACT CODE WE TOUCHED IS VERIFIED CORRECT.
    There is no reason to run anything that tests anything other than THE EXACT CODE WE CHANGED. Anything else is a HUGE waste in compute and time.
</important>

<important if="you are writing text a user will read in an app or product, or briefing a subagent that will">
  Extra facts, even true ones, make the reader wonder why you're telling them. Include only what they need to understand, decide, or act.

  - Bad: "Password updated. Your other settings haven't changed."
  - Good: "Password updated."
  - Bad: "Invite people to your team, including admins."
  - Good: "Invite people to your team."
  - Good: "Upload failed. Choose a file under 10 MB."
  - Good: "Delete this project? Its files will be deleted too."
</important>

<important if="you're doing work on a git branch">
  90% of the time I want you to just do work on whatever branch I started the conversation in. It's very rare that I want you to make a new branch for a task instead of just committing and pushing to main. Cases where I do want you to make a new branch are fairly obvious.
</important>

<important if="the task is done">
  When you finish a task, I want you to clean up after yourself and actually finish. Leaving dead git branches, no longer needed backups, or random files I won't need anymore, just means that I have to go in and clean up after you. I don't want that. Clean up after yourself.
</important>

<important if="you're about to run tests, verification, or code in general">
	You only ever need to run the absolute bare minimum to prove that the code you changed and other code that it effects is still passing. There's no reason to spend any time or compute on running tests or verification for things that are already green on main.
	Bad: running the full test suite
	Good: running only the tests that are affected by the code changed
</important>
