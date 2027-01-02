#!/usr/bin/env bash
# install.sh — install sigil, the Sigil compiler.
#
#   curl -fsSL https://github.com/sigilagent/sigil/releases/latest/download/install.sh | bash
#   curl -fsSL https://github.com/sigilagent/sigil/releases/latest/download/install.sh | bash -s -- --agent
#
# The second form installs the Sigil agent (`sigil-agent`) as well: after the
# compiler, this script hands over to the newest agent release's own installer. It
# does that without being asked when an agent is already installed here, because
# until the compiler took this installer's place, `sigil update` ran it to update
# the agent. SIGIL_COMPILER_ONLY=1 never hands over.
#
# sigil checks an AG-IR and lowers it to Jac, Google ADK, the OpenAI Agents SDK
# or Microsoft Agent Framework. It makes no model call and opens no connection. This
# script is the only part that touches the network: it downloads one archive, the
# build for this machine, from the GitHub release, checks it against the
# release's SHA-256, unpacks it into ~/.local/share/sigil and puts a `sigil`
# command in ~/.local/bin that runs it. No root, no other changes.
#
# Environment:
#   SIGIL_COMPILER_VERSION   release tag to install (v0.8.0). Default: the release this
#                    script shipped with, or the latest when run from a checkout.
#   SIGIL_BIN_DIR   where to put the `sigil` command (default ~/.local/bin)
#   SIGIL_COMPILER_HOME      where to unpack the build (default ~/.local/share/sigil)
#   SIGIL_COMPILER_FROM      install this local archive instead of downloading (a mirror,
#                    an air-gapped machine, CI); SIGIL_COMPILER_FROM_SHA256 checks it if set
#   SIGIL_COMPILER_REPO      owner/repo to download from (default sigilagent/sigil)
#   SIGIL_AGENT=1            install the agent too, as --agent does
#   SIGIL_COMPILER_ONLY=1    the compiler alone, even where an agent is installed
#   SIGIL_REF                with the agent: the ref its installer installs (agent-v0.8.0);
#                            default the newest agent release
#
# Builds exist for linux-x86_64, linux-aarch64 and macos-aarch64 (glibc on Linux),
# and for windows-x86_64 (install.ps1, or npm). Elsewhere, use the
# container image: ghcr.io/sigilagent/sigil.
set -euo pipefail

# Self-pinning releases: the release workflow rewrites DEFAULT_TAG to the tag, so
# the installer attached to a release installs that release's build.
DEFAULT_TAG="latest"
TAG="${SIGIL_COMPILER_VERSION:-$DEFAULT_TAG}"
case "$TAG" in [0-9]*) TAG="v$TAG" ;; esac   # 0.8.0 is the tag v0.8.0
REPO="${SIGIL_COMPILER_REPO:-sigilagent/sigil}"
BIN_DIR="${SIGIL_BIN_DIR:-$HOME/.local/bin}"
APP_HOME="${SIGIL_COMPILER_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/sigil}"

WANT_AGENT="${SIGIL_AGENT:-0}"
for arg in "$@"; do
  case "$arg" in
    --agent) WANT_AGENT=1 ;;
    *) printf 'sigil install: unknown option %s (the only one is --agent)\n' "$arg" >&2; exit 2 ;;
  esac
done
# An agent installed here (its default home; the npm launcher's too).
[ -f "${SIGIL_STATE_HOME:-$HOME/.sigil}/app/src/main.jac" ] && WANT_AGENT=1
[ "${SIGIL_COMPILER_ONLY:-0}" = 1 ] && WANT_AGENT=0

say() { printf '%s\n' "$*" >&2; }
die() { say "sigil install: $*"; exit 1; }

case "$(uname -s)" in
  Linux)  os=linux ;;
  Darwin) os=macos ;;
  MINGW*|MSYS*|CYGWIN*) die "this is Windows: in PowerShell run  irm https://github.com/$REPO/releases/latest/download/install.ps1 | iex  (or: npm install -g @sigilagent/sigil)" ;;
  *) die "no sigil build for $(uname -s). Use the container image: docker run --rm -v \"\$PWD:/work\" ghcr.io/sigilagent/sigil check agent.agir" ;;
esac
case "$(uname -m)" in
  x86_64|amd64)  arch=x86_64 ;;
  aarch64|arm64) arch=aarch64 ;;
  *) die "no sigil build for $(uname -m)" ;;
esac
if [ "$os" = macos ] && [ "$arch" = x86_64 ]; then
  die "no sigil build for Intel Macs. Use the container image: docker run --rm -v \"\$PWD:/work\" ghcr.io/sigilagent/sigil check agent.agir"
fi
if [ "$os" = linux ] && (ldd --version 2>&1 || true) | grep -i musl >/dev/null; then
  die "this is a musl system (Alpine); the sigil build needs glibc. Use the container image: ghcr.io/sigilagent/sigil"
fi
asset="sigil-$os-$arch.tar.gz"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else die "need sha256sum or shasum to verify the download"; fi
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/sigil-install.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

