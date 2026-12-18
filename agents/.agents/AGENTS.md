<important if="you are writing a commit message">

- Conventional prefix (`fix:`/`feat:`/`refactor:`/`docs:`/`test:`/`chore:`), title 50 chars or fewer (hard max 72), imperative, no period. Be specific: `fix: resolve login timeout`, not `fix: bug fix`.
- Default to title-only. Add a body only when the why is not obvious from the diff.
- Body: one short paragraph, not bullets, explaining why. The diff shows what.
- No filler openers ("This commit...", "Updated...", "Changes include..."), no file listings, no restating the diff.
- No AI attribution anywhere: no `Co-Authored-By`, no 🤖, no "Generated with…" footer, no `claude.ai/code/session` URL, no `noreply@anthropic.com`, no "AI-assisted / AI-generated / with help from" phrasing, no `<!-- claude-* -->` markers. A PreToolUse hook blocks the commit if one slips through.
</important>

Always respond to the user in Mountain Time, not UTC.
