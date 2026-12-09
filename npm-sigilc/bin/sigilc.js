#!/usr/bin/env node
// sigilc — the npm entry point (`npm i -g @sigilagent/sigilc`, or `npx @sigilagent/sigilc`).
//
// sigilc is one native binary, not a Node program. This launcher finds the binary
// for this machine and runs it with your arguments. The first time, it downloads
// the binary from the GitHub release with this package's version, checks it
// against the release's SHA-256, and keeps it in ~/.cache/sigilc/<version>/.
// After that it only execs the cached file.
//
// The binary itself makes no model call and opens no connection. This download is
// the only network access, and you can avoid it:
//   SIGILC_BINARY          run this file instead (a binary you downloaded yourself)
//   SIGILC_DOWNLOAD_BASE   fetch <base>/sigilc-<os>-<arch> and .sha256 from a mirror
//   SIGILC_CACHE           where to keep the binary (default ~/.cache/sigilc)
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
const REPO = process.env.SIGILC_REPO || "sigilagent/sigil";

function die(msg) {
  process.stderr.write("sigilc: " + msg + "\n");
  process.exit(1);
}

function asset() {
  const p = process.platform;
  const a = process.arch;
  const container = 'docker run --rm -v "$PWD:/work" ghcr.io/sigilagent/sigilc check agent.agir';
  if (p === "linux" && a === "x64") return "sigilc-linux-x86_64";
  if (p === "linux" && a === "arm64") return "sigilc-linux-aarch64";
  if (p === "darwin" && a === "arm64") return "sigilc-macos-aarch64";
  die("no sigilc binary for " + p + "-" + a + ". Use the container image instead:\n  " + container);
}

function sha256(file) {
  return crypto.createHash("sha256").update(fs.readFileSync(file)).digest("hex");
}

// curl when it is there (it honours HTTPS_PROXY and the system trust store, which
// is what a corporate network needs); Node's https otherwise.
function fetchTo(url, dest) {
  const curl = spawnSync("curl", ["-fsSL", "--retry", "3", "-o", dest, url], { stdio: ["ignore", "ignore", "inherit"] });
  if (!curl.error) {
    if (curl.status !== 0) die("could not download " + url);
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
  if (process.env.SIGILC_BINARY) {
    if (!fs.existsSync(process.env.SIGILC_BINARY)) die("SIGILC_BINARY is not a file: " + process.env.SIGILC_BINARY);
    return process.env.SIGILC_BINARY;
  }
  const version = pkg.version;
  if (version === "0.0.0") {
    die("this is an unreleased checkout of the launcher; set SIGILC_BINARY to a sigilc binary (tools/build-lean.sh builds one)");
  }
  const name = asset();
  const dir = path.join(process.env.SIGILC_CACHE || path.join(os.homedir(), ".cache", "sigilc"), version);
  const bin = path.join(dir, "sigilc");
  if (fs.existsSync(bin)) return bin;

  const base = process.env.SIGILC_DOWNLOAD_BASE || "https://github.com/" + REPO + "/releases/download/v" + version;
  fs.mkdirSync(dir, { recursive: true });
  const tmp = path.join(dir, "sigilc.download-" + process.pid);
  process.stderr.write("sigilc: downloading " + name + " " + version + " (once)...\n");
  try {
    await fetchTo(base + "/" + name, tmp);
    await fetchTo(base + "/" + name + ".sha256", tmp + ".sha256");
    const want = fs.readFileSync(tmp + ".sha256", "utf8").trim().split(/\s+/)[0];
    const got = sha256(tmp);
    if (!want || want !== got) {
      throw new Error("checksum mismatch for " + name + ": expected " + (want || "<none>") + ", got " + got);
    }
    fs.chmodSync(tmp, 0o755);
    fs.renameSync(tmp, bin);
  } catch (e) {
    for (const f of [tmp, tmp + ".sha256"]) { try { fs.unlinkSync(f); } catch (_) { /* not there */ } }
    die(e.message);
  }
  try { fs.unlinkSync(tmp + ".sha256"); } catch (_) { /* not there */ }
  return bin;
}

resolveBinary().then((bin) => {
  const r = spawnSync(bin, process.argv.slice(2), { stdio: "inherit" });
  if (r.error) die("could not run " + bin + ": " + r.error.message);
  if (r.signal) process.kill(process.pid, r.signal);
  process.exit(r.status === null ? 1 : r.status);
});