if [ -n "${SIGIL_COMPILER_FROM:-}" ]; then
  [ -f "$SIGIL_COMPILER_FROM" ] || die "SIGIL_COMPILER_FROM is not a file: $SIGIL_COMPILER_FROM"
  cp "$SIGIL_COMPILER_FROM" "$tmp/sigil.tar.gz"
  if [ -n "${SIGIL_COMPILER_FROM_SHA256:-}" ]; then
    got="$(sha256_of "$tmp/sigil.tar.gz")"
    [ "$got" = "$SIGIL_COMPILER_FROM_SHA256" ] || die "checksum mismatch for $SIGIL_COMPILER_FROM: expected $SIGIL_COMPILER_FROM_SHA256, got $got"
  fi
  say "installing sigil from $SIGIL_COMPILER_FROM"
else
  command -v curl >/dev/null 2>&1 || die "need curl"
  if [ "$TAG" = latest ]; then base="https://github.com/$REPO/releases/latest/download"
  else base="https://github.com/$REPO/releases/download/$TAG"; fi
  say "downloading $asset ($TAG) from github.com/$REPO"
  curl -fL --retry 3 --progress-bar -o "$tmp/sigil.tar.gz" "$base/$asset" \
    || die "could not download $base/$asset"
  curl -fsSL --retry 3 -o "$tmp/sigil.sha256" "$base/$asset.sha256" \
    || die "could not download $base/$asset.sha256"
  want="$(awk '{print $1}' "$tmp/sigil.sha256")"
  got="$(sha256_of "$tmp/sigil.tar.gz")"
  [ -n "$want" ] && [ "$got" = "$want" ] || die "checksum mismatch for $asset: expected ${want:-<none>}, got $got"
  say "checksum ok: $got"
fi

# The archive holds one directory, sigil/: the launcher `sigil` and, in @app/,
# the compiler with the Python it runs on. It runs from wherever it is unpacked,
# so it gets a directory of its own, replacing an earlier install, and the command
# on PATH is a two-line script that runs it: the launcher finds its files beside
# itself, and a symlink to it would not.
mkdir -p "$tmp/unpacked"
tar -xzf "$tmp/sigil.tar.gz" -C "$tmp/unpacked" || die "could not unpack $asset"
[ -x "$tmp/unpacked/sigil/sigil" ] || die "$asset does not hold sigil/sigil"
ver="$("$tmp/unpacked/sigil/sigil" version 2>/dev/null)" || die "sigil was unpacked but does not run on this machine"

mkdir -p "$APP_HOME" "$BIN_DIR"
rm -rf "$APP_HOME/app.old"
if [ -d "$APP_HOME/app" ]; then mv "$APP_HOME/app" "$APP_HOME/app.old"; fi
mv "$tmp/unpacked/sigil" "$APP_HOME/app"
rm -rf "$APP_HOME/app.old"
printf '#!/bin/sh\nexec "%s/app/sigil" "$@"\n' "$APP_HOME" > "$tmp/sigil.cmd"
chmod 0755 "$tmp/sigil.cmd"
mv -f "$tmp/sigil.cmd" "$BIN_DIR/sigil"
"$BIN_DIR/sigil" version >/dev/null 2>&1 || die "$BIN_DIR/sigil was installed but does not run"
say "installed $ver -> $BIN_DIR/sigil (its files are in $APP_HOME/app)"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) say ""; say "$BIN_DIR is not on your PATH. Add it:"; say "  export PATH=\"$BIN_DIR:\$PATH\"" ;;
esac

# The agent, on its own release line (agent-v* tags): its installer, from the
# newest agent release (main's before there is one), or from SIGIL_REF, the ref the
# agent's installer then installs. It skips the compiler, which is installed above.
if [ "$WANT_AGENT" = 1 ]; then
  if [ -n "${SIGIL_REF:-}" ]; then
    atag="$SIGIL_REF"
    url="https://raw.githubusercontent.com/$REPO/$SIGIL_REF/agent/install.sh"
  else
    rels="$(curl -fsSL "https://api.github.com/repos/$REPO/releases?per_page=100" 2>/dev/null)" || rels=""
    case "$rels" in
      "["*) ;;
      *) die "could not ask GitHub for the newest agent release (a rate limit, or the network). Try again later, or name one: SIGIL_REF=agent-vX.Y.Z" ;;
    esac
    # The newest by version, not the newest made (the API lists by date: a backport
    # comes first), and never a draft or a prerelease. GitHub writes tag_name, then
    # draft, then prerelease in each release.
    atag="$(printf '%s\n' "$rels" | grep -oE '"(tag_name|draft|prerelease)": *("[^"]*"|true|false)' \
      | awk -F': *' '/^"tag_name"/ { t = $2; gsub(/"/, "", t); d = ""; next }
                     /^"draft"/ { d = $2; next }
                     /^"prerelease"/ { if ($2 == "false" && d != "true" && t ~ /^agent-v[0-9]+[.][0-9]+[.][0-9]+/) print substr(t, 8); t = "" }' \
      | sort -V | tail -1)"
    [ -n "$atag" ] && atag="agent-v$atag"
    if [ -n "$atag" ]; then url="https://github.com/$REPO/releases/download/$atag/install.sh"
    else url="https://raw.githubusercontent.com/$REPO/main/agent/install.sh"; fi
  fi
  say ""
  say "the Sigil agent: handing over to its installer (${atag:-main})"
  curl -fsSL "$url" | SIGIL_COMPILER_INSTALLED=1 bash || die "the agent's installer failed (above)"
  exit 0
fi

say ""
say "next:"
say "  sigil skill -o SKILL.md      # hand this file to your coding agent"
say "  sigil check agent.agir"
say "  sigil lower agent.agir --target adk -o out/"
