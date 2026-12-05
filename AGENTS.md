# Headroom agent rules

These keep the installed app whole. A stale checkout once wiped new features.

1. Work in a git worktree on a branch. Never edit the main checkout.
2. The main checkout stays on main, clean, and up to date.
3. Run `git fetch origin` before you start.
4. Features reach main by pull request only.
5. Only main replaces the installed app, through `scripts/bundle.sh` (guarded).
6. Test a branch with `scripts/bundle.sh --no-install`. It builds a separate
   "Headroom Dev" app and never touches /Applications.
7. Never hand-copy uncommitted work between folders. Commit it or PR it.

## bundle.sh flags

- (no flag): install, but only from clean main matching origin/main.
- `--no-install`: build the Dev test copy next to the real app.
- `--force-branch`: install from any branch or dirty tree. Deliberate use
  only; it says the branch, commit, and dirty state out loud first.

Commit messages: no Co-Authored-By line, no "Generated with" footer.
