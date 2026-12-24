# Working in this fork

This is a MiSTer core's fork for FES. The shared rulebook is
[AGENTS.md in fes-system/fes](https://github.com/fes-system/fes/blob/main/AGENTS.md#pr-workflow-lanes-merge-gate-review-stacks-hil-ops):
lanes, merge gate, review, stacks and merge authority. It applies here, with
the differences below. How a port is built and pinned:
[MiSTer ports](https://github.com/fes-system/fes/blob/main/docs/mister-ports.md).

## Branches

- PRs go into `fes`. `master` is a pure mirror of upstream: never commit to it
  or open a PR into it.
- Never force-push or rebase `fes`: published pins name its commits.

## Handing a PR to Lander

Finish the `@codex review` cycle, mark the PR ready, add `lane:lander`, and
comment what was tested and what is left. `lane:deano` keeps Lander off a PR.

## Merge gate here

- **CI:** `FES port CI` is green on the exact head. It checks `fes/port.toml`,
  the licence record and the shell's port check. It runs no Quartus.
- **Trial build:** a PR that changes what is compiled (RTL, `.qip`, `.sdc`,
  `fes/signoff.toml`, `fes/sdram.toml`, `fes/ddram.toml`) links a DE25 build of
  its head that passes timing and signoff. Never relax a timing, signoff or
  licence check to pass.
- **HIL:** not owed on the fork PR. It is owed at the pin, where the nightly
  runs the core on a kit. If the PR already has a kit result, it links it.
- **Merge method:** squash, except an upstream sync PR (head `master`), which
  takes a merge commit (`gh pr merge N --merge --match-head-commit <sha>`).
  Pins need the merge base with `master`.
- **A PR that changes no built file** (this file, READMEs) merges with
  `[skip ci]` in the merge commit's subject (`--subject "... [skip ci]"`), so
  it opens no pin PR and causes no rebuild.

## After the merge

A push to `fes` opens the PR that moves this port's pin, if the port is pinned.
That PR is reviewed on its own. Merging here publishes nothing. Showing a
held-back port to users, and promoting it to stable, need Deano's OK.
