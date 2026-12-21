# install.ps1 - install sigil, the Sigil compiler, on Windows.
#
#   irm https://github.com/sigilagent/sigil/releases/latest/download/install.ps1 | iex
#   $env:SIGIL_AGENT = '1'; irm https://github.com/sigilagent/sigil/releases/latest/download/install.ps1 | iex
#
# The second form installs the Sigil agent (`sigil-agent`) as well: after the
# compiler, this script hands over to the newest agent release's own installer. It
# does that without being asked when an agent is already installed (the agent's
# installer keeps its config in %LOCALAPPDATA%\Sigil), because until the compiler
# took this installer's place, re-running it updated the agent.
# SIGIL_COMPILER_ONLY=1 never hands over.
#
# sigil checks an AG-IR and lowers it to Jac, Google ADK, the OpenAI Agents SDK
# or Microsoft Agent Framework. It makes no model call and opens no connection. This
# script is the only part that touches the network: it downloads one archive,
# sigil-windows-x86_64.zip, from the GitHub release, checks it against the
# release's SHA-256, unpacks it into %LOCALAPPDATA%\Programs\sigil and adds that
# folder to your user PATH. No administrator, no other changes.
#
# Environment:
#   SIGIL_COMPILER_VERSION     release tag to install (v0.8.0). Default: the release this
#                      script shipped with, or the latest when run from a checkout.
#   SIGIL_COMPILER_HOME        where to unpack it (default %LOCALAPPDATA%\Programs\sigil)
#   SIGIL_COMPILER_FROM        install this local archive instead of downloading (a mirror,
#                      an air-gapped machine, CI); SIGIL_COMPILER_FROM_SHA256 checks it if set
#   SIGIL_COMPILER_REPO        owner/repo to download from (default sigilagent/sigil)
#   SIGIL_COMPILER_NO_PATH     set to leave PATH alone
#   SIGIL_AGENT=1              install the agent too
#   SIGIL_COMPILER_ONLY=1      the compiler alone, even where an agent is installed
#   SIGIL_REF                  with the agent: the ref its installer installs (agent-v0.8.0);
#                      default the newest agent release

