#!/usr/bin/env bash
#
# The Sigil agent's installer — https://sigilagent.com
#
#   curl -fsSL https://github.com/sigilagent/sigil/releases/download/agent-vX.Y.Z/install.sh | bash
#
# or through the compiler's installer, which installs the compiler and then hands
# over to the newest agent release's copy of this script:
#
#   curl -fsSL https://github.com/sigilagent/sigil/releases/latest/download/install.sh | bash -s -- --agent
#
# What it does:
#   1. fetches the Sigil agent into   ~/.sigil/app   (override with $SIGIL_HOME)
#   2. makes sure the jac it runs on is the version it pins (jac.toml `jac-version`),
#      installing that native `jac` binary into ~/.local/bin if yours differs
#   3. provisions the runtime deps (PyYAML + the LLM runtime) into the project
#   4. drops a `sigil-agent` launcher onto your PATH  (~/.local/bin, override
#      $SIGIL_BIN_DIR), and takes away the `sigil` shim an earlier install left there:
#      `sigil` is the compiler's command now
#   4b. installs the compiler, `sigil`, which the agent lowers through: the one this
#      release runs (the repo copy: the newest), unless it is installed already
#      (SIGIL_NO_COMPILER=1 skips it)
#   5. compiles Sigil once, where it will run, so the first command starts warm
#   6. on a fresh install at a terminal: connects a model (`sigil-agent setup`) and asks
#      whether Sigil should start when you log in
#   7. starts Sigil (the scheduler and the Observatory); an update restarts
#      whichever of them was already running, so they pick up the new code
#
# Nothing here needs root. Re-running is safe: it updates an existing install.
#
# Env knobs:
#   SIGIL_HOME     where the source lives      (default: ~/.sigil/app)
#   SIGIL_BIN_DIR  where the launcher goes     (default: ~/.local/bin)
#   SIGIL_PATH_CHECK=0  don't ask for SIGIL_BIN_DIR on PATH (the npm package
#                  puts its own `sigil-agent` there and keeps this shim private)
#   SIGIL_SOURCE_TARBALL  a source archive to install instead of downloading one
#   SIGIL_REF      branch / tag / commit       (default: main in the repo copy;
#                  a release asset is rewritten to pin its own tag — see below)
#   JAC_VERSION    the jac to install          (default: the fetched tree's pin)
#   SIGIL_PRECOMPILE=0  skip step 5 (the first command compiles instead)
#   SIGIL_WIZARD=0      skip step 6's questions (also skipped with no terminal)
#   SIGIL_AUTOSTART=1|0 answer "start at login?" in advance, with or without a terminal
#   SIGIL_START=1|0     start Sigil at the end (default: 1 at a terminal, 0 otherwise)
#   SIGIL_STATE_HOME    Sigil's state dir, when it is not ~/.sigil (the npm launcher sets it)
#   SIGIL_COMPILER_VERSION  the compiler to install in step 4b (v0.8.0; default: the
#                       one this release runs, the newest in the repo copy)
#   SIGIL_NO_COMPILER=1 skip step 4b (SIGIL_COMPILER_INSTALLED=1, set by the compiler's
#                       installer when it hands over, skips it too, unless this
#                       release runs another compiler than the one it installed)

set -euo pipefail

REPO="sigilagent/sigil"
SIGIL_HOME="${SIGIL_HOME:-$HOME/.sigil/app}"
BIN_DIR="${SIGIL_BIN_DIR:-$HOME/.local/bin}"
# Self-pinning releases: the release workflow rewrites DEFAULT_REF to the tag in
# the copy it attaches to a GitHub Release, so `releases/latest/download/install.sh`
# installs exactly the released commit — not whatever main happens to be. The repo
# copy stays on main. SIGIL_REF always overrides either.
DEFAULT_REF="main"
REF="${SIGIL_REF:-$DEFAULT_REF}"
# The compiler this agent runs: the release workflow rewrites DEFAULT_COMPILER to its
# tag (v0.8.0) in the copy it attaches to a release, and step 4b installs that one;
# the repo copy installs the newest. SIGIL_COMPILER_VERSION overrides either.
DEFAULT_COMPILER=""
COMPILER="${SIGIL_COMPILER_VERSION:-$DEFAULT_COMPILER}"
case "$COMPILER" in latest) COMPILER="" ;; [0-9]*) COMPILER="v$COMPILER" ;; esac
# The PATH you came in with: installing jac below prepends ~/.local/bin for this
# script only, and the closing PATH advice has to describe your shell, not ours.
ORIG_PATH="$PATH"

