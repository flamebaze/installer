<#
.SYNOPSIS
    Flamebaze standalone installer for Windows (x86_64).
.DESCRIPTION
    Installs Flamebaze services in standalone binary mode or Docker Compose mode,
    generates config.toml, and installs the unified `flamebaze` CLI wrapper.
#>
[CmdletBinding()]
param(
    [ValidateSet("binary", "docker", "")]
    [string]$Mode = "",
    [string]$Services = "auth,flamestore,storage,functions",
    [string]$Version = "latest",
    [string]$Prefix = (Join-Path $env:LOCALAPPDATA "flamebaze\bin"),
    [string]$ConfigDir = (Join-Path $env:LOCALAPPDATA "flamebaze\config"),
    [string]$DataDir = (Join-Path $env:LOCALAPPDATA "flamebaze\data"),
    [switch]$Yes,
    [switch]$Uninstall,
    [switch]$Purge
)

$ErrorActionPreference = "Stop"
$Repo = "flamebaze/flamebaze"
$InstallerRepo = "flamebaze/installer"

function Write-Info([string]$Msg) { Write-Host "[INFO] $Msg" -ForegroundColor Green }
function Write-Warn([string]$Msg) { Write-Host "[WARN] $Msg" -ForegroundColor Yellow }
function Write-Err([string]$Msg)  { Write-Host "[ERROR] $Msg" -ForegroundColor Red }

if ($env:PROCESSOR_ARCHITECTURE -ne "AMD64") {
    Write-Err "Unsupported Windows architecture: $env:PROCESSOR_ARCHITECTURE (only AMD64/x86_64 is supported)."
    exit 1
}

function Invoke-Uninstall {
    if ($Purge -and -not $Yes) {
        $confirm = Read-Host "Permanently delete Flamebaze config ($ConfigDir) and data ($DataDir)? [y/N]"
        if ($confirm -notin @("y", "Y", "yes", "YES")) {
            Write-Info "Purge cancelled."
            return
        }
    }

    if (Test-Path ".\flamebaze\docker-compose.yml") {
        Write-Info "Stopping Flamebaze Docker containers..."
        if ($Purge) {
            docker compose -f .\flamebaze\docker-compose.yml down -v
            Remove-Item -Recurse -Force .\flamebaze
        } else {
            docker compose -f .\flamebaze\docker-compose.yml down
        }
    }

    $bins = @("flamebaze-console.exe", "flamebaze-auth.exe", "flamebaze-flamestore.exe", "flamebaze-storage.exe", "flamebaze-functions.exe", "flamebaze.cmd", "flamebaze.ps1")
    foreach ($b in $bins) {
        $p = Join-Path $Prefix $b
        if (Test-Path $p) { Remove-Item -Force $p }
    }

    if ($Purge) {
        if (Test-Path $ConfigDir) { Remove-Item -Recurse -Force $ConfigDir }
        if (Test-Path $DataDir)   { Remove-Item -Recurse -Force $DataDir }
        Write-Info "Flamebaze uninstalled and all config/data removed."
    } else {
        Write-Info "Flamebaze binaries removed. Config ($ConfigDir) and data ($DataDir) preserved."
    }
}

if ($Uninstall) {
    Invoke-Uninstall
    exit 0
}

if (-not $Mode) {
    if ($Yes) {
        $Mode = "binary"
    } else {
        $choice = Read-Host "Select installation mode [1=binary, 2=docker] (default: 1)"
        $Mode = if ($choice -in @("2", "docker")) { "docker" } else { "binary" }
    }
}

New-Item -ItemType Directory -Force -Path $Prefix, $ConfigDir, $DataDir, (Join-Path $DataDir "logs") | Out-Null

$DockerDir = ""
if ($Mode -eq "docker") {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Write-Err "Docker is not installed. Please install Docker Desktop first."
        exit 1
    }
    $TargetDir = Join-Path (Get-Location) "flamebaze"
    New-Item -ItemType Directory -Force -Path $TargetDir | Out-Null
    $DockerDir = $TargetDir

    @"
