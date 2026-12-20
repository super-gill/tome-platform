# TOME Platform Updater
# Fetches the full repo tree from GitHub and downloads everything that isn't
# user data. New platform files in future versions are picked up automatically,
# and platform files removed upstream are removed here too.
# Usage: Right-click > Run with PowerShell, or: powershell -ExecutionPolicy Bypass -File update.ps1 [-Force]
#
# If the platform repo is private, set $env:TOME_GITHUB_TOKEN to a GitHub token
# with read access to it before running.

param(
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$Repo     = "super-gill/tome-platform"
$Branch   = "main"
$BaseUrl  = "https://raw.githubusercontent.com/$Repo/$Branch"
$TreeUrl  = "https://api.github.com/repos/$Repo/git/trees/${Branch}?recursive=1"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition

# Records which files the last update installed, so files that are later
# removed from the platform can be removed here as well. Commit it.
$Manifest = ".tome-platform-files"

# User data: these paths are NEVER overwritten or deleted.
# Everything else in the repo is considered platform and will be updated.
$Protected = @(
    "Books/"
    "tome.json"
    "export-branding/"
    "README.md"
    ".gitignore"
    $Manifest
)

# --- Helpers ---

function Log($msg)  { Write-Host "[TOME] $msg" -ForegroundColor Cyan }
function Warn($msg) { Write-Host "[WARN] $msg" -ForegroundColor Yellow }
function Err($msg)  { Write-Host "[ERR]  $msg" -ForegroundColor Red }

function Download($url, $dest) {
    $dir = Split-Path -Parent $dest
    if ($dir -and !(Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try {
        $client = New-Object Net.WebClient
        $client.Headers.Add("User-Agent", "tome-updater")
        if ($env:TOME_GITHUB_TOKEN) {
            $client.Headers.Add("Authorization", "token $env:TOME_GITHUB_TOKEN")
        }
        $client.DownloadFile($url, $dest)
        return $true
    } catch {
        return $false
    }
}

function Is-Protected($path) {
    foreach ($p in $Protected) {
        if ($p.EndsWith("/") -and $path.StartsWith($p)) { return $true }
        if ($path -eq $p) { return $true }
    }
    return $false
}

# Turns "v2.10.0" into a comparable [version]; unknown values become 0.0.
function Parse-Version($v) {
    $clean = ($v -replace '^[vV]', '') -replace '[^0-9.]', ''
    $parts = @($clean.Split('.') | Where-Object { $_ -ne '' })
    while ($parts.Count -lt 2) { $parts += '0' }
    try { return [version]($parts[0..([Math]::Min(3, $parts.Count - 1))] -join '.') } catch { return [version]'0.0' }
}

function Backup-File($file, $backupDir) {
    $src = Join-Path $ScriptDir ($file -replace "/", "\")
    if (Test-Path $src) {
        $backupPath = Join-Path $backupDir ($file -replace "/", "\")
        $backupPathDir = Split-Path -Parent $backupPath
        if (!(Test-Path $backupPathDir)) { New-Item -ItemType Directory -Path $backupPathDir -Force | Out-Null }
        Copy-Item $src $backupPath -Force
    }
}

# --- Version check ---

Log "Checking for updates..."

$TmpDir = Join-Path ([IO.Path]::GetTempPath()) "tome-update-$(Get-Random)"
New-Item -ItemType Directory -Path $TmpDir -Force | Out-Null

try {
    $remoteVersionFile = Join-Path $TmpDir "version.json"
    if (!(Download "$BaseUrl/version.json" $remoteVersionFile)) {
        Err "Could not download version.json from $Repo."
        Err "Check your connection. If the platform repo is private, set `$env:TOME_GITHUB_TOKEN."
        exit 1
    }

    $remoteVersion = (Get-Content $remoteVersionFile -Raw | ConvertFrom-Json).version
    $localVersion = "(unknown)"
    $localVersionFile = Join-Path $ScriptDir "version.json"
    if (Test-Path $localVersionFile) {
        $localVersion = (Get-Content $localVersionFile -Raw | ConvertFrom-Json).version
    }

    Log "Local:  $localVersion"
    Log "Remote: $remoteVersion"

    if (!$Force) {
        if ($localVersion -eq $remoteVersion) {
            Log "Already up to date. Use -Force to re-download anyway."
            exit 0
        }
        if ($localVersion -ne "(unknown)" -and (Parse-Version $remoteVersion) -le (Parse-Version $localVersion)) {
            Warn "Remote ($remoteVersion) is older than local ($localVersion). Not downgrading."
            Warn "Use -Force to install the remote version anyway."
            exit 0
        }
    }

    # --- Fetch repo tree ---

    Log "Fetching file list from GitHub..."

    $treeFile = Join-Path $TmpDir "tree.json"
    if (!(Download $TreeUrl $treeFile)) {
        Err "Could not fetch repository tree."
        exit 1
    }

    $tree = Get-Content $treeFile -Raw | ConvertFrom-Json

    $platformFiles = @()
    $skippedCount = 0

    foreach ($entry in $tree.tree) {
        if ($entry.type -ne "blob") { continue }
        if (Is-Protected $entry.path) {
            $skippedCount++
        } else {
            $platformFiles += $entry.path
        }
    }

    if ($platformFiles.Count -eq 0) {
        Err "Repository tree was empty or could not be read."
        exit 1
    }

    Log "Found $($platformFiles.Count) platform files, $skippedCount user files protected."

    # --- Backup and download ---

    $backupDir = Join-Path $ScriptDir ".update-backup"
    if (Test-Path $backupDir) { Remove-Item $backupDir -Recurse -Force }
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

    $failed  = @()
    $updated = 0
    $tmpDl   = Join-Path $TmpDir "dl"

    foreach ($file in $platformFiles) {
        $dest = Join-Path $ScriptDir ($file -replace "/", "\")
        Backup-File $file $backupDir

        Log "  $file"
        # Download to a temp file first so a failed download never leaves a
        # half-written file behind.
        if (Download "$BaseUrl/$file" $tmpDl) {
            $destDir = Split-Path -Parent $dest
            if (!(Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
            Move-Item $tmpDl $dest -Force
            $updated++
        } else {
            Warn "  Failed: $file"
            $failed += $file
        }
    }

    # --- Remove files the platform no longer ships ---

    $removed = 0
    $manifestPath = Join-Path $ScriptDir $Manifest
    if ($failed.Count -eq 0 -and (Test-Path $manifestPath)) {
        foreach ($old in (Get-Content $manifestPath)) {
            if (!$old) { continue }
            if (Is-Protected $old) { continue }
            if ($platformFiles -contains $old) { continue }
            $oldPath = Join-Path $ScriptDir ($old -replace "/", "\")
            if (Test-Path $oldPath -PathType Leaf) {
                Backup-File $old $backupDir
                Remove-Item $oldPath -Force
                Log "  removed $old"
                $removed++
            }
        }
    }

    # --- Result ---

    Write-Host ""
    Write-Host ([string]::new([char]0x2500, 41))
    if ($failed.Count -gt 0) {
        Write-Host "  UPDATE FAILED" -ForegroundColor Red
        Write-Host ([string]::new([char]0x2500, 41))
        Write-Host ""
        Warn "$updated files updated, $($failed.Count) failed:"
        foreach ($f in $failed) { Err "  x $f" }
        Write-Host ""
        Warn "Previous versions backed up to .update-backup/"
        exit 1
    } else {
        # LF line endings so the manifest is identical to the one update.sh writes.
        [IO.File]::WriteAllText($manifestPath, (($platformFiles -join "`n") + "`n"))
        Write-Host "  UPDATE SUCCESSFUL" -ForegroundColor Green
        Write-Host ([string]::new([char]0x2500, 41))
        Write-Host ""
        Log "$localVersion -> $remoteVersion  ($updated files updated, $removed removed)"
        Log "Backup saved to .update-backup/"
        Log "Review with 'git status', then commit and push."
    }
} finally {
    Remove-Item $TmpDir -Recurse -Force -ErrorAction SilentlyContinue
}
