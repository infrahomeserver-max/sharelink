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
function Releases([string[]]$tags) { # a + before a tag marks a real release
    $items = @($tags | ForEach-Object {
        $pre = if ($_.StartsWith('+')) { 'false' } else { 'true' }
        '{"tag_name": "' + $_.TrimStart('+') + '", "prerelease": ' + $pre + '}'
    })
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
$all = 'v0.1.0-test2', 'v0.1.1', 'v0.1.2', 'v0.1.10', 'v1.0.0', 'v1.1.0'
foreach ($tag in $all) { Release $tag }

Set-Content (Join-Path $work 'releases.json') '[]'
Check 'without a release it says so' (Refused 'no Sharelink release yet')
Releases 'v0.1.0-test2'
Install
Check 'an old test version installs if there is nothing else' (Installed 'v0.1.0-test2')
Releases 'v0.1.0-test2', 'v0.1.1'
Install
Check 'a plain version is newer than the old tests' (Installed 'v0.1.1')
Releases 'v0.1.2', 'v0.1.10', '+v0.1.1', 'v0.2.0-rc.1', 'v01.0.0', 'nightly'
Install
Check 'the newest by number, pre-release or not' (Installed 'v0.1.10')
Releases 'v1.1.0', '+v1.0.0', 'v0.1.10'
Install
Check 'from 1.0.0 on, only a real release' (Installed 'v1.0.0')
$env:SHARELINK_VERSION = 'v0.1.1'
$said = Install 6>&1 | Out-String
Check 'a chosen version installs' (Installed 'v0.1.1')
Check 'and it says which' ($said -match 'Installing Sharelink v0\.1\.1 ')
Add-Content (Join-Path $work "v0.1.2\$file") 'x'
$env:SHARELINK_VERSION = 'v0.1.2'
Check 'a changed download is refused' (Refused 'does not match its checksum')
Check 'and the old version is still there' (Installed 'v0.1.1')

Remove-Item -Recurse -Force $work
if ($failed) { exit 1 }