COMPOSE_PROFILES=$Services
FLAMEBAZE_DATA_DIR=/var/lib/flamebaze
FLAMEBAZE_CONSOLE_PORT=4000
FLAMEBAZE_AUTH_PORT=9099
FLAMEBAZE_FLAMESTORE_PORT=8080
FLAMEBAZE_STORAGE_PORT=9199
FLAMEBAZE_FUNCTIONS_PORT=5001
"@ | Set-Content -Path (Join-Path $TargetDir ".env") -Encoding UTF8

    Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/$InstallerRepo/main/docker-compose.yml" -OutFile (Join-Path $TargetDir "docker-compose.yml")
    Push-Location $TargetDir
    try { docker compose up -d } finally { Pop-Location }
} else {
    $BaseUrl = "https://github.com/$Repo/releases"
    $DownloadUrl = if ($Version -eq "latest") { "$BaseUrl/latest/download" } else { "$BaseUrl/download/$Version" }

    $BinsToDownload = @("flamebaze-console")
    foreach ($svc in ($Services -split ",")) {
        switch ($svc.Trim()) {
            "auth"       { $BinsToDownload += "flamebaze-auth" }
            "flamestore" { $BinsToDownload += "flamebaze-flamestore" }
            "storage"    { $BinsToDownload += "flamebaze-storage" }
            "functions"  {
                $BinsToDownload += "flamebaze-functions"
                if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
                    Write-Warn "Functions service selected, but Node.js was not detected on PATH."
                }
            }
        }
    }

    $TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("flamebaze-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $TmpDir | Out-Null
    try {
        $SumsFile = Join-Path $TmpDir "SHA256SUMS"
        try {
            Invoke-WebRequest -UseBasicParsing -Uri "$DownloadUrl/SHA256SUMS" -OutFile $SumsFile
        } catch {
            Write-Warn "Could not fetch SHA256SUMS"
        }

        foreach ($bin in $BinsToDownload) {
            $Archive = "$bin-x86_64-windows.zip"
            $ArchivePath = Join-Path $TmpDir $Archive
            Write-Info "Downloading $Archive..."
            Invoke-WebRequest -UseBasicParsing -Uri "$DownloadUrl/$Archive" -OutFile $ArchivePath

            if (Test-Path $SumsFile) {
                $line = Select-String -Path $SumsFile -Pattern ([regex]::Escape($Archive)) | Select-Object -First 1
                if ($line) {
                    $expected = ($line.Line -split "\s+")[0].ToLowerInvariant()
                    $actual = (Get-FileHash -Path $ArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
                    if ($expected -ne $actual) {
                        throw "Checksum mismatch for $Archive"
                    }
                }
            }

            Expand-Archive -Path $ArchivePath -DestinationPath $TmpDir -Force
            Copy-Item -Path (Join-Path $TmpDir "$bin.exe") -Destination (Join-Path $Prefix "$bin.exe") -Force
            Write-Info "Installed $(Join-Path $Prefix "$bin.exe")"
        }
    } finally {
        Remove-Item -Recurse -Force $TmpDir -ErrorAction SilentlyContinue
    }

    $ConfigFile = Join-Path $ConfigDir "config.toml"
    if (-not (Test-Path $ConfigFile)) {
        $DataDirToml = $DataDir -replace "\\", "/"
        @"
[general]
data_dir = "$DataDirToml"
environment = "production"
log_level = "info"

[auth]
host = "0.0.0.0"
port = 9099
enabled = true

[flamestore]
host = "0.0.0.0"
port = 8080
enabled = true

[storage]
host = "0.0.0.0"
port = 9199
enabled = true

[functions]
host = "0.0.0.0"
port = 5001
enabled = true

[console]
host = "0.0.0.0"
port = 4000
admin_mode = "password"
secure_cookie = false
session_ttl_secs = 86400
"@ | Set-Content -Path $ConfigFile -Encoding UTF8
    }
}

# Save install metadata & CLI wrapper
@{
    INSTALL_MODE = $Mode
    PREFIX       = $Prefix
    CONFIG_DIR   = $ConfigDir
    DATA_DIR     = $DataDir
    DOCKER_DIR   = $DockerDir
    SERVICES     = $Services
} | ConvertTo-Json | Set-Content -Path (Join-Path $ConfigDir "install.json") -Encoding UTF8

$CliPs1 = Join-Path $Prefix "flamebaze.ps1"
@'
param([Parameter(Position=0)][string]$Command = "help", [Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$ErrorActionPreference = "Stop"
$CfgDir = if ($env:FLAMEBAZE_CONFIG_DIR) { $env:FLAMEBAZE_CONFIG_DIR } else { Join-Path $env:LOCALAPPDATA "flamebaze\config" }
$Meta = Get-Content (Join-Path $CfgDir "install.json") | ConvertFrom-Json
$Valid = @("console", "auth", "flamestore", "storage", "functions")

function Show-Help {
    Write-Host "Flamebaze Unified CLI (Windows)"
    Write-Host "Usage: flamebaze <start|stop|restart|status|logs|admin|uninstall|help> [args...]"
}

switch ($Command) {
    { $_ -in @("start", "stop", "restart", "status") } {
        $target = if ($Rest.Count -gt 0) { $Rest[0] } else { "all" }
        if ($Meta.INSTALL_MODE -eq "docker") {
            $cf = Join-Path $Meta.DOCKER_DIR "docker-compose.yml"
            if ($target -eq "all") {
                if ($Command -eq "status") { docker compose -f $cf ps } else { docker compose -f $cf $Command }
            } else {
                if ($target -notin $Valid) { throw "Unknown service: $target" }
                if ($Command -eq "status") { docker compose -f $cf ps $target } else { docker compose -f $cf $Command $target }
            }
        } else {
            $svcs = if ($target -eq "all") { @("console") + ($Meta.SERVICES -split ",") } else { @($target) }
            foreach ($s in $svcs) {
                $s = $s.Trim()
                if ($s -notin $Valid) { throw "Unknown service: $s" }
                $binName = "flamebaze-$s"
                $exe = Join-Path $Meta.PREFIX "$binName.exe"
                $cfg = Join-Path $Meta.CONFIG_DIR "config.toml"
                $log = Join-Path $Meta.DATA_DIR "logs\$binName.log"
                if ($Command -in @("stop", "restart")) {
                    Get-Process -Name $binName -ErrorAction SilentlyContinue | Stop-Process -Force
                }
                if ($Command -in @("start", "restart") -and (Test-Path $exe)) {
                    Start-Process -FilePath $exe -ArgumentList "--config", "`"$cfg`"" -RedirectStandardOutput $log -RedirectStandardError "$log.err" -WindowStyle Hidden
                }
                if ($Command -eq "status") {
                    $proc = Get-Process -Name $binName -ErrorAction SilentlyContinue
                    Write-Host ("{0,-15} {1}" -f $s, $(if ($proc) { "running (PID $($proc.Id))" } else { "stopped" }))
                }
            }
        }
    }
    "logs" {
        if ($Rest.Count -lt 1) { throw "Usage: flamebaze logs <service> [-f]" }
        $svc = $Rest[0]
        if ($Meta.INSTALL_MODE -eq "docker") {
            docker compose -f (Join-Path $Meta.DOCKER_DIR "docker-compose.yml") logs --tail 100 $svc
        } else {
            Get-Content -Path (Join-Path $Meta.DATA_DIR "logs\flamebaze-$svc.log") -Tail 100
        }
    }
    "admin" {
        if ($Meta.INSTALL_MODE -eq "docker") {
            docker compose -f (Join-Path $Meta.DOCKER_DIR "docker-compose.yml") exec console flamebaze-console admin @Rest
        } else {
            & (Join-Path $Meta.PREFIX "flamebaze-console.exe") --config (Join-Path $Meta.CONFIG_DIR "config.toml") admin @Rest
        }
    }
    "uninstall" {
        irm "https://raw.githubusercontent.com/flamebaze/installer/main/install.ps1" | iex
    }
    default { Show-Help }
}
'@ | Set-Content -Path $CliPs1 -Encoding UTF8

@"
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0flamebaze.ps1" %*
"@ | Set-Content -Path (Join-Path $Prefix "flamebaze.cmd") -Encoding ASCII

# Add $Prefix to User PATH if missing
$UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
if ($UserPath -notlike "*$Prefix*") {
    [Environment]::SetEnvironmentVariable("Path", "$UserPath;$Prefix", "User")
    Write-Info "Added $Prefix to your User PATH (restart terminal to use 'flamebaze')."
}

Write-Info "Flamebaze installation complete! Console URL: http://localhost:4000"
Write-Info "Create your initial admin account: flamebaze admin create admin"
