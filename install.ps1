# Installs or updates the Sharelink app for the current user, on Windows 10 and 11.
# Does not need an administrator.
#
#   irm https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.ps1 | iex
#
# This installs the newest finished release. Until there is one, it installs the newest test version,
# and says so. For the newest version even if it is a test version, first set $env:SHARELINK_PRE = 1.
# For a certain version, first set $env:SHARELINK_VERSION to its tag.
# The download is compared with the release's SHA256SUMS before it is unpacked. That finds damaged
# and swapped files. It does not prove who made them: the builds are not signed yet.

# In a block, so that these settings do not stay in the window that runs it.
& {
    $ErrorActionPreference = 'Stop'
    # Windows PowerShell downloads many times slower while it draws progress.
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol =
        [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $repo = 'infrahomeserver-max/sharelink'
    $file = 'sharelink-app-windows.zip'
    $folder = Join-Path $env:LOCALAPPDATA 'Programs'
    $installed = Join-Path $folder 'sharelink-app'

    if (-not [Environment]::Is64BitOperatingSystem) { throw 'Sharelink needs 64-bit Windows.' }
    if (Get-Process -Name 'sharelink_app' -ErrorAction SilentlyContinue) {
        throw 'Close Sharelink first, then run this again.'
    }
    if ((Test-Path $installed) -and -not (Test-Path (Join-Path $installed 'sharelink_app.exe'))) {
        throw "$installed exists, but is not Sharelink."
    }

    $tag = $env:SHARELINK_VERSION
    if (-not $tag) {
        # GitHub's address for the "latest" release leaves out test versions, so this asks for the list.
        $releases = Invoke-RestMethod -UseBasicParsing "https://api.github.com/repos/$repo/releases?per_page=100"
        $number = '(0|[1-9][0-9]*)'
        $form = "^v($number\.$number\.$number)(?:-(rc\.|test)$number)?$"
        $versions = @(foreach ($release in $releases) {
            if ($release.tag_name -cmatch $form) {
                # The first tests were called -testN. Sorted as plain semantic versions, those would
                # come after every rc.
                $kind = if (-not $Matches[5]) { 2 } elseif ($Matches[5] -eq 'rc.') { 1 } else { 0 }
                [pscustomobject]@{
                    Tag = $release.tag_name; Core = [version]$Matches[1]; Kind = $kind; Number = [long]$Matches[6]
                }
            }
        })
        $versions = @($versions | Sort-Object Core, Kind, Number)
        $real = @($versions | Where-Object { $_.Kind -eq 2 })
        if ($real.Count -gt 0 -and -not $env:SHARELINK_PRE) { $versions = $real }
        if ($versions.Count -eq 0) { throw 'There is no Sharelink release yet.' }
        $tag = $versions[-1].Tag
    }
    if ($tag -notmatch '^[A-Za-z0-9.-]+$') { throw "$tag is not a version." }
    if ($tag -match '-') { Write-Host "$tag is a test version" }

    # In the same folder, so that putting the new version in place is only a rename.
    $temp = Join-Path $folder ('.sharelink-install-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $temp | Out-Null
    try {
        Write-Host "Downloading $file, version $tag"
        $from = "https://github.com/$repo/releases/download/$tag"
        $zip = Join-Path $temp $file
        $sums = Join-Path $temp 'SHA256SUMS'
        Invoke-WebRequest -UseBasicParsing "$from/SHA256SUMS" -OutFile $sums
        Invoke-WebRequest -UseBasicParsing "$from/$file" -OutFile $zip

        $pattern = '^([0-9a-fA-F]{64})  ' + [regex]::Escape($file) + '$'
        $lines = @(Get-Content $sums | Where-Object { $_ -match $pattern })
        if ($lines.Count -ne 1) { throw "There is no checksum for $file." }
        $want = $lines[0].Substring(0, 64)
        if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $want) {
            throw "$file does not match its checksum. It is damaged, or someone changed it."
        }
        Write-Host 'The checksum is right'

        $unpacked = Join-Path $temp 'new'
        Expand-Archive -Path $zip -DestinationPath $unpacked
        $new = Join-Path $unpacked 'sharelink-app'
        if (-not (Test-Path (Join-Path $new 'sharelink_app.exe'))) {
            throw "$file does not contain Sharelink."
        }

        $old = Join-Path $temp 'old'
        if (Test-Path $installed) { Move-Item $installed $old }
        try {
            Move-Item $new $installed
        } catch {
            if (Test-Path $old) { Move-Item $old $installed }
            throw
        }
    } finally {
        Remove-Item -Recurse -Force $temp -ErrorAction SilentlyContinue
    }

    $program = Join-Path $installed 'sharelink_app.exe'
    $menu = [Environment]::GetFolderPath('Programs')
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $menu 'Sharelink.lnk'))
    $shortcut.TargetPath = $program
    $shortcut.WorkingDirectory = $installed
    $shortcut.Save()

    Write-Host "Installed $installed"
    Write-Host 'Start Sharelink from the Start menu. If Windows Firewall asks, allow private networks.'
}