# ---- pretty output -----------------------------------------------------------
if [ -t 1 ]; then
  P=$'\033[1;35m'; Y=$'\033[1;33m'; R=$'\033[1;31m'; G=$'\033[1;32m'; D=$'\033[0m'
else
  P=""; Y=""; R=""; G=""; D=""
fi
info() { printf '%s::%s %s\n' "$P" "$D" "$*"; }
warn() { printf '%s!!%s %s\n' "$Y" "$D" "$*" >&2; }
die()  { printf '%sxx%s %s\n' "$R" "$D" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

printf '\n%s  ◆ Sigil installer%s\n\n' "$P" "$D"

# A fresh install gets the wizard; an update (`sigil-agent update` re-runs this script)
# gets none of it, and restarts what was running instead. Both facts have to be
# read before step 1 replaces the tree.
FRESH=1
[ -f "$SIGIL_HOME/src/main.jac" ] && FRESH=0
STATE_DIR="${SIGIL_STATE_HOME:-$HOME/.sigil}"
pid_live() { local p; p="$(cat "$STATE_DIR/run/$1.pid" 2>/dev/null || true)"; [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }
WAS_DAEMON=0; WAS_SERVE=0
if [ "$FRESH" = 0 ]; then
  if pid_live daemon; then WAS_DAEMON=1; fi
  if pid_live observatory; then WAS_SERVE=1; fi
fi

# ---- 1. fetch Sigil source ---------------------------------------------------
# The repo holds two projects: the agent (agent/, what this installs) and the
# compiler (compiler/, which has its own installer). $SIGIL_HOME gets the agent
# flat: agent/'s files with the repo's docs/, examples/, LICENSE and README
# beside them, the layout the container image has too. Flat, and at the same
# path every earlier install used, on purpose: jac keys the agent's graph to the
# project's directory, so an agent that moved would open a new, empty graph.
#
# Only the files the last install put there are replaced or removed (its list is
# $SIGIL_HOME/.sigil-files; for an install by an earlier installer, the files its
# git checkout tracked). The graph in .jac/, compiled skills in src/crystallized,
# a skill's AG-IR in src/ and every other file Sigil wrote are left as they are.
info "Fetching Sigil ($REF) → $SIGIL_HOME"
mkdir -p "$(dirname "$SIGIL_HOME")"
work="$(mktemp -d)"
cleanup_work() { rm -rf "$work"; }
trap cleanup_work EXIT
if [ -n "${SIGIL_SOURCE_TARBALL:-}" ]; then
  # a source archive you already have (air-gapped installs, the test suite)
  cp "$SIGIL_SOURCE_TARBALL" "$work/src.tgz" || die "could not read $SIGIL_SOURCE_TARBALL."
else
  curl -fsSL "https://github.com/$REPO/archive/refs/heads/$REF.tar.gz" -o "$work/src.tgz" 2>/dev/null \
    || curl -fsSL "https://github.com/$REPO/archive/refs/tags/$REF.tar.gz" -o "$work/src.tgz" 2>/dev/null \
    || curl -fsSL "https://github.com/$REPO/archive/$REF.tar.gz" -o "$work/src.tgz" \
    || die "could not download Sigil source for '$REF'."
fi
# GitHub writes the commit into the archive's header; `git get-tar-commit-id`
# reads it, and without git the same 40 hex digits are found by hand.
commit="$(gzip -dc "$work/src.tgz" | git get-tar-commit-id 2>/dev/null || true)"
[ -n "$commit" ] || commit="$(gzip -dc "$work/src.tgz" | head -c 2048 | tr -d '\000' \
  | grep -ao 'comment=[0-9a-f]\{40\}' | head -1 | cut -d= -f2 || true)"
mkdir -p "$work/x" && tar -xzf "$work/src.tgz" -C "$work/x" || die "could not unpack the Sigil source."
top="$(find "$work/x" -mindepth 1 -maxdepth 1 -type d | head -1)"
[ -n "$top" ] || die "unexpected source archive layout."
stage="$work/stage"; mkdir -p "$stage"
if [ -f "$top/agent/src/main.jac" ]; then
  cp -R "$top/agent/." "$stage/"
  for x in docs examples LICENSE README.md CITATION.cff; do
    [ -e "$top/$x" ] && cp -R "$top/$x" "$stage/"
  done
else
  cp -R "$top/." "$stage/"   # a tree from before the split is the agent itself
fi
[ -f "$stage/src/main.jac" ] || die "Sigil source looks incomplete (no src/main.jac for '$REF')."

# A git repository here is the checkout an earlier installer made (a clone with
# --depth 1, so it has .git/shallow), and .sigil-files takes its place below. Any
# other repository is someone's own clone: its files would be replaced and its
# history deleted, so stop before touching anything.
if [ -e "$SIGIL_HOME/.git" ] && ! { [ -d "$SIGIL_HOME/.git" ] && [ -f "$SIGIL_HOME/.git/shallow" ]; }; then
  die "$SIGIL_HOME is a git repository with history, not an install. Installing would replace its files and delete that history. Point SIGIL_HOME at another directory (the default is ~/.sigil/app), or remove $SIGIL_HOME/.git yourself first."
fi

export LC_ALL=C
: > "$work/old.txt"
if [ -f "$SIGIL_HOME/.sigil-files" ]; then
  cp "$SIGIL_HOME/.sigil-files" "$work/old.txt"
elif [ -d "$SIGIL_HOME/.git" ] && have git; then
  git -C "$SIGIL_HOME" ls-files > "$work/old.txt" 2>/dev/null || true
fi
(cd "$stage" && find . \( -type f -o -type l \) | sed 's|^\./||' | sort) > "$work/new.txt"
mkdir -p "$SIGIL_HOME"
sort -u "$work/old.txt" | comm -23 - "$work/new.txt" | while IFS= read -r f; do
  [ -n "$f" ] && rm -f "$SIGIL_HOME/$f"
done
(cd "$stage" && tar -cf - .) | (cd "$SIGIL_HOME" && tar -xf -) || die "could not write $SIGIL_HOME."
cp "$work/new.txt" "$SIGIL_HOME/.sigil-files"
printf '%s %s\n' "$REF" "${commit:-unknown}" > "$SIGIL_HOME/.sigil-source"
# An earlier installer kept a shallow git checkout here (checked above); its file
# list is .sigil-files now.
rm -rf "$SIGIL_HOME/.git"
unset LC_ALL
# An install that reports success while running last month's code is the one
# outcome worth an explicit check.
cmp -s "$stage/src/main.jac" "$SIGIL_HOME/src/main.jac" \
  || die "update did not take: $SIGIL_HOME/src/main.jac is not the one fetched for '$REF'."
APP="$SIGIL_HOME"

# ---- 2. the jac this Sigil pins ----------------------------------------------
# PINNED: jac ships breaking changes as clean breaks, so Sigil runs on exactly the
# jac it was tested against. The pin is jac.toml's `jac-version` in the tree just
# fetched, so a release's installer and the tree it installs cannot disagree.
# Unpinned, this installed whatever jac was newest — v0.37 made a jac.toml table
# a hard error and every fresh install broke. Worse, an existing jac was kept
# whatever its version, so `sigil-agent update` left every earlier install (jac 0.36.1)
# on a jac whose `jac run` rejects the flags this tree passes.
DEFAULT_JAC_VERSION="0.37.25"   # for a tree from before jac.toml carried the pin
pinned="$(sed -n 's/^jac-version *= *"=*\([0-9][0-9.]*\)".*/\1/p' "$APP/jac.toml" 2>/dev/null | head -1 || true)"
JAC_VERSION="${JAC_VERSION:-${pinned:-$DEFAULT_JAC_VERSION}}"
jac_ver() { "$1" --version 2>/dev/null | sed -n 's/^jac \([0-9][0-9.]*\).*/\1/p' | head -1 || true; }

JAC_BIN="$(command -v jac 2>/dev/null || true)"
found="${JAC_BIN:+$(jac_ver "$JAC_BIN")}"
if [ -n "$JAC_BIN" ] && [ "$found" = "$JAC_VERSION" ]; then
  info "Found jac $JAC_VERSION: $JAC_BIN"
else
  if [ -n "$JAC_BIN" ]; then
    info "Found jac ${found:-of unknown version} at $JAC_BIN; this Sigil runs on jac $JAC_VERSION — installing it to ~/.local/bin…"
  else
    info "Installing the native jac runtime (v${JAC_VERSION})…"
  fi
  curl -fsSL https://raw.githubusercontent.com/jaseci-labs/jaseci/main/scripts/install.sh \
    | bash -s -- --version "$JAC_VERSION" \
    || die "jac $JAC_VERSION install failed. See https://www.jac-lang.org for manual instructions."
  export PATH="$HOME/.local/bin:$PATH"
  JAC_BIN="$HOME/.local/bin/jac"
  got="$(jac_ver "$JAC_BIN")"
  [ "$got" = "$JAC_VERSION" ] || die "installed jac reports '${got:-nothing}', expected $JAC_VERSION ($JAC_BIN)."
  # An older jac EARLIER on your PATH (a venv, conda, /usr/local) still answers to
  # `jac` in your shell. Sigil does not care — the launcher below is pinned to
  # this binary — but you should know which one you get when you type `jac`.
  shadow="$(PATH="$ORIG_PATH" command -v jac 2>/dev/null || true)"
  if [ -n "$shadow" ] && [ "$shadow" != "$JAC_BIN" ]; then
    warn "your PATH finds another jac first ($shadow, $(jac_ver "$shadow")). Sigil uses $JAC_BIN."
  fi
fi

# ---- 3. runtime dependencies -------------------------------------------------
# Bare `jac install` provisions two things at once: jac.toml's [dependencies] (pyyaml
# for the AG-IR compiler, rich + prompt_toolkit for the `chat` REPL) AND the capability
# closures jac derives from the config — among them `llm`, which is what puts the
# litellm/pillow/loguru model backend on disk.
#
# That second half is why jac.toml carries a top-level [byllm] section. Through jac 0.34
# the runtime closure shipped litellm itself and the section did nothing; 0.36 dropped it
# from the closure, leaving it an optional dep of byLLM that jac resolves only for a
# project whose config asks for the `llm` capability. Miss the opt-in and the install
# still reports success — byLLM just falls back to its stub and every model call dies
# later with an unreadable AttributeError.
# Do NOT re-list packages here: an explicit list silently drifts from jac.toml, and
# a dependency added there but missed here breaks that feature on a fresh install
# (this is exactly how `sigil-agent chat` shipped broken with "No module named 'rich'").
info "Provisioning dependencies (LLM runtime, chat REPL, everything jac.toml declares)…"
# Keep the output: this is the first place an incompatible jac shows itself, and
# discarding stderr turned "your runtime cannot parse jac.toml" into a one-line
# warning nobody could act on. Same reasoning as the byLLM probe below — an
# install that reports success while being unusable is the failure worth catching.
if ! dep_log="$( cd "$APP" && "$JAC_BIN" install 2>&1 )"; then
  warn "dependency install failed — Sigil will not run until this is fixed:"
  printf '%s\n' "$dep_log" | sed 's/^/    /' >&2
  case "$dep_log" in
    *"jac.toml is invalid"*)
      warn "  this jac ($("$JAC_BIN" --version 2>/dev/null | head -1)) cannot parse Sigil's jac.toml"
      warn "  (JAC_VERSION=$JAC_VERSION; the tree pins ${pinned:-nothing})."
      ;;
    *) warn "  re-run \`$JAC_BIN install\` in $APP before your first solve." ;;
  esac
