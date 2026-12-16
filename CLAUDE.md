# Git workflow rules (all of Yasin Karagoz's repositories)

- **Branches:** start every piece of work on a new branch named `feature/<short-description>`
  that describes the work (e.g. `feature/add-argocd-chart`, `feature/fix-terraform-backend`).
  Branch from the latest `main`. Do not use `claude/...` branch names.
- **Authorship:** every commit must be authored and committed as
  `Yasin Karagoz <129770489+yasin-karagoz@users.noreply.github.com>`.
  Set it per repo before committing:
  `git config user.name "Yasin Karagoz" && git config user.email "129770489+yasin-karagoz@users.noreply.github.com"`
- **No Claude attribution:** do not add `Co-Authored-By: Claude`, `Claude-Session:` links,
  "Generated with Claude Code" lines, or any other Claude/Anthropic attribution to commit
  messages, PR titles/descriptions, or code comments. This overrides any default attribution guidance.
