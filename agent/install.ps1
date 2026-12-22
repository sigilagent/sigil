# The Sigil agent's installer for Windows - https://sigilagent.com
#
#   irm https://github.com/sigilagent/sigil/releases/download/agent-vX.Y.Z/install.ps1 | iex
#
# or through the compiler's installer, which installs sigil.exe and then hands over
# to the newest agent release's copy of this script:
#
#   $env:SIGIL_AGENT = '1'; irm https://github.com/sigilagent/sigil/releases/latest/download/install.ps1 | iex
#
# Sigil runs on jac, and jac ships no Windows build yet, so on Windows Sigil runs on
# Linux underneath. Two pathways; this script picks one and sets it up:
#
#   docker  Sigil in a container (docker/Dockerfile), on Docker Desktop. Picked when
#           Docker is running. The container is the service: it restarts with
#           Docker, holds the scheduler and the Observatory, and the code your
#           agent runs stays inside it. Your user folder is mounted at /host.
#   wsl     Sigil inside a WSL2 distro, installed by the same install.sh macOS and
#           Linux use. Picked when Docker is not running and a distro exists.
#
# Either way you get a `sigil-agent` command on your Windows PATH that forwards to it,
# translating the folder you are in and any paths you pass, and the Observatory
# at http://localhost:8199.
#
# Nothing here needs Administrator. Re-running is safe: it updates the install.
#
# Env knobs:
#   SIGIL_MODE        docker | wsl            (default: docker if running, else wsl)
#   SIGIL_REF         branch / tag to install (default: main in the repo copy; a
#                     release asset is rewritten to pin its own tag)
#   SIGIL_IMAGE       docker: the image to run (default: ghcr.io/sigilagent/sigil-agent:<tag>,
#                     built from source when it cannot be pulled)
#   SIGIL_WORKSPACE   docker: the folder mounted at /host  (default: your user folder)
#   SIGIL_WSL_DISTRO  wsl: the distro                      (default: the WSL default)
#   SIGIL_BIN_DIR     where `sigil-agent.cmd` goes  (default: %LOCALAPPDATA%\Sigil\bin)
#   SIGIL_WIZARD=0    skip `sigil-agent setup` at the end
#   SIGIL_AUTOSTART=1|0  wsl: start Sigil when you log in to Windows (asks otherwise)
#   SIGIL_COMPILER_VERSION  the compiler, `sigil`, to install (v0.8.0; default: the
#                     one this release runs, the newest in the repo copy)
#   SIGIL_NO_COMPILER=1  skip installing the compiler, `sigil`, on Windows