fi

# An install that "succeeds" with no model backend is the one failure worth catching
# here, because nothing else notices until the user's first solve. Ask byLLM directly
# whether its litellm backend resolved rather than trusting the exit code above.
probe_dir="$(mktemp -d)"
cat > "$probe_dir/probe.jac" <<'PROBE'
with entry {
    import from jaclang.byllm._optdeps.litellm { HAS_LITELLM }
    print("sigil-llm-ok" if HAS_LITELLM else "sigil-llm-missing");
}
PROBE
probe_out="$( cd "$APP" && "$JAC_BIN" run --no-serve "$probe_dir/probe.jac" 2>/dev/null || true )"
case "$probe_out" in
  *sigil-llm-ok*)
    info "LLM runtime ready (byLLM + litellm)."
    ;;
  *)
    warn "byLLM resolved no litellm backend — model calls will fail on the first solve."
    warn "  fix: cd $APP && $JAC_BIN install   (jac.toml must keep its top-level [byllm] section)"
    ;;
esac
rm -rf "$probe_dir"

# ---- 4. launcher on PATH -----------------------------------------------------
mkdir -p "$BIN_DIR"
cat > "$BIN_DIR/sigil-agent" <<EOF
#!/usr/bin/env bash
# Sigil agent launcher shim — installed by install.sh
# Capture the invocation directory BEFORE cd-ing, or the wrapper's
# SIGIL_PWD default records the app dir and every relative path the
# user typed (e.g. \`sigil-agent compile ./SKILL.md\`) resolves wrong.
export SIGIL_PWD="\${SIGIL_PWD:-\$PWD}"
# The jac this install verified (jac.toml's pin) — not whichever \`jac\` a
# later shell finds first. SIGIL_JAC set by the caller still wins.
export SIGIL_JAC="\${SIGIL_JAC:-$JAC_BIN}"
cd "$APP" && exec ./sigil "\$@"
EOF
chmod +x "$BIN_DIR/sigil-agent"
chmod +x "$APP/sigil" 2>/dev/null || true

