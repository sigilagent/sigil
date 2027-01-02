#!/usr/bin/env node
// sigil — the npm entry point (`npm i -g @sigilagent/sigil`, or `npx @sigilagent/sigil`).
//
// sigil is a native program, not a Node one. This launcher finds the build for
// this machine and runs it with your arguments. The first time, it downloads the
// build from the GitHub release with this package's version (one archive:
// sigil-<os>-<arch>.tar.gz, or .zip on Windows), checks it against the release's
// SHA-256, and unpacks it into ~/.cache/sigil/<version>/ (%LOCALAPPDATA%\sigil
// on Windows). After that it only runs the unpacked program.
//
// sigil itself makes no model call and opens no connection. This download is the
// only network access, and you can avoid it:
//   SIGIL_COMPILER_BINARY         run this program instead (the `sigil` of a
//                                 build you unpacked yourself)
//   SIGIL_COMPILER_DOWNLOAD_BASE  fetch <base>/sigil-<os>-<arch>.<ext> and .sha256
//                                 from a mirror
//   SIGIL_COMPILER_CACHE          where to keep the build
//
// No dependencies, and no install script: `npm install --ignore-scripts` works.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const https = require("https");
const { spawnSync } = require("child_process");

const pkg = require("../package.json");
const REPO = process.env.SIGIL_COMPILER_REPO || "sigilagent/sigil";

function die(msg) {
  process.stderr.write("sigil: " + msg + "\n");
  process.exit(1);
}

// The Linux builds link against glibc. Node built for musl (Alpine) reports no
// glibc runtime in its diagnostic report; /etc/alpine-release is the fallback.
function isMusl() {
  if (process.platform !== "linux") return false;
  try {
    const header = process.report.getReport().header;
    if (header) return !header.glibcVersionRuntime;
  } catch (_) { /* no report: look at the system instead */ }
  return fs.existsSync("/etc/alpine-release");
}

function asset() {
  const p = process.platform;
  const a = process.arch;
  const container = 'docker run --rm -v "$PWD:/work" ghcr.io/sigilagent/sigil check agent.agir';
  if (p === "linux" && isMusl()) {
    die("this is a musl system (Alpine, say), and the sigil builds for Linux need glibc. Use the container image instead:\n  " + container);
  }
  if (p === "linux" && a === "x64") return "sigil-linux-x86_64.tar.gz";
  if (p === "linux" && a === "arm64") return "sigil-linux-aarch64.tar.gz";
  if (p === "darwin" && a === "arm64") return "sigil-macos-aarch64.tar.gz";
  // arm64 Windows runs the x86_64 build under emulation
  if (p === "win32" && (a === "x64" || a === "arm64")) return "sigil-windows-x86_64.zip";
  die("no sigil build for " + p + "-" + a + ". Use the container image instead:\n  " + container);
}

function cacheRoot() {
  if (process.env.SIGIL_COMPILER_CACHE) return process.env.SIGIL_COMPILER_CACHE;
  if (process.platform === "win32" && process.env.LOCALAPPDATA) return path.join(process.env.LOCALAPPDATA, "sigil");
  return path.join(os.homedir(), ".cache", "sigil");
}

// tar unpacks both forms: the system tar on Linux and macOS, and on Windows the
// tar.exe that Windows 10 and 11 ship (bsdtar, which reads .zip too).
function unpack(archive, into) {
  const tar = process.platform === "win32" && process.env.SystemRoot
    ? path.join(process.env.SystemRoot, "System32", "tar.exe") : "tar";
  const r = spawnSync(tar, ["-xf", archive, "-C", into], { stdio: ["ignore", "ignore", "inherit"] });
  if (r.error) throw new Error("could not run tar to unpack the download: " + r.error.message);
  if (r.status !== 0) throw new Error("could not unpack " + archive);
}

function rmrf(p) {
  try { fs.rmSync(p, { recursive: true, force: true }); } catch (_) { /* not there */ }
}

function sha256(file) {
  return crypto.createHash("sha256").update(fs.readFileSync(file)).digest("hex");
}

