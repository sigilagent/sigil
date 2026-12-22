# Releasing Sigil

Sigil is two programs, and each has a release line of its own. One workflow,
[`.github/workflows/release.yml`](.github/workflows/release.yml), cuts both.

| | tag | a release carries |
|---|---|---|
| the compiler, `sigil` ([`compiler/`](compiler/)) | `vX.Y.Z` | `sigil-linux-x86_64.tar.gz`, `sigil-linux-aarch64.tar.gz`, `sigil-macos-aarch64.tar.gz`, `sigil-windows-x86_64.zip`, a `.sha256` beside each, `SHA256SUMS`, `install.sh` and `install.ps1` pinned to the tag, the provenance bundle; `@sigilagent/sigil` on npm; `ghcr.io/sigilagent/sigil` |
| the agent, `sigil-agent` ([`agent/`](agent/)) | `agent-vX.Y.Z` | `install.sh` and `install.ps1` pinned to the tag; `@sigilagent/sigil-agent` on npm; `ghcr.io/sigilagent/sigil-agent`, with the compiler it runs inside |

The compiler's newest release is the repository's latest release, so
`releases/latest/download/install.sh` is always the compiler's installer
(`--agent` hands over to the newest agent release's installer). An agent release
is never marked latest. Each agent release runs one compiler release, and its
installers and its image install that one.

## Cutting a release

The two programs count on one number. Actions → Release → Run workflow, on `main`,
with the **version**: `X.Y.Z`, or `patch`, `minor` or `major` to raise the higher
of the two `jac.toml` versions (the default is `patch`). That is all.

- **The agent is released every time**, as `agent-vX.Y.Z`: a new compiler changes
  what the agent does, so it is a new agent too.
- **The compiler is released only when it changed**, as `vX.Y.Z`: when anything in
  [`compiler/`](compiler/) or the compiler workflow differs from its newest release.
  Otherwise there is no compiler release with that number.

So the agent counts up one release at a time and the compiler skips numbers:

| run | changed | the agent | the compiler |
|---|---|---|---|
| 1 | both | `agent-v0.8.0` | `v0.8.0` |
| 2 | the agent | `agent-v0.8.1` | (still `v0.8.0`) |
| 3 | the agent | `agent-v0.8.2` | (still `v0.8.0`) |
| 4 | the compiler | `agent-v0.8.3` | `v0.8.3` |

An agent release runs the newest compiler at or below its own number (`agent-v0.8.2`
runs `v0.8.0`). Its installers and its image install that compiler, not the newest
one, so its number says what it does; its release notes name the compiler, and
`SIGIL_COMPILER_VERSION` overrides it. The installers in the repository (on `main`)
install the newest compiler.

The run writes the version into the `jac.toml` of each program it releases, commits
that to `main` in one commit (`chore(release): compiler and agent 0.8.3`), and
releases that commit; the release makes the tags. The compiler goes first, and the
agent is released only once the compiler is. The versions start at 0.8.0: `v0.7.x`
and `@sigilagent/sigil` below 0.8.0 are the agent's, from before the split, so the
first run is `0.8.0` (or `minor`).

The commit needs the secret `RELEASE_TOKEN` (below), because `main`'s ruleset
admits a pull request only. Without it, set `version` in a pull request, merge it,
and run the release with that version: a `jac.toml` that already says it needs no
commit.

The workflow runs by hand only, from `main`. The Windows signing identity trusts
this repository's `main` branch (below), so a run on a pushed tag would be refused.

A compiler release first runs the whole compiler workflow
([`compiler.yml`](.github/workflows/compiler.yml)) at that commit, on every
platform: check, the suite, the build, the installers and the npm launcher, and,
once it is set up, the Windows signing and a check of every signature. The release
is made from what that run built.

Run the workflow again with a version that has a release, and that release's assets
are rebuilt from the commit it was cut from, with nothing committed. npm never takes
a version twice, so the npm jobs then skip. A run with `patch` always raises the
version: to retry a run that failed after its commit, give the number instead.
Rebuilding an agent release whose number has no compiler release never makes one.

## Set up once

### The version bump: `RELEASE_TOKEN`

A workflow's own token cannot pass `main`'s ruleset (it requires a pull request),
and GitHub does not let that token onto a ruleset's bypass list. The release
commits the version with a token of someone who is on it:

1. GitHub → your avatar → Settings → Developer settings → Personal access tokens →
   Fine-grained tokens → Generate new token. Resource owner: `sigilagent`.
   Repository access: Only select repositories → `sigil`. Permissions → Repository
   permissions → Contents: Read and write (Metadata: Read-only comes with it).
   Pick an expiry and note it: a release after it fails at the commit and says so.
   If the organization holds fine-grained tokens for approval, approve it under
   sigilagent → Settings → Personal access tokens → Pending requests.
2. The repository → Settings → Secrets and variables → Actions → New repository
   secret: name `RELEASE_TOKEN`, the token as its value.

The token's owner must stay on the bypass list of the `main` ruleset (Settings →
Rules → Rulesets → main → Bypass list), with "Always allow". The commit is then
theirs, made through the API, and starts the CI on `main` as any push does.