& {
# Continue, not Stop: Windows PowerShell 5.1 turns a native command's stderr into a
# terminating error under Stop, so `docker version 2>$null` would throw instead of
# failing quietly. Native calls are checked through $LASTEXITCODE; cmdlets that
# must not fail say -ErrorAction Stop.
$ErrorActionPreference = 'Continue'
$Repo = 'sigilagent/sigil'
# Self-pinning releases, as install.sh: the release workflow rewrites this line to
# the tag in the copy it attaches to a GitHub Release.
$DefaultRef = 'main'
$Ref = if ($env:SIGIL_REF) { $env:SIGIL_REF } else { $DefaultRef }
# The compiler this agent runs, as install.sh: the release workflow rewrites this line
# to its tag in the copy it attaches to a release; the repo copy installs the newest.
$DefaultCompiler = ''
$Compiler = if ($env:SIGIL_COMPILER_VERSION) { $env:SIGIL_COMPILER_VERSION } else { $DefaultCompiler }
if ($Compiler -eq 'latest') { $Compiler = '' }
if ($Compiler -match '^\d') { $Compiler = "v$Compiler" }

function Info($m) { Write-Host ":: $m" -ForegroundColor Magenta }
function Warn($m) { Write-Host "!! $m" -ForegroundColor Yellow }
function Die($m)  { throw "xx $m" }
function Have($c) { [bool](Get-Command $c -ErrorAction SilentlyContinue) }
function Interactive { [Environment]::UserInteractive -and -not [Console]::IsInputRedirected }
function Ask($q, $default) {
  $hint = if ($default -eq 'Y') { '[Y/n]' } else { '[y/N]' }
  $a = Read-Host "?? $q $hint"
  if (-not $a) { $a = $default }
  return $a -match '^[Yy]'
}

Write-Host "`n  * Sigil agent installer (Windows)`n" -ForegroundColor Magenta

$Home_ = $env:USERPROFILE
$State = Join-Path $env:LOCALAPPDATA 'Sigil'
$BinDir = if ($env:SIGIL_BIN_DIR) { $env:SIGIL_BIN_DIR } else { Join-Path $State 'bin' }
New-Item -ItemType Directory -Force -Path $State, $BinDir | Out-Null

# wsl.exe writes UTF-16 unless told otherwise; this makes its output readable here.
$env:WSL_UTF8 = '1'
function Wsl-Out { (& wsl.exe @args 2>$null | Out-String) -replace "`0", '' }

function Docker-Running {
  if (-not (Have docker)) { return $false }
  & docker version --format '{{.Server.Version}}' *> $null
  return $LASTEXITCODE -eq 0
}
function Wsl-Distros {
  if (-not (Have wsl.exe)) { return @() }
  return @((Wsl-Out -l -q) -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

# ---- pick a pathway ----------------------------------------------------------
$Mode = $env:SIGIL_MODE
if (-not $Mode) {
  if (Docker-Running) { $Mode = 'docker' }
  elseif ((Wsl-Distros).Count -gt 0) { $Mode = 'wsl' }
  else {
    Write-Host @"
Sigil needs Linux underneath on Windows, and neither route is ready yet:

  WSL2    open PowerShell as Administrator, run:   wsl --install -d Ubuntu
          restart, finish Ubuntu's first-run setup, then re-run this installer.
  Docker  install Docker Desktop (https://www.docker.com/products/docker-desktop/),
          start it, then re-run this installer.

Details: https://github.com/$Repo/blob/main/docs/reference/windows.md
"@
    return
  }
}
if ($Mode -notin @('docker', 'wsl')) { Die "SIGIL_MODE must be docker or wsl, not '$Mode'." }
Info "Pathway: $Mode"

$Cfg = [ordered]@{ mode = $Mode; ref = $Ref }

if ($Mode -eq 'docker') {
  # ---- docker ----------------------------------------------------------------
  if (-not (Docker-Running)) { Die 'Docker is not running. Start Docker Desktop and re-run.' }
  # A release is tagged agent-vX.Y.Z (vX.Y.Z before the compiler took that line);
  # its image is tagged X.Y.Z.
  $Tag = if ($Ref -match '^(agent-)?v(\d.*)$') { $Matches[2] } else { 'latest' }
  $Image = if ($env:SIGIL_IMAGE) { $env:SIGIL_IMAGE } else { "ghcr.io/sigilagent/sigil-agent:$Tag" }
  Info "Pulling $Image"
  & docker pull $Image
  if ($LASTEXITCODE -ne 0) {
    # No published image (a branch, or a release from before images were
    # published): build this ref from source. The image must run the jac the tree
    # pins, so read the pin first.
    Warn "could not pull $Image - building Sigil ($Ref) from source instead (several minutes)."
    # The build context is the one docker/build.sh stages: the agent's files (agent/
    # in the repository) with the repository's docs/, examples/, licence and README
    # beside them. A tree from before the split is the agent itself.
    $src = Join-Path $env:TEMP "sigil-src-$PID"
    Remove-Item -Recurse -Force $src -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $src | Out-Null
    $tgz = Join-Path $src 'src.tar.gz'
    & curl.exe -fsSL -o $tgz "https://github.com/$Repo/archive/$Ref.tar.gz"
    if ($LASTEXITCODE -ne 0) { Die "could not download the Sigil source for '$Ref'." }
    & tar.exe -xzf $tgz -C $src
    if ($LASTEXITCODE -ne 0) { Die 'could not unpack the Sigil source.' }
    $top = (Get-ChildItem -Directory $src | Select-Object -First 1).FullName
    $ctx = Join-Path $src 'context'
    if (Test-Path (Join-Path $top 'agent')) {
      Copy-Item -Recurse (Join-Path $top 'agent') $ctx
      foreach ($x in 'docs', 'examples', 'LICENSE', 'README.md') {
        if (Test-Path (Join-Path $top $x)) { Copy-Item -Recurse (Join-Path $top $x) $ctx }
      }
    } else { Copy-Item -Recurse $top $ctx }
    # The image must run the jac the tree pins, so read the pin first.
    $toml = Get-Content -Raw (Join-Path $ctx 'jac.toml')
    if ($toml -notmatch '(?m)^jac-version\s*=\s*"=*([0-9][0-9.]*)"') { Die "no jac-version pin in jac.toml at '$Ref'." }
    $Image = 'sigil-agent:local'
    & docker build -t $Image --build-arg "JAC_VERSION=$($Matches[1])" -f (Join-Path $ctx 'docker\Dockerfile') $ctx
    $built = $LASTEXITCODE
    Remove-Item -Recurse -Force $src -ErrorAction SilentlyContinue
    if ($built -ne 0) { Die 'the image build failed (output above).' }
  }

  $Workspace = if ($env:SIGIL_WORKSPACE) { $env:SIGIL_WORKSPACE } else { $Home_ }
  $Workspace = (Resolve-Path $Workspace -ErrorAction Stop).ProviderPath.TrimEnd('\')

  # Replace the container, keep the volumes: that is an update. The graph lives in
  # sigil-graph, compiled skills in sigil-skills, and the config, secrets and logs
  # in sigil-state.
  & docker container inspect sigil *> $null
  if ($LASTEXITCODE -eq 0) {
    Info 'Replacing the existing Sigil container (your graph and settings stay in their volumes)...'
    & docker rm -f sigil | Out-Null
  }
  # 8199 the Observatory, 1455 browser sign-ins (ChatGPT, OpenRouter): loopback
  # only, so nothing on your network reaches them. host.docker.internal is how
  # the container reaches an Ollama running on Windows.
  $run = @('run', '-d', '--name', 'sigil', '--init', '--restart', 'unless-stopped',
           '-p', '127.0.0.1:8199:8199', '-p', '127.0.0.1:1455:1455',
           '--add-host', 'host.docker.internal:host-gateway',
           '-e', "OLLAMA_HOST=$(if ($env:OLLAMA_HOST) { $env:OLLAMA_HOST } else { 'http://host.docker.internal:11434' })",
           '-v', 'sigil-state:/home/jac/.sigil', '-v', 'sigil-graph:/opt/jac/state/pg',
           '-v', 'sigil-skills:/opt/sigil/app/src/crystallized',
           '-v', "${Workspace}:/host", $Image)
  Info 'Starting Sigil...'
  & docker @run | Out-Null
  if ($LASTEXITCODE -ne 0) { Die 'docker run failed (output above).' }
  $Cfg.container = 'sigil'
  $Cfg.workspace = $Workspace
  $Cfg.image = $Image
} else {
  # ---- wsl -------------------------------------------------------------------
  $distros = Wsl-Distros
  if ($distros.Count -eq 0) { Die 'no WSL distro found. Run `wsl --install -d Ubuntu` (as Administrator), restart, and re-run.' }
  # The distro, named explicitly from here on so the installer and the shim agree:
  # SIGIL_WSL_DISTRO, else the one `wsl -l -v` stars as default, else the first.
  $verbose = Wsl-Out -l -v
  $name = $env:SIGIL_WSL_DISTRO
  if (-not $name) { $name = ($verbose -split "`r?`n" | Where-Object { $_ -match '^\s*\*' } | Select-Object -First 1) -replace '^\s*\*\s*', '' -replace '\s+.*$', '' }
  if (-not $name) { $name = $distros[0] }
  $d = @('-d', $name)
  # WSL1 cannot run jac's embedded Postgres reliably; say so instead of failing later.
  if ($verbose -match "(?m)^\s*\*?\s*$([regex]::Escape($name))\s+\S+\s+1\s*$") {
    Die "$name is a WSL1 distro. Convert it: wsl --set-version $name 2"
  }
  Info "Installing Sigil inside WSL ($name) with the regular installer..."
  # install.sh is agent/install.sh in the repository (a release attaches its own).
  $url = "https://raw.githubusercontent.com/$Repo/$Ref/agent/install.sh"
  if ($Ref -match '^(agent-)?v\d') { $url = "https://github.com/$Repo/releases/download/$Ref/install.sh" }
  # Start-at-login is a Windows scheduled task below, not systemd: WSL stops an idle
  # distro, and a task holding `wsl.exe` open is what keeps it up.
  # The compiler this release runs goes along: WSL does not see this environment.
  $wslEnv = @("SIGIL_REF=$Ref", 'SIGIL_AUTOSTART=0', "SIGIL_WIZARD=$(if ($env:SIGIL_WIZARD) { $env:SIGIL_WIZARD } else { '1' })")
  if ($Compiler) { $wslEnv += "SIGIL_COMPILER_VERSION=$Compiler" }
  & wsl.exe @d --exec env @wslEnv bash -c "curl -fsSL '$url' | bash"
  if ($LASTEXITCODE -ne 0) { Die 'the install inside WSL failed (output above).' }
  # No double quotes in arguments to native commands: Windows PowerShell 5.1 passes
  # them unescaped, and WSL would receive a different command.
  $linuxHome = (Wsl-Out @d --exec sh -c 'echo $HOME').Trim()
  if (-not $linuxHome) { Die 'could not read your home folder inside WSL.' }
  $Cfg.distro = $name
  $Cfg.sigil = "$linuxHome/.local/bin/sigil-agent"

  $auto = $env:SIGIL_AUTOSTART
  # A login task from an earlier install starts the agent by its old path
  # (~/.local/bin/sigil, the compiler's command now): keep the task, on the new one.
  if (-not $auto -and (Get-ScheduledTask -TaskName 'Sigil' -ErrorAction SilentlyContinue)) { $auto = '1' }
  if (-not $auto -and (Interactive)) { $auto = if (Ask 'Start Sigil when you log in to Windows?' 'Y') { '1' } else { '0' } }
  if ($auto -eq '1') {
    # The daemon in the foreground, as the macOS/Linux login service runs it, with
    # the variable that service sets to bring the Observatory up too.
    $wslArgs = "-d $name --exec env SIGIL_SERVICE_SERVE=1 $($Cfg.sigil) daemon run 30"
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
      -Argument "-NoProfile -WindowStyle Hidden -Command `"wsl.exe $wslArgs`""
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
    try {
      Register-ScheduledTask -TaskName 'Sigil' -Action $action -Trigger $trigger -Settings $settings -Force -ErrorAction Stop | Out-Null
      Start-ScheduledTask -TaskName 'Sigil' -ErrorAction Stop
      Info 'Sigil starts when you log in (scheduled task "Sigil"). Undo: Unregister-ScheduledTask Sigil'
    } catch {
      Warn "could not add the login task: $($_.Exception.Message)"
      Warn '  start it by hand instead: sigil-agent daemon start'
    }
  }
}

# ---- the `sigil-agent` command -----------------------------------------------
($Cfg | ConvertTo-Json) | Set-Content -Encoding UTF8 (Join-Path $State 'config.json')

# Until the compiler took the name, the agent's command was `sigil`: an earlier
# install wrote sigil.cmd and sigil-shim.ps1 here. This folder is the agent's own,
# so they go; the compiler's `sigil` is installed elsewhere.
Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $BinDir 'sigil.cmd'), (Join-Path $BinDir 'sigil-shim.ps1')

# A .cmd, not a .ps1 on PATH: Windows' default execution policy blocks scripts, and
# PowerShell would pick a sigil-agent.ps1 over sigil-agent.cmd. The .cmd hands off
# to the shim with the policy bypassed for that one process.
Set-Content -Encoding ASCII (Join-Path $BinDir 'sigil-agent.cmd') @"
@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0sigil-agent-shim.ps1" %*
exit /b %ERRORLEVEL%
"@

Set-Content -Encoding UTF8 (Join-Path $BinDir 'sigil-agent-shim.ps1') @'
# sigil-agent-shim.ps1: forwards `sigil-agent` from Windows to the agent in Docker or WSL.
# Written by install.ps1, which records the pathway in %LOCALAPPDATA%\Sigil\config.json.
# Continue, not Stop: under Stop, Windows PowerShell 5.1 makes docker's stderr fatal.
$cfgPath = Join-Path $env:LOCALAPPDATA 'Sigil\config.json'
if (-not (Test-Path $cfgPath)) { [Console]::Error.WriteLine("sigil-agent: not installed - run the installer again."); exit 1 }
$cfg = Get-Content -Raw $cfgPath | ConvertFrom-Json
$cwd = (Get-Location).ProviderPath

# `sigil-agent update` re-runs this installer: inside Docker, install.sh would update a
# container that is about to be replaced; in WSL it would skip the Windows side.
if ($args.Count -gt 0 -and $args[0] -eq 'update') {
  $u = 'https://github.com/sigilagent/sigil/releases/latest/download/install.ps1'
  # Until the compiler's first release, the latest release is the agent's last one
  # from before the split, and its installer would put that agent back: main's then.
  & curl.exe -fsIL -o NUL 'https://github.com/sigilagent/sigil/releases/latest/download/sigil-windows-x86_64.zip' 2>$null
  if ($LASTEXITCODE -ne 0) { $u = 'https://raw.githubusercontent.com/sigilagent/sigil/main/agent/install.ps1' }
  if ($env:SIGIL_INSTALL_PS1_URL) { $u = $env:SIGIL_INSTALL_PS1_URL }
  # The compiler's installer: it updates sigil.exe, then hands over to the newest agent release's.
  $env:SIGIL_AGENT = '1'
  Invoke-Expression (Invoke-RestMethod $u); exit 0
}

# Windows paths -> Linux paths, for the folder you are in and for any argument that
# names an existing file or folder (`sigil-agent compile .\SKILL.md`, `C:\data\a.csv`).
function Map-Path([string]$p) {
  $full = [IO.Path]::GetFullPath((Join-Path $cwd $p))
  if ($cfg.mode -eq 'docker') {
    $ws = [string]$cfg.workspace
    if ($full -ieq $ws) { return '/host' }
    if ($full.StartsWith($ws + '\', [StringComparison]::OrdinalIgnoreCase)) {
      return '/host/' + $full.Substring($ws.Length + 1).Replace('\', '/')
    }
    return $null
  }
  if ($full -match '^([A-Za-z]):\\?(.*)$') { return '/mnt/' + $Matches[1].ToLower() + '/' + $Matches[2].Replace('\', '/') }
  return $null
}
$fwd = @(foreach ($a in $args) {
  $s = [string]$a
  if ($s -match '[\\/]' -and $s -notmatch '^[a-z]+://' -and (Test-Path -LiteralPath $s)) {
    $m = Map-Path $s
    if ($m) { $m } else { $s }
  } else { $s }
})

if ($cfg.mode -eq 'docker') {
  $state = (& docker container inspect -f '{{.State.Running}}' $cfg.container 2>$null)
  if ($LASTEXITCODE -ne 0) {
    [Console]::Error.WriteLine("sigil-agent: Docker is not running, or the '$($cfg.container)' container is gone. Start Docker Desktop; if that is not it, re-run the installer.")
    exit 1
  }
  if ($state -ne 'true') { & docker start $cfg.container | Out-Null }
  $inside = Map-Path '.'
  if (-not $inside) {
    [Console]::Error.WriteLine("sigil-agent: $cwd is outside $($cfg.workspace), the folder Sigil's container can see; running from there instead.")
    $inside = '/host'
  }
  $flags = @('exec', '-i', '-w', $inside, '-e', "SIGIL_PWD=$inside")
  # -t only on a real terminal: a pipe (Claude Code's MCP stdio, a script) must
  # stay a plain stream, and docker refuses -t without a TTY.
  if (-not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected) { $flags += '-t' }
  & docker @flags $cfg.container sigil-agent @fwd
  exit $LASTEXITCODE
}

# A config written before the rename names the old launcher; the new one is beside it.
$launcher = ([string]$cfg.sigil) -replace '/sigil$', '/sigil-agent'
& wsl.exe -d $cfg.distro --cd $cwd --exec $launcher @fwd
exit $LASTEXITCODE
'@

# PATH: the user's, persistently, and this session's, now.
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (-not (($userPath -split ';') -contains $BinDir)) {
  [Environment]::SetEnvironmentVariable('Path', ($(if ($userPath) { "$userPath;" } else { '' }) + $BinDir), 'User')
  Info "Added $BinDir to your PATH (new terminals pick it up)."
}
if (-not (($env:Path -split ';') -contains $BinDir)) { $env:Path = "$env:Path;$BinDir" }

# ---- the compiler ------------------------------------------------------------
# The agent lowers through the compiler, `sigil`, a program of its own on its own
# release line. Underneath, the agent has one already (the image carries it, and
# install.sh puts one in WSL); `sigil` is a native Windows program as well, so it
# goes on this PATH too, through its own installer: the one this release runs
# ($Compiler), unless it is installed already. The repo copy installs the newest,
# unless that installer is what handed over to this one (SIGIL_COMPILER_INSTALLED=1);
# a latest release with no Windows build is not the compiler's (the newest releases
# before the split were the agent's): skipped. SIGIL_NO_COMPILER=1 skips all of it.
function Install-Compiler($url, $tag) {
  $prevOnly = $env:SIGIL_COMPILER_ONLY; $env:SIGIL_COMPILER_ONLY = '1'
  $prevVer = $env:SIGIL_COMPILER_VERSION; if ($tag) { $env:SIGIL_COMPILER_VERSION = $tag }
  # A script block of its own, so its variables and its Stop preference stay in it.
  try { & ([scriptblock]::Create([string](Invoke-RestMethod $url))) }
  catch { Warn "the compiler did not install: $_" }
  finally { $env:SIGIL_COMPILER_ONLY = $prevOnly; $env:SIGIL_COMPILER_VERSION = $prevVer }
}
if ($env:SIGIL_NO_COMPILER -ne '1') {
  if ($Compiler) {
    $chome = if ($env:SIGIL_COMPILER_HOME) { $env:SIGIL_COMPILER_HOME } else { Join-Path $env:LOCALAPPDATA 'Programs\sigil' }
    $cexe = Join-Path $chome 'app\sigil.exe'
    $chave = ''
    if (Test-Path $cexe) { $chave = ((& $cexe version 2>$null) | Out-String).Trim() -replace '^sigil\s+', '' }
    if ("v$chave" -eq $Compiler) {
      if ($env:SIGIL_COMPILER_INSTALLED -ne '1') { Info "The compiler (sigil) is $Compiler already, the one this release runs." }
    } else {
      Info "Installing the compiler (sigil) this release runs, $Compiler..."
      Install-Compiler "https://github.com/$Repo/releases/download/$Compiler/install.ps1" $Compiler
    }
  } elseif ($env:SIGIL_COMPILER_INSTALLED -ne '1') {
    $cbase = "https://github.com/$Repo/releases/latest/download"
    & curl.exe -fsIL -o NUL "$cbase/sigil-windows-x86_64.zip" 2>$null
    if ($LASTEXITCODE -eq 0) {
      Info 'Installing the compiler (sigil), its newest release...'
      Install-Compiler "$cbase/install.ps1" ''
    } else {
      Info 'No compiler release yet; `sigil-agent update` installs it once there is one.'
    }
  }
}

# ---- first run ---------------------------------------------------------------
# WSL ran install.sh's own wizard already; the container has not met you yet.
if ($Mode -eq 'docker' -and $env:SIGIL_WIZARD -ne '0' -and (Interactive)) {
  & (Join-Path $BinDir 'sigil-agent.cmd') setup
  if ($LASTEXITCODE -ne 0) { Warn 'setup did not finish - run `sigil-agent setup` when you are ready.' }
}

Write-Host "`n  OK: Sigil agent installed ($Mode)`n" -ForegroundColor Green
Write-Host @"
    sigil-agent                        # chat with your agent
    sigil-agent compile .\SKILL.md     # compile a skill
    http://localhost:8199              # the Observatory (first start takes a minute or two)

  Docs: https://github.com/$Repo/blob/main/docs/reference/windows.md
"@
}
