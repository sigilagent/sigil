#!/usr/bin/env bash
# install-sigilc.sh — install sigilc, the lean Sigil compiler, as one binary.
#
#   curl -fsSL https://github.com/sigilagent/sigil/releases/latest/download/install-sigilc.sh | bash
#
# sigilc checks an AG-IR and lowers it to Google ADK, the OpenAI Agents SDK or
# Microsoft Agent Framework. It makes no model call and opens no connection. This
# script is the only part that touches the network: it downloads one file, the
# binary for this machine, from the GitHub release, checks it against the
# release's SHA-256, and puts it in ~/.local/bin. No root, no other changes.
#
# Environment:
#   SIGILC_VERSION   release tag to install (v0.8.0). Default: the release this
#                    script shipped with, or the latest when run from a checkout.
#   SIGILC_BIN_DIR   where to put the binary (default ~/.local/bin)
#   SIGILC_FROM      install this local file instead of downloading (a mirror, an
#                    air-gapped machine, CI); SIGILC_FROM_SHA256 checks it if set
#   SIGILC_REPO      owner/repo to download from (default sigilagent/sigil)
#
# Binaries exist for linux-x86_64, linux-aarch64 and macos-aarch64 (glibc on
# Linux). Elsewhere, use the container image: ghcr.io/sigilagent/sigilc.
set -euo pipefail

# Self-pinning releases: the release workflow rewrites DEFAULT_TAG to the tag, so
# the installer attached to a release installs that release's binary.
DEFAULT_TAG="latest"
TAG="${SIGILC_VERSION:-$DEFAULT_TAG}"
REPO="${SIGILC_REPO:-sigilagent/sigil}"
BIN_DIR="${SIGILC_BIN_DIR:-$HOME/.local/bin}"

say() { printf '%s\n' "$*" >&2; }
die() { say "install-sigilc: $*"; exit 1; }

case "$(uname -s)" in
  Linux)  os=linux ;;
  Darwin) os=macos ;;
  *) die "no sigilc binary for $(uname -s). On Windows run this inside WSL, or use the container image: docker run --rm -v \"\$PWD:/work\" ghcr.io/sigilagent/sigilc check agent.agir" ;;
esac
case "$(uname -m)" in
  x86_64|amd64)  arch=x86_64 ;;
  aarch64|arm64) arch=aarch64 ;;
  *) die "no sigilc binary for $(uname -m)" ;;
esac
if [ "$os" = macos ] && [ "$arch" = x86_64 ]; then
  die "no sigilc binary for Intel Macs. Use the container image: docker run --rm -v \"\$PWD:/work\" ghcr.io/sigilagent/sigilc check agent.agir"
fi
if [ "$os" = linux ] && (ldd --version 2>&1 || true) | grep -qi musl; then
  die "this is a musl system (Alpine); the sigilc binary needs glibc. Use the container image: ghcr.io/sigilagent/sigilc"
fi
asset="sigilc-$os-$arch"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else die "need sha256sum or shasum to verify the download"; fi
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/sigilc-install.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

if [ -n "${SIGILC_FROM:-}" ]; then
  [ -f "$SIGILC_FROM" ] || die "SIGILC_FROM is not a file: $SIGILC_FROM"
  cp "$SIGILC_FROM" "$tmp/sigilc"
  if [ -n "${SIGILC_FROM_SHA256:-}" ]; then
    got="$(sha256_of "$tmp/sigilc")"
    [ "$got" = "$SIGILC_FROM_SHA256" ] || die "checksum mismatch for $SIGILC_FROM: expected $SIGILC_FROM_SHA256, got $got"
  fi
  say "installing sigilc from $SIGILC_FROM"
else
  command -v curl >/dev/null 2>&1 || die "need curl"
  if [ "$TAG" = latest ]; then base="https://github.com/$REPO/releases/latest/download"
  else base="https://github.com/$REPO/releases/download/$TAG"; fi
  say "downloading $asset ($TAG) from github.com/$REPO"
  curl -fL --retry 3 --progress-bar -o "$tmp/sigilc" "$base/$asset" \
    || die "could not download $base/$asset"
  curl -fsSL --retry 3 -o "$tmp/sigilc.sha256" "$base/$asset.sha256" \
    || die "could not download $base/$asset.sha256"
  want="$(awk '{print $1}' "$tmp/sigilc.sha256")"
  got="$(sha256_of "$tmp/sigilc")"
  [ -n "$want" ] && [ "$got" = "$want" ] || die "checksum mismatch for $asset: expected ${want:-<none>}, got $got"
  say "checksum ok: $got"
fi

mkdir -p "$BIN_DIR"
chmod 0755 "$tmp/sigilc"
mv -f "$tmp/sigilc" "$BIN_DIR/sigilc"

# The first run unpacks the runtime the binary carries into ~/.cache/jac (about
# 490 MB, once). Do it now so the first real command is fast, and so a binary
# that cannot run on this machine fails here instead of later.
say "unpacking the runtime (once, a few seconds)..."
ver="$("$BIN_DIR/sigilc" version 2>/dev/null)" || die "$BIN_DIR/sigilc was installed but does not run on this machine"
say "installed $ver -> $BIN_DIR/sigilc"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) say ""; say "$BIN_DIR is not on your PATH. Add it:"; say "  export PATH=\"$BIN_DIR:\$PATH\"" ;;
esac
say ""
say "next:"
say "  sigilc skill -o SKILL.md      # hand this file to your coding agent"
say "  sigilc check agent.agir"
say "  sigilc lower agent.agir --target adk -o out/"