// curl when it is there (it honours HTTPS_PROXY and the system trust store, which
// is what a corporate network needs); Node's https otherwise.
function fetchTo(url, dest) {
  const curl = spawnSync("curl", ["-fsSL", "--retry", "3", "-o", dest, url], { stdio: ["ignore", "ignore", "inherit"] });
  if (!curl.error) {
    if (curl.status !== 0) return Promise.reject(new Error("could not download " + url));
    return Promise.resolve();
  }
  return new Promise((resolve, reject) => {
    const get = (u, hops) => {
      https.get(u, (res) => {
        if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.location && hops < 6) {
          res.resume();
          return get(new URL(res.headers.location, u).toString(), hops + 1);
        }
        if (res.statusCode !== 200) {
          res.resume();
          return reject(new Error("HTTP " + res.statusCode + " for " + u));
        }
        const out = fs.createWriteStream(dest);
        res.pipe(out);
        out.on("finish", () => out.close(resolve));
        out.on("error", reject);
      }).on("error", reject);
    };
    get(url, 0);
  });
}

async function resolveBinary() {
  if (process.env.SIGIL_COMPILER_BINARY) {
    if (!fs.existsSync(process.env.SIGIL_COMPILER_BINARY)) die("SIGIL_COMPILER_BINARY is not a file: " + process.env.SIGIL_COMPILER_BINARY);
    return process.env.SIGIL_COMPILER_BINARY;
  }
  const version = pkg.version;
  if (version === "0.0.0") {
    die("this is an unreleased checkout of the launcher; set SIGIL_COMPILER_BINARY to a sigil program (`neojac build sigil` builds one, in dist/sigil/)");
  }
  const name = asset();
  const dir = path.join(cacheRoot(), version);
  const bin = path.join(dir, "sigil", process.platform === "win32" ? "sigil.exe" : "sigil");
  if (fs.existsSync(bin)) return bin;

  const base = process.env.SIGIL_COMPILER_DOWNLOAD_BASE || "https://github.com/" + REPO + "/releases/download/v" + version;
  fs.mkdirSync(dir, { recursive: true });
  removeStale(dir);
  const tmp = path.join(dir, "download-" + process.pid);
  const archive = tmp + "." + (name.endsWith(".zip") ? "zip" : "tar.gz");
  const unpacked = tmp + ".unpacked";
  // Whatever ends this process mid-download (an error, Ctrl-C, a kill) leaves no
  // partial download behind.
  const clean = () => { for (const f of [archive, tmp + ".sha256", unpacked]) rmrf(f); };
  const onSignal = (sig) => { clean(); process.kill(process.pid, sig); };
  const signals = ["SIGINT", "SIGTERM", "SIGHUP"];
  process.on("exit", clean);
  for (const sig of signals) process.once(sig, onSignal);
  process.stderr.write("sigil: downloading " + name + " " + version + " (once)...\n");
  try {
    await fetchTo(base + "/" + name, archive);
    await fetchTo(base + "/" + name + ".sha256", tmp + ".sha256");
    const want = fs.readFileSync(tmp + ".sha256", "utf8").trim().split(/\s+/)[0];
    const got = sha256(archive);
    if (!want || want !== got) {
      throw new Error("checksum mismatch for " + name + ": expected " + (want || "<none>") + ", got " + got);
    }
    fs.mkdirSync(unpacked);
    unpack(archive, unpacked);
    const prog = path.join(unpacked, "sigil", path.basename(bin));
    if (!fs.existsSync(prog)) throw new Error(name + " does not hold sigil/" + path.basename(bin));
    // another launcher may have unpacked it meanwhile: keep the first
    if (!fs.existsSync(bin)) fs.renameSync(path.join(unpacked, "sigil"), path.dirname(bin));
  } catch (e) {
    die(e.message);
  }
  clean();
  process.removeListener("exit", clean);
  for (const sig of signals) process.removeListener(sig, onSignal);
  return bin;
}

// A download-<pid>.* that a launcher killed outright (SIGKILL, a crash) left
// behind: its process is gone, so nothing will finish it.
function removeStale(dir) {
  let names = [];
  try { names = fs.readdirSync(dir); } catch (_) { return; }
  for (const n of names) {
    const m = /^download-(\d+)\./.exec(n);
    if (!m || Number(m[1]) === process.pid) continue;
    let alive = true;
    try { process.kill(Number(m[1]), 0); } catch (e) { alive = e.code === "EPERM"; }
    if (!alive) rmrf(path.join(dir, n));
  }
}

resolveBinary().then((bin) => {
  const r = spawnSync(bin, process.argv.slice(2), { stdio: "inherit" });
  if (r.error) die("could not run " + bin + ": " + r.error.message);
  if (r.signal) process.kill(process.pid, r.signal);
  process.exit(r.status === null ? 1 : r.status);
});
