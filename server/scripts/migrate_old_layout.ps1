<#
Moves an installation from the old folder layout into a fresh clone of the 1.0.0 repository. Run it once, on the
server PC. Steps: docs/upgrade-old-layout.md.

Before 1.0.0 the server lived in biblioteca_udc\server and the AI service in udc_poc. The 1.0.0 repository starts a
new history, so the old clone is kept aside (e.g. C:\udc-library-old) and the new one is cloned in its place.
This script moves what git does not keep from the old folder into the new clone: database, files, virtual
environments, embedding index, what the AI learned (feedback.db), caches and logs. Then it registers the
start-up tasks again with the new paths.

Run it from a PowerShell **as administrator**, with the server and the AI service stopped:
    cd C:\udc-library
    powershell -ExecutionPolicy Bypass -File server\scripts\migrate_old_layout.ps1 -From C:\udc-library-old

  -From          the old installation (the folder that has biblioteca_udc and udc_poc). Without it, this clone
                 itself is used (an old clone updated in place).
  -NoAutostart   do not register the start-up tasks again
  -NoSparse      do not limit this clone to server, ai and shared (git sparse-checkout)

Safe to run again: anything already in its new place is left alone, and nothing is deleted. At the end it
lists the old folders and what is still in them.
#>
param([string]$From, [switch]$NoAutostart, [switch]$NoSparse)
$ErrorActionPreference = 'Stop'

$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$old = if ($From) { [IO.Path]::GetFullPath($From) } else { $repo }
$oldServer = Join-Path $old 'biblioteca_udc\server'
$oldAi = Join-Path $old 'udc_poc'
Write-Host "New clone:            $repo"
Write-Host "Old installation in:  $old"

if (-not (Test-Path (Join-Path $repo 'server\library_server'))) {
    throw 'server\library_server is missing: this script must run from a 1.0.0 clone.'
}
if (-not (Test-Path $oldServer) -and -not (Test-Path $oldAi)) {
    throw "No old installation in $old (no biblioteca_udc\server nor udc_poc). Use -From <old folder>."
}

# 1. stop the old and the new start-up tasks (if they exist)
foreach ($name in @('BibliotecaUDC', 'BibliotecaUDC-Clasificador', 'BibliotecaUDC-IA', 'UDCLibrary', 'UDCLibrary-AI')) {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
        Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        Write-Host "Stopped task $name."
    }
}
Start-Sleep -Seconds 3      # give python.exe time to exit and release its files

# 2. move what git does not keep
function Test-EmptyDir($path) {
    (Test-Path $path -PathType Container) -and -not (Get-ChildItem -LiteralPath $path -Force | Select-Object -First 1)
}

function Move-Leftover($from, $to) {
    if (-not (Test-Path -LiteralPath $from)) { return }
    if (Test-EmptyDir $to) { Remove-Item -LiteralPath $to -Force }
    $parent = Split-Path $to -Parent
    if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Force $parent | Out-Null }
    if (-not (Test-Path -LiteralPath $to)) {
        Move-Item -LiteralPath $from -Destination $to         # same disk: a rename, instant even for a venv
        Write-Host "  moved  $from -> $to"
    } elseif (Test-Path -LiteralPath $from -PathType Container) {
        # both exist: add the files the new folder does not have (robocopy /MOVE removes them from the old one)
        robocopy $from $to /E /MOVE /XC /XN /XO /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE): $from -> $to" }
        Write-Host "  merged $from -> $to"
    } else {
        Write-Host "  kept   $to (already there; the old $from stays)"
    }
}

Write-Host ''
Write-Host 'Server:'
foreach ($d in @('data', '.venv', 'logs')) {
    Move-Leftover (Join-Path $oldServer $d) (Join-Path $repo "server\$d")
}

Write-Host 'AI service:'
# feedback.db: what the AI learned on this PC. A copy saved by hand before an in-place update
# (udc_poc\feedback_0.2.db) wins over the one in udc_poc\data.
$newFb = Join-Path $repo 'ai\data\feedback.db'
foreach ($fb in @((Join-Path $oldAi 'feedback_0.2.db'), (Join-Path $oldAi 'data\feedback.db'))) {
    if (-not (Test-Path $fb)) { continue }
    if (-not (Test-Path $newFb)) {
        New-Item -ItemType Directory -Force (Split-Path $newFb) | Out-Null
        Copy-Item $fb $newFb
        Write-Host "  feedback.db: copied from $fb"
    } elseif ((Get-FileHash $fb).Hash -ne (Get-FileHash $newFb).Hash) {
        Write-Host "  feedback.db: ai\data already has one; $fb is left where it is."
    }
    break
}
if (-not (Test-Path $newFb)) { Write-Host '  feedback.db: none found; the AI starts without learned examples.' }
Move-Leftover (Join-Path $oldAi '.venv') (Join-Path $repo 'ai\.venv')
Move-Leftover (Join-Path $oldAi 'logs') (Join-Path $repo 'ai\logs')
foreach ($d in @('index', 'reranker.pkl', 'lookup_cache.json', 'service_cache', 'service_tmp', 'tessdata')) {
    Move-Leftover (Join-Path $oldAi "data\$d") (Join-Path $repo "ai\data\$d")
}
Move-Leftover (Join-Path $oldAi 'output') (Join-Path $repo 'ai\output')
Move-Leftover (Join-Path $oldAi 'books') (Join-Path $repo 'ai\books')
Get-ChildItem -LiteralPath $oldAi -Directory -Filter '_anterior_*' -ErrorAction SilentlyContinue | ForEach-Object {
    Move-Leftover $_.FullName (Join-Path $repo "ai\$($_.Name)")
}
# the old service log name
$oldLog = Join-Path $repo 'ai\logs\classifier.log'
if ((Test-Path $oldLog) -and -not (Test-Path (Join-Path $repo 'ai\logs\ai.log'))) {
    Rename-Item $oldLog 'ai.log'
}

# 3. only the server's folders in this clone
if (-not $NoSparse) {
    Write-Host ''
    if (Get-Command git -ErrorAction SilentlyContinue) {
        git -C $repo sparse-checkout set server ai shared
        if ($LASTEXITCODE -eq 0) {
            Write-Host 'git sparse-checkout: this clone has only server, ai and shared (undo: git sparse-checkout disable).'
        } else {
            Write-Host 'git sparse-checkout failed; run it later in Git Bash:  git sparse-checkout set server ai shared'
        }
    } else {
        Write-Host 'git is not on the PATH of this PowerShell. In Git Bash, in the repository:'
        Write-Host '    git sparse-checkout set server ai shared'
    }
}

# 4. what is left in the old folders
Write-Host ''
foreach ($dir in @((Join-Path $old 'biblioteca_udc'), $oldAi)) {
    if (-not (Test-Path $dir)) { continue }
    $left = Get-ChildItem -LiteralPath $dir -Recurse -File -Force |
        Where-Object { $_.FullName -notmatch '\\__pycache__\\|\\\.pytest_cache\\|\\\.git\\' }
    if ($left) {
        Write-Host "Still in ${dir}: $($left.Count) file(s), e.g.:"
        $left | Select-Object -First 8 | ForEach-Object { Write-Host "    $($_.FullName.Substring($dir.Length + 1))" }
        Write-Host '  These are mostly the old code; check that nothing else is needed, then delete the folder.'
    } else {
        Write-Host "$dir has only empty folders and caches left: it can be deleted."
    }
}

# 5. start-up tasks with the new paths
if (-not $NoAutostart) {
    Write-Host ''
    & (Join-Path $PSScriptRoot 'install_autostart.ps1')
}
