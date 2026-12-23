<#
.SYNOPSIS
  Creates GitHub labels, milestones and issues for the Polosa project via GitHub CLI (gh).
.DESCRIPTION
  Reads scripts/git-tasks.json (41 tasks, 6 milestones) and, in the current git repo,
  creates missing labels, milestones and issues. Safe to re-run: it skips items that
  already exist (matched by exact title / name).
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\create-issues.ps1
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\create-issues.ps1 -DryRun
#>
param(
  [switch]$DryRun,
  [string]$Repo = "",
  [string]$GhPath = ""
)

$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
$OutputEncoding = [Text.Encoding]::UTF8

# --- locate gh ---
if (-not $GhPath) {
  $cmd = Get-Command gh -ErrorAction SilentlyContinue
  if ($cmd) { $GhPath = $cmd.Source }
}
if (-not $GhPath) {
  foreach ($c in @("$env:ProgramFiles\GitHub CLI\gh.exe", "$env:LOCALAPPDATA\Programs\GitHub CLI\gh.exe")) {
    if (Test-Path $c) { $GhPath = $c; break }
  }
}
if (-not $GhPath -or -not (Test-Path $GhPath)) {
  Write-Host "GitHub CLI (gh) not found. Install: winget install -e --id GitHub.cli" -ForegroundColor Red
  exit 1
}
Write-Host ("Using gh: " + $GhPath) -ForegroundColor DarkGray

# --- check auth ---
& $GhPath auth status *> $null
if ($LASTEXITCODE -ne 0) {
  Write-Host "gh is not logged in. Run once:  gh auth login" -ForegroundColor Yellow
  Write-Host "Then re-run this script." -ForegroundColor Yellow
  exit 1
}

# --- resolve repo ---
if (-not $Repo) {
  $url = (& $GhPath repo view --json nameWithOwner -q .nameWithOwner 2>$null)
  if ($LASTEXITCODE -eq 0 -and $url) { $Repo = $url }
}
if (-not $Repo) {
  Write-Host "Could not detect repository. Pass -Repo owner/name" -ForegroundColor Red
  exit 1
}
Write-Host ("Repository: " + $Repo) -ForegroundColor Cyan

# --- load data (UTF-8) ---
$jsonPath = Join-Path $PSScriptRoot "git-tasks.json"
if (-not (Test-Path $jsonPath)) { Write-Host ("Missing " + $jsonPath) -ForegroundColor Red; exit 1 }
$data = Get-Content -Raw -Encoding UTF8 $jsonPath | ConvertFrom-Json

function Invoke-Gh([string[]]$ArgList) {
  return (& $GhPath @ArgList 2>&1)
}

# --- labels ---
$existingLabels = @{}
$rawLabels = & $GhPath label list --repo $Repo --limit 200 --json name 2>$null
if ($LASTEXITCODE -eq 0 -and $rawLabels) {
  ($rawLabels | ConvertFrom-Json) | ForEach-Object { $existingLabels[$_.name] = $true }
}
$labelProps = $data.labelColors.PSObject.Properties
foreach ($p in $labelProps) {
  $name = $p.Name; $color = $p.Value
  if ($existingLabels.ContainsKey($name)) { continue }
  Write-Host ("label + " + $name) -ForegroundColor DarkGray
  if (-not $DryRun) {
    & $GhPath label create $name --repo $Repo --color $color --force *> $null
  }
}

# --- milestones ---
$existingMs = @{}
$rawMs = & $GhPath api ("repos/" + $Repo + "/milestones?state=all&per_page=100") 2>$null
if ($LASTEXITCODE -eq 0 -and $rawMs) {
  ($rawMs | ConvertFrom-Json) | ForEach-Object { $existingMs[$_.title] = $true }
}
foreach ($ms in $data.milestones) {
  if ($existingMs.ContainsKey($ms)) { continue }
  Write-Host ("milestone + " + $ms) -ForegroundColor DarkGray
  if (-not $DryRun) {
    & $GhPath api ("repos/" + $Repo + "/milestones") -f title=$ms *> $null
  }
}

# --- issues ---
$existingIssues = @{}
$rawIssues = & $GhPath issue list --repo $Repo --state all --limit 500 --json title 2>$null
if ($LASTEXITCODE -eq 0 -and $rawIssues) {
  ($rawIssues | ConvertFrom-Json) | ForEach-Object { $existingIssues[$_.title] = $true }
}

$created = 0; $skipped = 0; $failed = 0
foreach ($t in $data.tasks) {
  if ($existingIssues.ContainsKey($t.title)) {
    Write-Host ("skip  " + $t.title) -ForegroundColor DarkGray
    $skipped++
    continue
  }
  $labelArg = ($t.labels -join ",")
  Write-Host ("issue + " + $t.title) -ForegroundColor Green
  if ($DryRun) { $created++; continue }
  $tmp = [IO.Path]::GetTempFileName()
  [IO.File]::WriteAllText($tmp, $t.body, (New-Object Text.UTF8Encoding($false)))
  $out = & $GhPath issue create --repo $Repo --title $t.title --body-file $tmp --label $labelArg --milestone $t.milestone 2>&1
  $code = $LASTEXITCODE
  Remove-Item $tmp -ErrorAction SilentlyContinue
  if ($code -eq 0) {
    $created++
    Write-Host ("      " + ($out | Select-Object -Last 1)) -ForegroundColor DarkGray
  } else {
    $failed++
    Write-Host ("   FAILED: " + ($out -join " ")) -ForegroundColor Red
  }
}

Write-Host ""
$stage = if ($DryRun) { "[DRY RUN] would create" } else { "created" }
Write-Host ("Done. " + $stage + ": " + $created + ", skipped: " + $skipped + ", failed: " + $failed + ".") -ForegroundColor Cyan
if ($failed -gt 0) { exit 2 }