# Until the compiler took the name, the agent's command was `sigil`, and an install
# from then left its shim at $BIN_DIR/sigil. Take that shim away; a `sigil` that is
# anything else (the compiler, or something of yours) stays where it is.
if [ -f "$BIN_DIR/sigil" ] && grep -q '^# Sigil launcher shim — installed by install.sh$' "$BIN_DIR/sigil" 2>/dev/null; then
  rm -f "$BIN_DIR/sigil"
  info "The agent's command is sigil-agent now; \`sigil\` is the compiler's."
fi

# ---- 4b. the compiler ----------------------------------------------------------
# The agent lowers through the compiler, `sigil`, a program of its own on its own
# release line. A release of the agent runs one compiler release, COMPILER above:
# install it, with that release's own installer, unless it is the one installed
# already. The repo copy installs the newest, unless the compiler's installer just
# did (it hands over to this script with SIGIL_COMPILER_INSTALLED=1); a latest
# release without a compiler build is not the compiler's (the newest releases before
# the split were the agent's), so it is skipped. SIGIL_NO_COMPILER=1 skips all of
# it. Not fatal: the agent compiles and runs skills without the compiler; only
# lowering to a framework (`sigil-agent lower`) needs it.
if [ "${SIGIL_NO_COMPILER:-0}" != 1 ]; then
  # `sigil` is a command for you: on PATH with the launcher, except where the npm
  # package keeps the launcher off PATH (SIGIL_PATH_CHECK=0), where it goes to the
  # compiler's own default.
  cbin="$BIN_DIR"; [ "${SIGIL_PATH_CHECK:-1}" = 0 ] && cbin="$HOME/.local/bin"
  if [ -n "$COMPILER" ]; then
    cbase="https://github.com/$REPO/releases/download/$COMPILER"
    chave="$("$cbin/sigil" version 2>/dev/null | sed -n 's/^sigil \([0-9][0-9.]*\).*/\1/p' | head -1 || true)"
    if [ "v$chave" = "$COMPILER" ]; then
      [ "${SIGIL_COMPILER_INSTALLED:-0}" = 1 ] || info "The compiler (sigil) is $COMPILER already, the one this release runs."
    else
      info "Installing the compiler (sigil) this release runs, $COMPILER${chave:+ (in place of $chave)}…"
      if ! curl -fsSL "$cbase/install.sh" | SIGIL_COMPILER_ONLY=1 SIGIL_COMPILER_VERSION="$COMPILER" SIGIL_BIN_DIR="$cbin" bash; then
        warn "the compiler did not install (above); later: curl -fsSL $cbase/install.sh | SIGIL_COMPILER_ONLY=1 bash"
      fi
    fi
  elif [ "${SIGIL_COMPILER_INSTALLED:-0}" != 1 ]; then
    cbase="https://github.com/$REPO/releases/latest/download"
    if curl -fsIL -o /dev/null "$cbase/sigil-linux-x86_64.tar.gz" 2>/dev/null; then
      info "Installing the compiler (sigil), its newest release…"
      if ! curl -fsSL "$cbase/install.sh" | SIGIL_COMPILER_ONLY=1 SIGIL_BIN_DIR="$cbin" bash; then
        warn "the compiler did not install (above); later: curl -fsSL $cbase/install.sh | SIGIL_COMPILER_ONLY=1 bash"
      fi
    else
      info "No compiler release yet; \`sigil-agent update\` installs it once there is one."
    fi
  fi
