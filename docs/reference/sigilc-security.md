# What sigilc does on your machine

`sigilc` is meant to be approved as a build tool, not as an AI system. This page says
what it does and does not do, and how to check each statement yourself. The numbers
are from sigilc 0.7.18 on jac 0.40.2, Linux x86_64.

## In one paragraph

`sigilc` reads the `.agir` file you name, writes a report to stdout, and (`lower`)
writes a Python package where `-o` points. It makes no model call and holds no API
key. After its first run it makes no network system call of any kind. It does not
execute anything from the AG-IR. It unpacks its own runtime into a cache directory
once. It sends no telemetry.

## Network

| When | What was observed | How |
|---|---|---|
| every run after the first | no network system call at all | `strace -f -e trace=%network` on `check`, `lower`, `skill`, `version`: empty. CI runs this on every pull request and fails on any call. |
| the first run (the one-time unpack) | one IPv6 socket created and bound to `::1` on an ephemeral port. No `connect`, no send. | the same trace on a first run. CI fails on any `connect`, `sendto` or `sendmsg`. |
| the first run with networking removed | works | CI runs it in a container with `--network none` on every pull request |

So: `sigilc` never makes an outbound connection. To hold it to that, run it with the
network off (`docker run --network none ...`).

Two things around the binary do use the network, once each, and both can be avoided:

- `install-sigilc.sh` downloads the binary and its checksum from the GitHub release.
  `SIGILC_FROM=<file>` installs a file you already have.
- The npm launcher downloads the same binary the first time it runs.
  `SIGILC_BINARY=<file>` runs a binary you already have, and
  `SIGILC_DOWNLOAD_BASE=<url>` points it at your mirror.

## Model calls

None. Three things make that true:

- **No model backend ships.** The lean build's `jac.toml` has no `[byllm]` table, so
  the build vendors one Python dependency, PyYAML. CI fails if a `litellm` package is
  found in what the binary unpacks.
- **No command reaches a model.** `src/sigilc.test.jac` replaces the model call with
  a function that fails, then runs `check` and `lower` for every target.
- **No connection** (above), so nothing could reach a provider anyway.

The gate does import type definitions from Sigil's lift front-end, and those modules
import the model library's types. Nothing in `sigilc` calls them.

The program `sigilc` emits is different: it is an agent, and it calls the model you
configure when you run it. That is the framework's behaviour (ADK, the Agents SDK,
Agent Framework), under the keys and approvals you already have for it.

## Code execution

`sigilc` does not execute the AG-IR. A tool `body` is parsed and type-checked, never
run. `src/sigilc.test.jac` checks and lowers, for every target, an AG-IR whose tool
body writes a file when imported, when its `def` is evaluated and when it is called;
none of the three files may appear.

`check` starts one child process, the Python interpreter the binary carries, to
type-check the lowered program. `lower` starts none.

**The emitted program does run the tool bodies**, including the built-in
`run_command` and `write_file` if the AG-IR uses them. Review an `.agir` the way you
would review code, because that is what it becomes.

## Files

| Path | What | When |
|---|---|---|
| `~/.cache/jac` (or `$JAC_CACHE_HOME`) | the runtime the binary carries, about 490 MB | written once, on first run |
| a `sigil_g4_*` directory under the system temp dir | the lowered program, for the type-check | created and removed by each `check` |
| `<dir>/<name>/` | `agent.py` and `__init__.py` | `lower -o <dir>` |
| the file named by `skill -o` | the skill file | `skill -o` |

It reads the `.agir` you name and nothing else of yours.

The cache directory has to be writable. If it is not, the runtime does not fail: it
unpacks a second copy into `$TMPDIR/jac-cache-<uid>`, on every run. So point
`JAC_CACHE_HOME` at a directory the user can write.

The container image unpacks the runtime at build time into a cache any user can
write, so it starts immediately as any `--user`. It does not run with `--read-only`,
for the reason above.

## What is inside the binary

- The jac runtime, version pinned in `jac.toml` (`jac-version`): a Python
  interpreter and the jaclang compiler. This is most of the 130 MB.
- The files in [`tools/lean-files.txt`](https://github.com/sigilagent/sigil/blob/main/agent/tools/lean-files.txt):
  the compiler, the three lowerings, the runtime texts they paste into emitted
  programs, and the skill file. CI fails if the lean compiler starts importing a file
  that is not on that list.
- PyYAML.

It links `libc`, `libm` and `libdl`. All of it is open source and in this repository
or in jac's.

## Verifying a download

Every binary on a release has a `.sha256` beside it; the installer and the npm
launcher both check it and refuse a mismatch.

```bash
curl -fsSLO https://github.com/sigilagent/sigil/releases/latest/download/sigilc-linux-x86_64
curl -fsSLO https://github.com/sigilagent/sigil/releases/latest/download/sigilc-linux-x86_64.sha256
sha256sum -c sigilc-linux-x86_64.sha256
```

The npm package is published from the release workflow with provenance
(`npm audit signatures`). Or build the binary from source: `tools/build-lean.sh`.

## What it does not have

- The binaries are not code-signed or notarized. On macOS a copy downloaded with a
  browser is quarantined by Gatekeeper; one fetched by `curl` or the npm launcher is
  not.
- No signed provenance for the binaries beyond the checksum.
- No software bill of materials file. The list above is the content.

## Reporting a problem

Use the Security tab of the repository, or open an issue if it is not sensitive.
