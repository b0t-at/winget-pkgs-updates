# Contributing

## Findings become issues

Anything found in a review, a failed run or an audit that is not fixed right
away gets its own [issue](https://github.com/b0t-at/winget-pkgs-updates/issues),
not a line in a report. An issue says what is wrong, how we know (a run, a file,
a package) and when it is done. Label it `bug` or `enhancement`, and close it
from the pull request with `Fixes #123`.

Report security problems privately through
[a security advisory](https://github.com/b0t-at/winget-pkgs-updates/security/advisories/new).
This repository is public.

## Commits

Commits on `main` follow
[Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/):
`type(scope): what changes`.

| Type | Use for |
| --- | --- |
| `feat` | New behavior |
| `fix` | A bug fix |
| `docs`, `test`, `refactor`, `ci`, `chore` | Changes without new behavior |

The scope is optional. Useful ones are `packages` (the package lists and
scripts), `pipeline`, `validation`, `submission`, `state` and `deps`. Examples:

```text
fix(submission): read SUBMIT_PR inside the step
feat(packages): add Prometheus.Prometheus
```

The body says why, if the title does not make it obvious.

## Pull requests

- One pull request solves one problem. Move unrelated fixes to their own.
- Squash-merge, with a title in the commit format above, because it becomes the
  commit on `main`.
- Say what you tested. Changes to the pipeline can be tried by starting
  **Update packages** on the branch; it does not submit or save state there.
- Maintainers may merge without a review and push small changes directly. CI runs
  on `main` as well.
- Update [ARCHITECTURE.md](ARCHITECTURE.md) when a job, a trust boundary or the
  state format changes.