fi

# Run the launcher just installed. In this script SIGIL_HOME is the APP dir; to
# Sigil itself SIGIL_HOME is the STATE dir (~/.sigil). Hand Sigil the second
# meaning, never the first, or its graph and logs would land inside the app.
run_sigil() {
  if [ -n "${SIGIL_STATE_HOME:-}" ]; then
    env SIGIL_HOME="$SIGIL_STATE_HOME" "$BIN_DIR/sigil-agent" "$@"
  else
    env -u SIGIL_HOME "$BIN_DIR/sigil-agent" "$@"
  fi
}

# ---- 5. compile once, where it will run ---------------------------------------
# jac compiles a program the first time it runs it, and caches the result keyed
# to the program's absolute path, so this is the one place it can happen ahead
# of time: the path is final now. Without it, the user's first command printed
# a page of "Compiling server modules…" and took a minute or more.
if [ "${SIGIL_PRECOMPILE:-1}" != 0 ]; then
  mkdir -p "$STATE_DIR/log"
  clog="$STATE_DIR/log/install-compile.log"
  info "Compiling Sigil (once; a minute or two)…"
  t0="$(date +%s)"
  # `local help`, not `help`: the launcher answers a bare `help` itself, in bash,
  # without ever starting jac — and starting jac on main.jac is the whole point.
  ( SIGIL_NO_DAEMON=1 SIGIL_NO_SERVE=1 run_sigil local help ) >"$clog" 2>&1 &
  cpid=$!
  if [ -t 1 ]; then
    while kill -0 "$cpid" 2>/dev/null; do
      printf '\r   %ss ' "$(( $(date +%s) - t0 ))"
      sleep 1
    done
    printf '\r'
  fi
  if wait "$cpid" && grep -q "the skill compiler" "$clog"; then
    info "Compiled in $(( $(date +%s) - t0 ))s; later runs start from the cache."
  else
    warn "the precompile did not finish; Sigil will compile on its first run instead."
    warn "  log: $clog"
    tail -5 "$clog" | sed 's/^/    /' >&2
  fi
