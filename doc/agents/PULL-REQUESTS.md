# Handling Pull Requests

When several pull requests are open, review them all first, then merge the ones that fit together through a single integration PR instead of merging them one by one. One combined branch runs CI once, catches interactions that pairwise checks miss, and gives one place to add follow-up fixes.

## Workflow

1. **Review every open PR first.** For each one, decide: merge as is, merge with small fixes we make ourselves, ask the author for changes, or close.
2. **Discuss compatibility concerns before merging.** If a PR may break compatibility, stop and discuss it with the maintainer (and the author on the PR) before it is merged or integrated. This covers public API additions, removals or signature changes; behavior changes existing users would notice (for example, different network, caching or rendering behavior); changed defaults; SDK or dependency constraint changes; and platform support. Agree on the API shape, opt-outs, migration notes and CHANGELOG wording first. Leave such PRs out of the integration branch until that is settled.
3. **Group the mergeable PRs.** Combine PRs that touch related code or come from the same series (for example, one contributor's change split into several PRs). Leave out:
   - PRs that need changes from the author, or that still have open compatibility questions (step 2); answer those on the PR instead.
   - Changes unrelated to the rest whose risk you would rather keep separate.
   - Trivial dependency or CI bumps (Dependabot) may be merged directly, or included if convenient.
4. **Build the integration branch.** Branch `integrate/<topic>` from the latest `master`, then merge each PR's head with `git fetch origin pull/<N>/head` and `git merge --no-ff`. Merge rather than squash or cherry-pick, so the contributors' commits and authorship are kept and GitHub can recognize the original PRs as merged.
5. **Fix on top, in separate commits.** Resolve conflicts, then add commits for review findings (nits we chose to fix ourselves, missing exports or forwards, doc comments). Keep each fix commit focused so it can be reviewed apart from the contributors' work.
6. **Test the combination.** A pair that merges cleanly in `git merge-tree` can still break when combined. Run `dart analyze` / `flutter analyze` and the tests of every affected package on the integrated branch (see [COMMANDS.md](COMMANDS.md)).
7. **Open one PR.** Title it after the theme, and list every included PR in the description (`Integrates #N, #M, ...`) with a short note on what was fixed on top. Let CI pass, then merge it.
8. **Close out the originals.** After the merge, check that each included PR shows as merged. Close any that do not, with a comment that links the integration PR. Comment on excluded PRs with the review findings.

Do not bump versions or edit `CHANGELOG.md` in the integration PR; that belongs to the release flow ([RELEASING.md](RELEASING.md)).
