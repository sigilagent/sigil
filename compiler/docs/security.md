# What sigil does on your machine

`sigil`, the compiler, is meant to be approved as a build tool, not as an AI system.
This page says what it does and does not do, and how to check each statement
yourself. The observations are from sigil 0.7.18 built with neojac 0.6.12, on Linux
x86_64.

## In one paragraph

`sigil` reads the `.agir` file you name and writes a report to stdout. With `lower`,
it also writes a program where `-o` points. It makes no model call and holds no API
key. It makes no network system call of any kind, the first time it runs or any
time after. It does not execute anything from the AG-IR. It unpacks nothing, keeps
no cache and sends no telemetry.

## Network

| When | What was observed | How |
|---|---|---|
| every run, the first included | no network system call at all | `strace -f -e trace=%network` on `check`, `lower`, `skill` and `version`: empty. CI runs this on every pull request and fails on any call. |
| with networking removed | works | CI runs it in a container with `--network none` on every pull request |

So `sigil` never makes an outbound connection. To hold it to that, run it with the
network off (`docker run --network none ...`).

Two things around the program do use the network, once each, and you can avoid both:

- `install.sh` and `install.ps1` download one archive and its checksum from the
  GitHub release. `SIGIL_COMPILER_FROM=<file>` installs an archive you already have.
- The npm launcher downloads the same archive the first time it runs.
  `SIGIL_COMPILER_BINARY=<file>` runs a build you already have, and
  `SIGIL_COMPILER_DOWNLOAD_BASE=<url>` points it at your mirror.

## Model calls

None. Three things make that true:

- **There is no model code in it.** The compiler is its own project (`compiler/`),
  which holds the checks and the lowerings and nothing of the lift. Its one Python
  dependency is PyYAML. CI fails if the build carries any other Python package.
- **No command loads a model client.** The test suite runs `check` and `lower` for
  every target with outbound connections refused. It fails if a connection is
  attempted, or if any model client library (`litellm`, `openai`, `anthropic`,
  `byllm`, `google.genai`, ...) ends up loaded.
- **No connection** is made (see above), so nothing could reach a provider anyway.

The program `sigil` emits is different: it is an agent, and it calls the model you
configure when you run it. That is the framework's behaviour (ADK, the Agents SDK,
Agent Framework, Jac), under the keys and approvals you already have for it.

## Code execution

`sigil` does not execute the AG-IR. A tool `body` is parsed and type-checked, never
run. The test suite checks and lowers, for every target, an AG-IR whose tool body
writes a file when imported, when its `def` is evaluated and when it is called. None
of the three files may appear.

`check` starts at most one child process: `jac check`, to type-check the lowered
program. It runs the program `SIGIL_JAC` names whenever that variable is set,
whatever it is; otherwise the `jac` on your PATH, otherwise `~/.local/bin/jac`. So
whoever sets `SIGIL_JAC` in sigil's environment chooses the program `check` runs.
Without any of them, `check` starts no process and its report says the type-check
did not run.
`lower`, `skill` and `version` start none.

**The emitted program does run the tool bodies**, including the built-in
`run_command` and `write_file` if the AG-IR uses them. Review an `.agir` the way you
would review code, because code is what it becomes.

## Files

| Path | What | When |
|---|---|---|
| a `sigil_g4_*` directory under the system temp dir | the lowered program, for the type-check | created and removed by each `check` that type-checks |
| `<dir>/<name>/` | `agent.py` and `__init__.py` | `lower -o <dir>` |
| `<dir>/<name>.jac` | the Jac program | `lower --target jac -o <dir>` |
| the file named by `skill -o` | the skill file | `skill -o` |

`sigil` reads the `.agir` you name and nothing else of yours. The `jac check` it
starts keeps jac's own cache, as any `jac` command does: `~/.cache/jac` on Linux,
`~/Library/Caches/jac` on macOS.

The program writes nothing beside itself, so it runs from a read-only location. The
container image runs as any `--user` and with `--read-only`.

## What is inside a build

A build is one directory, `sigil/`, holding:

- `sigil` (`sigil.exe` on Windows), the launcher;
- `@app/`, holding the Python interpreter neojac builds on (CPython, its standard
  library and `libneojac-python`), the compiled compiler, the three framework
  lowerings and the runtime texts they paste into emitted programs, the skill file,
  and PyYAML.

It is about 50 MB. Everything in it is open source, in this repository or in
neojac's.

## Verifying a download

Every archive on a release has a `.sha256` beside it, and the release carries a
`SHA256SUMS` listing all of them. The installers and the npm launcher check the
digest and refuse a mismatch.

```bash
base=https://github.com/sigilagent/sigil/releases/latest/download
curl -fsSLO "$base/sigil-linux-x86_64.tar.gz"
curl -fsSLO "$base/sigil-linux-x86_64.tar.gz.sha256"
sha256sum -c sigil-linux-x86_64.tar.gz.sha256
```

Each archive also carries a signed build provenance attestation. It records which
workflow run built the archive, from which commit of this repository. Check it with
the GitHub CLI:

```bash
gh attestation verify sigil-linux-x86_64.tar.gz --repo sigilagent/sigil
```

The release carries the attestation itself too, `sigil-provenance.sigstore.json`,
so the check needs nothing from GitHub but the file: add
`--bundle sigil-provenance.sigstore.json`.

The container image carries the same attestation (`gh attestation verify
oci://ghcr.io/sigilagent/sigil:<version> --repo sigilagent/sigil`). The npm package
is published from the release workflow with provenance (`npm audit signatures`).

On Windows, `sigil.exe` and the binaries beside it are Authenticode-signed once the
project's signing certificate is in place; `Get-AuthenticodeSignature` shows the
signer. Until then they are unsigned, and the attestation is the check.

You can also build it from source; [the guide](guide.md#building-it-yourself) says how.

## What it does not have

- macOS builds are not code-signed or notarized. A copy downloaded with a browser is
  quarantined by Gatekeeper; one fetched by `curl` or the npm launcher is not.
- No software bill of materials file. The list above is the content.

## Reporting a problem

Use the Security tab of the repository, or open an issue if it is not sensitive.
