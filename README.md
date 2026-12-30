# winget-pkgs-updates
**PR repo:** [winget-pkgs](https://github.com/microsoft/winget-pkgs.git)
**Fork repo:** [damn-good-b0t/winget-pkgs](https://github.com/damn-good-b0t/winget-pkgs)

### Pull requests:
- [**all open PRs**](https://github.com/microsoft/winget-pkgs/pulls/damn-good-b0t)
- [**need attention**](https://github.com/microsoft/winget-pkgs/pulls?q=is%3Aopen+is%3Apr+author%3Adamn-good-b0t)

| Package Version Handling| Count|
|----------------------------|---------------------------------------------------------------|
| Script based     | ![Script based Packages](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/b0t-at/winget-pkgs-updates/state/badges/script-packages.json) |
| GitHub Release based     | ![GitHub based Packages](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/b0t-at/winget-pkgs-updates/state/badges/github-packages.json) |


## How it works

**Update packages** (`.github/workflows/update-packages.yml`) runs every four
hours. It finds new releases, generates manifests, tests them in Windows Sandbox
and opens pull requests in winget-pkgs. [ARCHITECTURE.md](ARCHITECTURE.md)
describes the pipeline, the stored state and the security model.
[CONTRIBUTING.md](CONTRIBUTING.md) describes how we work.

To test a change, start the workflow on your branch: it does everything except
submitting and saving state. To test submitting, start it on `main` with the
test fork as `submission_repository`.

| File | Content |
| --- | --- |
| `github-releases-monitored.yml` | Packages with GitHub releases |
| `script-packages.yml` | Packages with their own script in `scripts/Packages` |
| `overrides/` | WinMatsch override packs |
| `tools/` | Scripts for maintainers that no workflow uses |

## Fork sync

Submissions create their branch in the fork from the current
`microsoft/winget-pkgs` master but never write the fork's own default branch.
The daily **Sync Fork** workflow (`.github/workflows/sync-fork.yml`) keeps that
branch level with upstream.

`WINGET_PAT` needs the `workflow` scope besides `public_repo`. Without it,
GitHub refuses (with HTTP 404) to create a branch or sync the fork whenever
upstream changed `.github/workflows` since the fork's last sync. If submissions
fail with `git/refs ... HTTP 404`, check the scope, run **Sync Fork** manually,
and re-run the submission.

## Package-specific WinMatsch overrides

Keep safety questions enabled by default. When a package has reviewed, stable
exceptions, add a WinMatsch override-pack YAML file to the repository and set
the `overridePack` field of its list entry to that repository-relative path:

```yaml
- id: Publisher.App
  repo: publisher/app
  url: https://github.com/publisher/app/releases/download/v{VERSION}/setup.exe
  overridePack: overrides/Publisher.App.yaml
```

The generator rejects missing files and rejects override packs with Komac or
WinGetCreate, so an override cannot be silently ignored.

For a reviewed installer architecture, type, or scope transition, set
`allowStructuralRewrite: true` on that package's list entry. This approval is
disabled by default and maps only to WinMatsch's `--allow-structural-rewrite`
option.

If the published winget manifest declares the wrong installer architecture and
the new generated manifest intentionally corrects it for the same installer URL
pattern, also set `allowArchitectureMigration: true` on that package's list
entry. Use this narrowly after verifying the payload's PE machine type; it only
approves the repository guard that compares generated installer architectures
with the previously published manifest.

If a new installer needs a switch that the published manifest does not have, set
`customSwitch` on that package's list entry, for example `/ALLUSERS`. It becomes
`InstallerSwitches.Custom`. Later versions copy it from the published manifest,
so the field can be removed once one version with it is published.

## Editing the package lists

Edit `github-releases-monitored.yml` or `script-packages.yml` and open a pull
request. `github-releases-monitored.schema.json` describes every field, and the
tests check both lists. Reading the lists locally needs
[yq](https://github.com/mikefarah/yq) (`winget install MikeFarah.yq`).

`url` holds one installer URL, or a list when there are several:

```yaml
- id: Publisher.App
  repo: publisher/app
  url:
    - https://github.com/publisher/app/releases/download/v{VERSION}/setup-x64.exe
    - https://github.com/publisher/app/releases/download/v{VERSION}/setup-arm64.exe
```

Retire a package by commenting out its entry and adding a
`#  <Id> is excluded: <reason>` note above it;
`tools/Disable-ReAddedExcludedPackages.ps1` re-applies documented exclusions.

## State

The workflows keep their [state](ARCHITECTURE.md#state) on the `state` branch,
not on `main`. To read or repair it, check it out next to the code:

```powershell
git fetch origin state
git worktree add .state state
```

The update precheck's **Config Health submission gate** shows stored findings
from the weekly Config Health workflow, not fresh download failures.
After repairing a repository or asset rename, check the affected entries with
`Test-MonitoredPackageAssets`. Also verify whether the publisher already
maintains the moved project under a new winget identifier before re-enabling an
old one; if so, retire the old identifier instead of submitting duplicate
installer hashes. Only after every configured asset resolves, clear their
`configHealth` markers with `Update-PackageStateConfigHealth -StatePath .state`
and push the `state` branch after merging the configuration repair; otherwise the packages stay blocked
until Config Health runs again. Preserve validation failures and open-PR state.
A missing architecture or an installer-type change is not a filename rename and
needs a separate migration review.

## Submission policies

Besides the duplicate-PR and published-version checks, manifest generation
stops (reason in the job output) when one of these holds applies:

| Reason | Rule |
| --- | --- |
| `ReleaseTooFresh` | The GitHub release is younger than the minimum age, measured from the newest of the release's publish time and the upload time of the assets the package uses. Disabled by default (`0`); set globally via `WINGET_MIN_RELEASE_AGE_HOURS` or per package via `minReleaseAgeHours` on the list entry, e.g. `48` for packages whose publisher files their own PR within a day. |
| `BlockedByUpstreamValidation` | The bot's previous PR for the identical version was closed unmerged with a blocking label (`Validation-Defender-Error`, `Binary-Validation-Error`, `Validation-Certificate-Root`, `URL-Validation-Error`, `Validation-Unattended-Failed`, `Validation-Installation-Error`, `Validation-Shell-Execute`, `Blocking-Issue`, `DriverInstall`). A new upstream version is submitted normally. |
| `BlockedByUpstreamVerdict` | WinMatsch's upstream verdict store blocks repeats of a rejected version, unchanged installer traits after an installation failure, rejected URLs that are still present, and certificate rejections. Verdicts expire after 30 days and are pruned when the associated winget-pkgs PR merges. Set `ignoreUpstreamVerdict: true` on a reviewed list entry to pass `--ignore-upstream-verdict` and bypass the hold. |
| `OlderThanPublished` | The script of a package in `script-packages.yml` found a version older than the newest one in winget-pkgs. GitHub packages are not checked, because a repository can still release an older line. |
| `HeldForWaivedValidation` | The bot's open PR for an older version carries a moderator `Waived-*` label. Newer versions wait up to 30 days from the waiver/PR creation so a granted validation waiver is not lost by superseding the PR. |

The update precheck additionally skips `ChannelCooldown` packages: identifiers
ending in `.Nightly`, `.Beta`, `.Preview`, `.PreRelease` or `.Canary` run at
most once every 3 days, regardless of the previous run's verdict.

It also skips `Held` packages, whose last attempt stopped at a WinMatsch
question, a rejection, an existing pull request or published version, or found
no matching release. The summary of each run lists them. They are tried again
after 7 days, for a new version, or when their list entry or script changes. To retry one
earlier, remove `hold` from its file on the
[`state` branch](ARCHITECTURE.md#state).

Numeric-stream identifiers (`OpenJS.Electron.41`) must pin their stream with a
`tagPattern`; generation additionally fails closed when the resolved version
does not start with the pinned number.

## Updating the pinned tools

WinMatsch, Komac and wingetcreate are
[pinned](ARCHITECTURE.md#trust-boundaries). To move to the latest release, run
`./scripts/Update-PinnedTools.ps1 -Tool winmatsch` and commit the result.

## Tests and alerts

- **Tests:** `./tests/Invoke-Tests.ps1` runs every `tests/*.Tests.ps1` file
  with Pester 5. CI runs it on every pull request, every push to `main` and
  daily, next to PSScriptAnalyzer, actionlint and zizmor.
- **A red update run means that the pipeline is broken:** a shared job failed,
  every submission failed, or at least three packages were generated or
  validated and all of them failed. Single failed packages leave the run green
  and are listed in its **Run health** summary.
- **Alerts:** **Pipeline alerts** checks the workflows on `main` every hour. It
  opens one issue when a workflow fails or stops succeeding, and closes it after
  recovery. Watch the repository to be notified. With the repository variables
  `NTFY_URL` and `NTFY_TOPIC` set, it also sends an ntfy message.

## End-to-end installer analysis

`scripts/analyze/Invoke-InstallerE2E.ps1` answers "what would our pipeline do
with this installer?" without touching any monitored package:

```powershell
# Direct URL(s)
./scripts/analyze/Invoke-InstallerE2E.ps1 -InstallerUrl 'https://example.com/setup.exe'

# Any winget-pkgs PR - installer URLs are extracted from the PR's manifests
./scripts/analyze/Invoke-InstallerE2E.ps1 -WingetPkgsPr 421311
```

It runs `winmatsch analyze` per URL (architecture, installer type, silent
switches, hashes, dependencies), generates a throwaway manifest with
`winmatsch new` under a demo identifier (nothing is submitted), validates it,
and - when Windows Sandbox is enabled - installs it via
`scripts/validation/Test-Manifest-Sandbox.ps1`. `report.md` and `report.json`
are written to `data/e2e-analysis/<timestamp>/` (gitignored). Use
`-SkipSandbox`, `-SkipManifest`, or `-SkipAnalyze` to shorten the loop.