fi

# ---- 5b. re-lower existing skills with the compiler just installed -------------
# A skill's contract is its AG-IR; the module beside it is what the compiler of
# its day made of that. An update that fixes the lowering would otherwise reach
# no skill already compiled. `relower` re-emits each one from its stored AG-IR,
# with no model call, through the same compile gate; a skill whose new lowering
# fails the gate keeps its module. Updates only, and SIGIL_RELOWER=0 skips it.
if [ "$FRESH" = 0 ] && [ "${SIGIL_RELOWER:-1}" != 0 ]; then
  rlog="$STATE_DIR/log/install-relower.log"
  mkdir -p "$STATE_DIR/log"
  info "Re-lowering your compiled skills with this version's compiler…"
  if ( SIGIL_NO_DAEMON=1 SIGIL_NO_SERVE=1 SIGIL_AUTOSTART=0 run_sigil local relower ) >"$rlog" 2>&1; then
    # `|| true`: with no compiled skills there is no relower line, and under
    # pipefail an empty grep would end the whole update here.
    summary="$(grep '^relower' "$rlog" | tail -1 || true)"
    info "${summary:-relower: no compiled skills}"
  else
    warn "re-lowering did not finish; your skills keep their current modules."
    warn "  log: $rlog   (retry: sigil-agent relower)"
  fi
