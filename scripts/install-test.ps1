# Tests install.ps1 with invented releases and stand-ins for the downloads.
# Made for GitHub's Windows machines: it adds Sharelink to the Start menu of the current user.
$ErrorActionPreference = 'Stop'
$work = Join-Path ([IO.Path]::GetTempPath()) ('sharelink-install-test-' + [Guid]::NewGuid().ToString('N'))
$script = Get-Content -Raw (Join-Path $PSScriptRoot '..\install.ps1')
$file = 'sharelink-app-windows.zip'
$failed = 0

# These are used instead of the commands with the same names.
function Invoke-RestMethod { Get-Content -Raw (Join-Path $work 'releases.json') | ConvertFrom-Json }
function Invoke-WebRequest {
    param([switch]$UseBasicParsing, [string]$Uri, [string]$OutFile)
    Copy-Item (Join-Path $work ($Uri -replace '^.*/download/', '')) $OutFile
}

function Release([string]$tag) {
    $folder = Join-Path $work $tag
    $app = Join-Path $folder 'sharelink-app'
    New-Item -ItemType Directory -Force $app | Out-Null
    Set-Content (Join-Path $app 'sharelink_app.exe') "app $tag"
    $zip = Join-Path $folder $file
    Compress-Archive -Path $app -DestinationPath $zip
    Set-Content (Join-Path $folder 'SHA256SUMS') "$((Get-FileHash $zip -Algorithm SHA256).Hash.ToLower())  $file"
}
function Releases([string[]]$tags) {
    $items = @($tags | ForEach-Object { '{"tag_name": "' + $_ + '"}' })
    Set-Content (Join-Path $work 'releases.json') ('[' + ($items -join ',') + ']')
}
function Check([string]$what, [bool]$good) {
    if ($good) { Write-Host "PASS  $what" } else { Write-Host "FAIL  $what"; $script:failed++ }
}
function Install { Invoke-Expression $script:script }
function Installed([string]$tag) {
    $program = Join-Path $env:LOCALAPPDATA 'Programs\sharelink-app\sharelink_app.exe'
    (Test-Path $program) -and (Get-Content $program) -eq "app $tag"
}
function Refused([string]$words) {
    try { Install; $false } catch { "$_" -match $words }
}

New-Item -ItemType Directory $work | Out-Null
$env:LOCALAPPDATA = Join-Path $work 'local'
$env:SHARELINK_VERSION = $null
$env:SHARELINK_PRE = $null
$all = 'v0.1.0-test2', 'v0.1.0-rc.2', 'v0.1.0-rc.10', 'v0.1.0', 'v0.2.0-rc.1', 'v0.10.0'
foreach ($tag in $all) { Release $tag }

Set-Content (Join-Path $work 'releases.json') '[]'
Check 'without a release it says so' (Refused 'no Sharelink release yet')
Releases 'v0.1.0-test2'
Install
Check 'an old test version installs if there is nothing else' (Installed 'v0.1.0-test2')
Releases 'v0.1.0-test2', 'v0.1.0-rc.10', 'v0.1.0-rc.2'
Install
Check 'then the newest rc, by number' (Installed 'v0.1.0-rc.10')
Releases 'v0.2.0-rc.1', 'v0.1.0', 'v0.1.0-rc.10', 'v0.1.0-test2', 'nightly'
Install
Check 'a real release is preferred once there is one' (Installed 'v0.1.0')
$env:SHARELINK_PRE = '1'
Install
Check 'a test version installs when asked for' (Installed 'v0.2.0-rc.1')
Releases 'v0.10.0', 'v0.2.0-rc.1'
Install
Check 'but not if a real one is newer' (Installed 'v0.10.0')
$env:SHARELINK_VERSION = 'v0.1.0'
Install
Check 'a chosen version installs' (Installed 'v0.1.0')
Add-Content (Join-Path $work "v0.2.0-rc.1\$file") 'x'
$env:SHARELINK_VERSION = 'v0.2.0-rc.1'
Check 'a changed download is refused' (Refused 'does not match its checksum')
Check 'and the old version is still there' (Installed 'v0.1.0')

Remove-Item -Recurse -Force $work
if ($failed) { exit 1 }
