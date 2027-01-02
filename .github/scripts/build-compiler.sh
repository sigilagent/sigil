#!/usr/bin/env bash
# Build the compiler (compiler/, a neojac project) on a Linux runner, for the agent's
# jobs: its tests lower through it and its image carries it. Prints nothing but
# neojac's own output; leaves the build in compiler/dist/sigil and, under GitHub
# Actions, exports SIGIL_COMPILER pointing at it.
#
#   .github/scripts/build-compiler.sh            # from anywhere in the checkout
#
# NEOJAC_VERSION is compiler.yml's; move the two together.
set -euo pipefail
NEOJAC_VERSION="${NEOJAC_VERSION:-0.6.12}"
export NEOJAC_UPDATE=off NEOJAC_TELEMETRY=off DO_NOT_TRACK=1
root="$(cd "$(dirname "$0")/../.." && pwd)"
case "$(uname -m)" in
  x86_64|amd64) asset=linux-x86_64.gz ;;
  aarch64|arm64) asset=linux-aarch64.gz ;;
  *) echo "build-compiler.sh: no neojac for $(uname -m)" >&2; exit 1 ;;
esac
if [ -n "${RUNNER_TEMP:-}" ]; then
  tmp="$RUNNER_TEMP"
else
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
fi
name="neojac-${NEOJAC_VERSION}-${asset}"
base="https://github.com/jaseci-labs/neojac/releases/download/v${NEOJAC_VERSION}"
curl -fsSL --retry 3 -o "$tmp/$name" "$base/$name"
curl -fsSL --retry 3 -o "$tmp/$name.sha256" "$base/$name.sha256"
want="$(cut -d' ' -f1 "$tmp/$name.sha256")"
got="$(sha256sum "$tmp/$name" | cut -d' ' -f1)"
[ "$want" = "$got" ] || { echo "build-compiler.sh: neojac digest mismatch: $got, published $want" >&2; exit 1; }
mkdir -p "$tmp/neojac-bin"
gunzip -c "$tmp/$name" > "$tmp/neojac-bin/neojac"
chmod +x "$tmp/neojac-bin/neojac"
cd "$root/compiler"
"$tmp/neojac-bin/neojac" install --frozen
"$tmp/neojac-bin/neojac" build sigil
dist/sigil/sigil version
if [ -n "${GITHUB_ENV:-}" ]; then echo "SIGIL_COMPILER=$PWD/dist/sigil/sigil" >> "$GITHUB_ENV"; fi