fi

# ---- 6. first-run wizard -------------------------------------------------------
# `curl … | bash` gives this script the pipe as stdin, so questions are read from
# the terminal itself. No terminal (CI, a provisioning script): no questions.
#
# The terminal's own device, not /dev/tty: on macOS, kqueue cannot watch the
# /dev/tty alias, so `sigil-agent setup` (a prompt_toolkit prompt) reading it sees
# end-of-input at once and quits before its first question. The device it
# stands for (/dev/ttys003, /dev/pts/0) works everywhere.
term_dev() {
  local t
  t="$(ps -o tty= -p $$ 2>/dev/null | tr -d ' ' || true)"
  case "$t" in
    ""|"?"|"??") echo /dev/tty ;;
    /*) echo "$t" ;;
    *) echo "/dev/$t" ;;
  esac
}
TTYDEV="$(term_dev)"
TTY=""
if [ "$FRESH" = 1 ] && [ "${SIGIL_WIZARD:-1}" != 0 ] && { : <"$TTYDEV"; } 2>/dev/null; then
  TTY=1
fi
ask() {  # ask "question" Y|N  -> 0 for yes
  local a hint="[y/N]"
  [ "$2" = Y ] && hint="[Y/n]"
  printf '%s??%s %s %s ' "$P" "$D" "$1" "$hint" >"$TTYDEV"
  read -r a <"$TTYDEV" || a=""
  case "${a:-$2}" in [Yy]*) return 0 ;; *) return 1 ;; esac
}
if [ -n "$TTY" ]; then
  # Setup requires a connection and does not finish without one; ^C leaves it
  # for later (`sigil-agent setup`, or the first `sigil-agent` asks again).
  SIGIL_NO_DAEMON=1 SIGIL_NO_SERVE=1 run_sigil setup <"$TTYDEV" >"$TTYDEV" 2>&1 \
    || warn "setup did not finish — run \`sigil-agent setup\` when you are ready."
fi
AUTOSTART="${SIGIL_AUTOSTART:-}"
if [ -z "$AUTOSTART" ] && [ -n "$TTY" ]; then
  if ask "Start Sigil automatically when you log in?" Y; then AUTOSTART=1; else AUTOSTART=0; fi
fi
SERVICE=""
if [ "$AUTOSTART" = 1 ]; then
  if out="$(SIGIL_NO_DAEMON=1 SIGIL_NO_SERVE=1 run_sigil daemon install 2>&1)"; then
    SERVICE=1
    info "Sigil starts at login (the scheduler and the Observatory). Undo: sigil-agent daemon uninstall"
  else
    warn "could not add Sigil to login items:"
    printf '%s\n' "$out" | sed 's/^/    /' >&2
  fi
fi

# ---- 7. start it ---------------------------------------------------------------
STARTED=""
if [ "$FRESH" = 1 ]; then
  START="${SIGIL_START:-}"
  if [ -z "$START" ]; then
    if [ -n "$TTY" ]; then START=1; else START=0; fi
  fi
  if [ -n "$SERVICE" ]; then
    # Installing the login service started it already (launchd RunAtLoad,
    # systemd --now). A `sigil-agent start` now would race it: neither has written its
    # pidfile yet, so each would start a second scheduler and Observatory.
    info "Starting Sigil through its login service…"
    for _ in $(seq 1 60); do pid_live daemon && break; sleep 1; done
    if pid_live daemon; then
      printf '    scheduler   : running (login service)\n    observatory : http://localhost:8199   (still building the web client, ~25s)\n'
    else
      warn "the login service has not come up yet; \`sigil-agent daemon status\` and \`sigil-agent daemon logs\` say why."
    fi
    STARTED=1
  elif [ "$START" = 1 ]; then
    info "Starting Sigil…"
    run_sigil start 2>&1 | grep -E '^(scheduler|observatory) +:' | sed 's/^/    /' || true
    STARTED=1
  fi
else
  # An update replaced the code under whatever was running: restart exactly
  # those, so nothing keeps serving the previous version.
  if [ "$WAS_DAEMON" = 1 ]; then
    info "Restarting the scheduler on the new version…"
    run_sigil daemon restart >/dev/null 2>&1 || true
  fi
  if [ "$WAS_SERVE" = 1 ]; then
    info "Restarting the Observatory on the new version…"
    { run_sigil serve stop && run_sigil serve start; } >/dev/null 2>&1 || true
  fi
fi

# ---- done --------------------------------------------------------------------
printf '\n%s  ✓ Sigil agent installed%s\n\n' "$G" "$D"
printf '    source     %s\n' "$APP"
printf '    launcher   %s\n\n' "$BIN_DIR/sigil-agent"

case "${SIGIL_PATH_CHECK:-1}:$ORIG_PATH:" in
  0:*|false:*|no:*|off:*) : ;;
  *":$BIN_DIR:"*) : ;;
  *) warn "add the launcher to your PATH:  export PATH=\"$BIN_DIR:\$PATH\"" ;;
esac

if [ "$FRESH" = 0 ]; then
  printf '  Updated to %s. Your graph, skills and settings are where they were.\n\n' "$REF"
elif [ -n "$STARTED" ]; then
  cat <<'EOF'
  Sigil is running.
    sigil-agent                        # chat with your agent
    sigil-agent compile ./SKILL.md     # compile a skill
    http://localhost:8199              # the Observatory (sigil-agent observatory)

  Docs: https://sigilagent.com   ·   https://github.com/sigilagent/sigil
EOF
else
  cat <<'EOF'
  Next:
    sigil-agent setup                  # connect a model: sign in with ChatGPT, Claude Code,
                                       # OpenRouter, a local Ollama, or paste a key
    sigil-agent start                  # the scheduler + the Observatory (http://localhost:8199)
    sigil-agent daemon install         # …and start them at login

    sigil-agent                        # chat with your agent
    sigil-agent solve "turn report.pdf into a clean CSV"

  Docs: https://sigilagent.com   ·   https://github.com/sigilagent/sigil
EOF
fi