# One script block: run through iex, the script's variables and its Stop preference
# would otherwise stay behind in your session.
& {
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

# Self-pinning releases: the release workflow rewrites DefaultTag to the tag, so
# the installer attached to a release installs that release's build.
$DefaultTag = "latest"
$Tag = if ($env:SIGIL_COMPILER_VERSION) { $env:SIGIL_COMPILER_VERSION } else { $DefaultTag }
if ($Tag -match '^\d') { $Tag = "v$Tag" }   # 0.8.0 is the tag v0.8.0
$Repo = if ($env:SIGIL_COMPILER_REPO) { $env:SIGIL_COMPILER_REPO } else { "sigilagent/sigil" }
$AppHome = if ($env:SIGIL_COMPILER_HOME) { $env:SIGIL_COMPILER_HOME } else { Join-Path $env:LOCALAPPDATA "Programs\sigil" }
$Asset = "sigil-windows-x86_64.zip"

# A throw, not exit: run through iex, exit would close the terminal it runs in.
function Fail($msg) { throw "sigil install: $msg" }

if (-not [Environment]::Is64BitOperatingSystem) { Fail "no sigil build for 32-bit Windows" }
$machine = $env:PROCESSOR_ARCHITECTURE
if ($env:PROCESSOR_ARCHITEW6432) { $machine = $env:PROCESSOR_ARCHITEW6432 }
if ($machine -ne "AMD64") { Write-Host "note: this is $machine; the x86_64 build runs under emulation" }

# curl.exe ships with Windows 10 and 11 and is much faster than Invoke-WebRequest
# on Windows PowerShell 5.1; it is used when it is there.
function Fetch($url, $dest) {
  $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
  if ($curl) {
    & $curl.Source -fsSL --retry 3 -o $dest $url
    if ($LASTEXITCODE -ne 0) { Fail "could not download $url" }
  } else {
    try { Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $dest } catch { Fail "could not download ${url}: $_" }
  }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("sigil-install-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force $tmp | Out-Null
try {
  $zip = Join-Path $tmp $Asset
  if ($env:SIGIL_COMPILER_FROM) {
    if (-not (Test-Path -PathType Leaf $env:SIGIL_COMPILER_FROM)) { Fail "SIGIL_COMPILER_FROM is not a file: $env:SIGIL_COMPILER_FROM" }
    Copy-Item $env:SIGIL_COMPILER_FROM $zip
    if ($env:SIGIL_COMPILER_FROM_SHA256) {
      $got = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
      if ($got -ne $env:SIGIL_COMPILER_FROM_SHA256.ToLower()) { Fail "checksum mismatch for ${env:SIGIL_COMPILER_FROM}: expected $env:SIGIL_COMPILER_FROM_SHA256, got $got" }
    }
    Write-Host "installing sigil from $env:SIGIL_COMPILER_FROM"
  } else {
    if ($Tag -eq "latest") { $base = "https://github.com/$Repo/releases/latest/download" }
    else { $base = "https://github.com/$Repo/releases/download/$Tag" }
    Write-Host "downloading $Asset ($Tag) from github.com/$Repo"
    Fetch "$base/$Asset" $zip
    Fetch "$base/$Asset.sha256" "$zip.sha256"
    $want = ((Get-Content "$zip.sha256" -Raw).Trim() -split '\s+')[0].ToLower()
    $got = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
    if (-not $want -or $got -ne $want) { Fail "checksum mismatch for ${Asset}: expected $want, got $got" }
    Write-Host "checksum ok: $got"
  }

  # The archive holds one folder, sigil\: the launcher sigil.exe and, in @app\,
  # the compiler with the Python it runs on. It runs from wherever it is unpacked.
  $unpacked = Join-Path $tmp "unpacked"
  Expand-Archive -Path $zip -DestinationPath $unpacked
  $exe = Join-Path $unpacked "sigil\sigil.exe"
  if (-not (Test-Path $exe)) { Fail "$Asset does not hold sigil\sigil.exe" }
  $ver = & $exe version
  if ($LASTEXITCODE -ne 0) { Fail "sigil was unpacked but does not run on this machine" }

  New-Item -ItemType Directory -Force $AppHome | Out-Null
  $app = Join-Path $AppHome "app"
  if (Test-Path $app) { Remove-Item -Recurse -Force $app }
  Move-Item (Join-Path $unpacked "sigil") $app
  Write-Host "installed $ver -> $app\sigil.exe"

  if (-not $env:SIGIL_COMPILER_NO_PATH) {
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    # @(...): one entry would otherwise be a string, and + would glue the two together
    $parts = @()
    if ($userPath) { $parts = @($userPath -split ';' | Where-Object { $_ }) }
    if ($parts -notcontains $app) {
      [Environment]::SetEnvironmentVariable("Path", ((@($parts) + @($app)) -join ';'), "User")
      Write-Host "added $app to your user PATH; open a new terminal to use it"
    }
    if (($env:Path -split ';') -notcontains $app) { $env:Path = "$env:Path;$app" }
  }
  # The agent, on its own release line (agent-v* tags): its installer, from the
  # newest agent release (main's before there is one). It skips the compiler, which
  # is installed above.
  $wantAgent = ($env:SIGIL_AGENT -eq '1') -or (Test-Path (Join-Path $env:LOCALAPPDATA 'Sigil\config.json'))
  if ($env:SIGIL_COMPILER_ONLY -eq '1') { $wantAgent = $false }
  if ($wantAgent) {
    if ($env:SIGIL_REF) {
      $atag = $env:SIGIL_REF
      $url = "https://raw.githubusercontent.com/$Repo/$atag/agent/install.ps1"
    } else {
      try { $rels = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases?per_page=100" }
      catch { Fail "could not ask GitHub for the newest agent release ($($_.Exception.Message)). Try again later, or name one: `$env:SIGIL_REF = 'agent-vX.Y.Z'" }
      # Piped from a variable, so Windows PowerShell 5.1 passes the releases one by
      # one (piped straight from Invoke-RestMethod, the whole list is one object).
      # The newest by version, never a draft or a prerelease: the API lists by date.
      $atag = ($rels |
        Where-Object { ($_.tag_name -match '^agent-v\d+\.\d+\.\d+') -and (-not $_.draft) -and (-not $_.prerelease) } |
        Sort-Object { [version](($_.tag_name -replace '^agent-v', '') -replace '[-+].*$', '') } -Descending |
        Select-Object -First 1).tag_name
      $url = if ($atag) { "https://github.com/$Repo/releases/download/$atag/install.ps1" } else { "https://raw.githubusercontent.com/$Repo/main/agent/install.ps1" }
    }
    Write-Host ""
    Write-Host "the Sigil agent: handing over to its installer ($(if ($atag) { $atag } else { 'main' }))"
    $env:SIGIL_COMPILER_INSTALLED = '1'
    try { Invoke-Expression (Invoke-RestMethod $url) }
    finally { Remove-Item Env:SIGIL_COMPILER_INSTALLED -ErrorAction SilentlyContinue }
    return
  }
  Write-Host ""
  Write-Host "next:"
  Write-Host "  sigil skill -o SKILL.md      # hand this file to your coding agent"
  Write-Host "  sigil check agent.agir"
  Write-Host "  sigil lower agent.agir --target adk -o out/"
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
}