### Windows signing: Azure Artifact Signing

The compiler workflow signs every `.exe`, `.dll` and `.pyd` in the Windows build
with [`azure/artifact-signing-action`](https://github.com/azure/artifact-signing-action),
logged in through `azure/login` with the job's OIDC token (no stored password),
then checks that each one is validly signed. Until the repository has the
variables below, a release goes out with the Windows build unsigned and says so
in a warning and in its notes.

1. In an Azure subscription, register the resource provider `Microsoft.CodeSigning`
   (`az provider register --namespace Microsoft.CodeSigning`).
2. Create an Artifact Signing account. Its region fixes the endpoint, for example
   `https://eus.codesigning.azure.net/` for East US. The Basic SKU is enough.
3. Give yourself the role **Artifact Signing Identity Verifier** on the account,
   then request identity validation (Public Trust) in the portal. The validated
   name is the publisher Windows shows. An individual must be in the United States
   or Canada, with a billing account whose type is Individual; an organization can
   be in the US, Canada, the EU, the UK and a few other countries. Validation takes
   some days.
4. Create a certificate profile (Public Trust) from the validated identity.
5. In Microsoft Entra ID, register an application and add a federated credential
   to it: scenario GitHub Actions, organization `sigilagent`, repository `sigil`,
   entity type Branch, branch `main`. The release runs on `main`, and the compiler
   workflow it calls signs under the release's identity.
6. Give that application the role **Artifact Signing Certificate Profile Signer**
   on the certificate profile.
7. In the repository's settings (Secrets and variables → Actions), set the
   variables `AZURE_SIGNING_ENDPOINT`, `AZURE_SIGNING_ACCOUNT` (the account name)
   and `AZURE_SIGNING_PROFILE` (the certificate profile name), and the secrets
   `AZURE_CLIENT_ID` (the application), `AZURE_TENANT_ID` and
   `AZURE_SUBSCRIPTION_ID`.

The endpoint, the account and the profile must be in the same region; a mismatch
is refused with a 403.

### Linux and macOS

Nothing to set up. Each asset's build provenance is signed through Sigstore with
the workflow's own OIDC identity, and `gh attestation verify <file> -R sigilagent/sigil`
checks it ([`compiler/docs/security.md`](compiler/docs/security.md)). The images
carry the same attestation. macOS builds are not notarized: the curl installer and
the npm launcher fetch them without the quarantine flag a browser download gets.

### npm

- `@sigilagent/sigil` already publishes from this workflow through trusted
  publishing. From 0.8.0 on it is the compiler's launcher. Its earlier versions were
  the agent's; tell their users where it went:

  ```bash
  npm deprecate '@sigilagent/sigil@<0.8.0' 'the agent is @sigilagent/sigil-agent now; @sigilagent/sigil is the compiler'
  ```

- `@sigilagent/sigil-agent` is new. npm sets up trusted publishing from a package's
  settings page, so publish its first version by hand once the agent release exists,
  then add the trusted publisher (GitHub Actions, `sigilagent/sigil`, workflow
  `release.yml`). Until then the release's "agent on npm" job fails; the release
  itself and its images are not affected.

  ```bash
  cd agent/npm
  gh release download agent-v0.8.0 -p install.sh
  npm version 0.8.0 --no-git-tag-version
  npm publish --access public
  git checkout package.json && rm install.sh
  ```

### Container images

A package's first push to GHCR is private. After the first release of each line,
make `ghcr.io/sigilagent/sigil` and `ghcr.io/sigilagent/sigil-agent` public
(the package's settings → Change visibility): the agent's Windows installer pulls
the agent's image without logging in.
