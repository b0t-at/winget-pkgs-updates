# Architecture

This repository keeps packages in
[microsoft/winget-pkgs](https://github.com/microsoft/winget-pkgs) up to date. A
scheduled workflow finds new releases, generates manifests, tests them in
Windows Sandbox and opens pull requests from the fork
[damn-good-b0t/winget-pkgs](https://github.com/damn-good-b0t/winget-pkgs).

## Update pipeline

`.github/workflows/update-packages.yml` runs every four hours and whenever
pipeline code changes on `main`.

```mermaid
flowchart LR
    check[Check for updates] --> generate[Generate]
    generate --> collectGenerated[Collect manifests]
    generate --> holds[Record holds]
    collectGenerated --> validate["Validate<br>(self-hosted)"]
    validate --> collectValidated[Collect validated]
    collectValidated --> submit[Submit]
    collectValidated --> record[Record results]
    state[(state branch)] -.-> check
    state -.-> generate
    state -.-> collectGenerated
    check -.-> state
    record -.-> state
    holds -.-> state
```

| Job | Runs on | What it does |
| --- | --- | --- |
| `check-updates` | Ubuntu | Compares `github-releases-monitored.yml` with winget-pkgs and picks up to 30 random packages that need an update. Runs the scripts of `script-packages.yml` and adds the packages with a new version. A package whose script fails here, or needs Windows, is added too. |
| `generate-manifest` | Windows, one job per package | Finds version and installer URLs, applies the [submission policies](README.md#submission-policies) and generates the manifest, by default with [WinMatsch](https://github.com/b0t-at/winmatsch). Uploads it as an artifact. |
| `record-holds` | Ubuntu | Saves to the `state` branch which packages stopped for a reason that a retry does not change. |
| `collect-generated` | Ubuntu | Builds the validation matrix. Leaves out manifests that already failed three times. |
| `validate-and-test` | Self-hosted Windows, one job per package | Checks the manifest content, then installs it in Windows Sandbox. Uploads a marker when both pass. |
| `collect-validated` | Ubuntu | Builds the submission matrix from the markers. |
| `record-validation` | Ubuntu | Saves passed and failed validations to the `state` branch. A separate job, so that a state problem cannot stop submissions. |
| `submit-pr` | Windows, one job per package | Pushes a branch to the fork, opens the pull request and closes older ones for the same package. |
| `run-health` | Ubuntu | Decides whether the run is red. Package jobs use `continue-on-error`, so a single failed package does not count. |

On other branches the workflow does everything except submitting and saving
state, so a change can be tried before it is merged.

## Code layout

| Path | Content |
| --- | --- |
| `scripts/pipeline/` | One script per workflow step. `PipelineSteps.ps1` holds the decisions as pure functions. |
| `scripts/validation/` | Content checks and the sandbox run |
| `scripts/monitoring/` | Run health and alerts |
| `scripts/Packages/` | One script per package without usable GitHub releases |
| `modules/WingetMaintainerModule/` | Everything the scripts share: version detection, policies, submission, state |
| `tests/` | Pester tests, run by `tests/Invoke-Tests.ps1` |
| `tools/` | Maintainer scripts that no workflow uses |

Workflows only wire steps together. Logic belongs in a script or the module,
where it can be tested.

## State

The pipeline keeps its memory on the orphan branch `state`, so `main` holds only
human commits. Jobs check it out to `.state/`.

| Path on `state` | Content | Written by |
| --- | --- | --- |
| `packages/<id>.json` | What is known about one package | Update packages, Config Health |
| `winmatsch-feedback/*.json` | Reasons why winget-pkgs rejected earlier pull requests. WinMatsch reads them. | Upstream PR Hygiene |
| `badges/*.json` | Package counts for the README | Update packages |

A package file has four independent parts, and each is optional:

| Fields | Meaning | Effect |
| --- | --- | --- |
| `version`, `manifestHash`, `installerHashes`, `state`, `validationCount`, `lastUpdated` | Result of the last validation. A different version or manifest starts the count again. | After three failures the same manifest is held for 7 days. Nightly and beta packages run at most every 3 days. |
| `openPr` | An open pull request seen for a version | The update check skips the package without asking GitHub again for 24 hours. |
| `hold` | The last attempt at a version stopped at a WinMatsch question, an earlier rejection, an existing pull request or published version, or found no matching release | The update check skips the package for 7 days, unless there is a new version or its list entry or script changes. |
| `configHealth` | The configured download or repository no longer exists | The update check skips the package until the weekly check, or a maintainer, clears it. |

**Writing.** `Save-PackageState` fetches the newest branch, applies only the
fields that this job changed, and pushes. If another run pushed first, it starts
again. Two runs therefore only conflict when they change the same field of the
same package, and then the later write wins.

**Losing it.** The state is a memory, not a source of truth. Without it, packages
are checked and validated again and WinMatsch forgets earlier rejections. It
cannot cause duplicates: existing pull requests and published versions are
always checked against GitHub before submission.

## Trust boundaries

Installers are untrusted code, and the self-hosted runner is persistent.

- **The sandbox** sees two folders of the host: the manifest and WinGet packages
  (read-only), and the logs (writable). The package fails when `winget install`
  fails or the sandbox does not finish within 15 minutes.
- **Self-hosted jobs get no secrets.** They only decide whether a package passed.
  `submit-pr` uses the artifact uploaded before validation, selected by its ID.
- **Secrets** belong in the `Production` environment, restricted to `main`.
  `WINGET_PAT` submits and syncs the fork. The optional
  `WINGET_PUBLIC_READ_TOKEN` (a classic token without scopes) replaces it in
  jobs that only read. `tests/WorkflowSecrets.Tests.ps1` checks that jobs with
  secrets use an environment and that self-hosted jobs have neither.
- **WinMatsch, Komac and wingetcreate** are pinned by version and SHA-256 in
  `modules/WingetMaintainerModule/PinnedTools.json`.

## Other workflows

| Workflow | When | Purpose |
| --- | --- | --- |
| Sync Fork | Daily | Keeps the fork's default branch level with upstream. Its only writer. |
| Upstream PR Hygiene | Daily | Closes superseded or already published pull requests and records why winget-pkgs rejected others |
| Cleanup Branches | Daily | Deletes finished branches in the fork |
| Config Health | Weekly | Finds packages whose configured downloads no longer exist |
| Pipeline alerts | Hourly | Keeps one GitHub issue open while a workflow on `main` is broken |
| Module tests, zizmor | Every pull request and push | Tests, static checks and workflow security |
| Test Manifest, Test PR in Sandbox, Analyze Installer E2E, Close Upstream PRs | Manual | Maintainer tools |
