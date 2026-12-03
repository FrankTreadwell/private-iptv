# Starts a release: sets the version in pubspec.yaml, commits it, tags vX.Y.Z
# and pushes the tag. GitHub Actions (.github/workflows/release.yml) then
# builds Windows + Android and publishes them; the apps update themselves.
#   .\tool\release.ps1 1.2.0
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$Version = $Version.TrimStart('v')
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Version must look like 1.2.3 (got '$Version')" }
if (git status --porcelain) { throw 'Commit or stash your changes first.' }
if (git tag --list "v$Version") { throw "Tag v$Version already exists." }

# Windows PowerShell treats git's progress output on stderr as an error under
# 'Stop'; from here on, failures are caught through $LASTEXITCODE.
$ErrorActionPreference = 'Continue'
$pub = Get-Content pubspec.yaml -Raw
$new = $pub -replace '(?m)^version:\s*\S+', "version: $Version+1"
if ($new -ne $pub) {
    [IO.File]::WriteAllText((Join-Path $root 'pubspec.yaml'), $new)  # no BOM
    git add pubspec.yaml
    git commit -m "Release $Version"
    if ($LASTEXITCODE -ne 0) { throw 'git commit failed' }
}
git tag -a "v$Version" -m "Private IPTV $Version"
if ($LASTEXITCODE -ne 0) { throw 'git tag failed' }
git push origin HEAD "v$Version"
if ($LASTEXITCODE -ne 0) { throw 'git push failed' }
Write-Host "Pushed v$Version. Follow the build with:  gh run watch"
