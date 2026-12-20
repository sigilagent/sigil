#!/usr/bin/env bash
# Build the Sigil agent image from this checkout (run from anywhere).
#
#   ./docker/build.sh                 # tags sigil-agent:local
#   ./docker/build.sh sigil-agent:dev # any tag
#
# Reads the jac pin from jac.toml (the one place it lives) and passes it as
# JAC_VERSION, so the base image is always the jac this tree runs on.
#
# The context is a tarball of the files git knows about, not the directory: a
# working checkout carries untracked weight (skillsbench/, a live graph in .jac/)
# that must never reach an image, and the legacy builder — still the default
# where buildx is missing — ignores docker/Dockerfile.dockerignore entirely.
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-sigil-agent:local}"
JAC_VERSION="$(sed -n 's/^jac-version *= *"=*\([0-9][0-9.]*\)".*/\1/p' jac.toml | head -1)"
[ -n "$JAC_VERSION" ] || { echo "no jac-version pin in jac.toml" >&2; exit 1; }

echo "==> building $TAG on jaseci/jaclang:$JAC_VERSION" >&2
# macOS tar ships provenance xattrs the daemon refuses to apply ("lsetxattr ...
# operation not supported"), so strip them there; GNU tar has no such flags.
strip=()
tar --version 2>/dev/null | grep -q bsdtar && strip=(--no-xattrs --no-mac-metadata)
# The agent is one project of a two-project repo: its own files come from here,
# and docs/, examples/, the licence and the README from the repo root. The image
# keeps the flat layout it always had (/opt/sigil/app/{src,docs,examples,...}).
ROOT="$(cd .. && pwd)"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
git ls-files -co --exclude-standard sigil jac.toml observatory.jac src web docker \
  | tar -cf - -T - | tar -xf - -C "$stage"
(cd "$ROOT" && git ls-files -co --exclude-standard docs examples LICENSE README.md | tar -cf - -T -) \
  | tar -xf - -C "$stage"
(cd "$stage" && find . -mindepth 1 | sed 's|^\./||' | sort | COPYFILE_DISABLE=1 tar "${strip[@]}" --no-recursion -cf - -T -) \
  | docker build -f docker/Dockerfile --build-arg "JAC_VERSION=$JAC_VERSION" -t "$TAG" -
