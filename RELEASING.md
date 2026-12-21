# Releasing Sigil

Sigil is two programs, and each has a release line of its own. One workflow,
[`.github/workflows/release.yml`](.github/workflows/release.yml), cuts both.

| | tag | a release carries |
|---|---|---|
| the compiler, `sigil` ([`compiler/`](compiler/)) | `vX.Y.Z` | `sigil-linux-x86_64.tar.gz`, `sigil-linux-aarch64.tar.gz`, `sigil-macos-aarch64.tar.gz`, `sigil-windows-x86_64.zip`, a `.sha256` beside each, `SHA256SUMS`, `install.sh` and `install.ps1` pinned to the tag, the provenance bundle; `@sigilagent/sigil` on npm; `ghcr.io/sigilagent/sigil` |
| the agent, `sigil-agent` ([`agent/`](agent/)) | `agent-vX.Y.Z` | `install.sh` and `install.ps1` pinned to the tag; `@sigilagent/sigil-agent` on npm; `ghcr.io/sigilagent/sigil-agent`, with the newest compiler release inside |

The compiler's newest release is the repository's latest release, so
`releases/latest/download/install.sh` is always the compiler's installer
(`--agent` hands over to the newest agent release's installer). An agent release
is never marked latest. The agent's installer installs the newest compiler.

## Cutting a release

1. In a pull request, set `version` in `compiler/jac.toml` (the compiler) or
   `agent/jac.toml` (the agent) to the new version, and merge it. `main` is
   protected, and the workflow refuses a tag whose tree says another version.
2. Actions → Release → Run workflow, on `main`, with the tag: `v0.8.0` for the
   compiler, `agent-v0.8.0` for the agent. The release makes the tag.

The workflow runs by hand only, from `main`. The Windows signing identity trusts
this repository's `main` branch (below), so a run on a pushed tag would be refused.

A compiler release first runs the whole compiler workflow
([`compiler.yml`](.github/workflows/compiler.yml)) at that commit, on every
platform: check, the suite, the build, the installers and the npm launcher, and,
once it is set up, the Windows signing and a check of every signature. The release
is made from what that run built.

When both programs change, release the compiler first: the agent's installer
installs the newest compiler release.

Run the workflow again with a tag that has a release, and that release's assets are
rebuilt from the commit it was cut from. npm never takes a version twice, so the
npm jobs then skip.

## Set up once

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
