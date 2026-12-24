# Installs or updates the Sharelink app for the current user, on Windows 10 and 11.
# Does not need an administrator.
#
#   irm https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.ps1 | iex
#
# This installs the newest release. Until version 1.0.0, that may be one that GitHub marks as a
# pre-release. From then on, those are left out.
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
        # GitHub's address for the "latest" release leaves out pre-releases, so this asks for the list.
        $releases = Invoke-RestMethod -UseBasicParsing "https://api.github.com/repos/$repo/releases?per_page=100"
        $number = '(?:0|[1-9][0-9]*)'
        $versions = @(foreach ($release in $releases) {
            $name = $release.tag_name
            if ($name -cmatch "^v($number\.$number\.$number)$") {
                $core = [version]$Matches[1]
                if ($core.Major -eq 0 -or -not $release.prerelease) {
                    [pscustomobject]@{ Tag = $name; Core = $core; Kind = 1; Number = 0 }
                }
            } elseif ($name -cmatch "^v0\.1\.0-test($number)$") {
                # The first tests, which come before v0.1.0.
                [pscustomobject]@{ Tag = $name; Core = [version]'0.1.0'; Kind = 0; Number = [long]$Matches[1] }
            }
        })
        $versions = @($versions | Sort-Object Core, Kind, Number)
        if ($versions.Count -eq 0) { throw 'There is no Sharelink release yet.' }
        $tag = $versions[-1].Tag
    }
    if ($tag -notmatch '^[A-Za-z0-9.-]+$') { throw "$tag is not a version." }

    # In the same folder, so that putting the new version in place is only a rename.
    $temp = Join-Path $folder ('.sharelink-install-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $temp | Out-Null
    try {
        Write-Host "Installing Sharelink $tag ($file)"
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

    Write-Host "Installed Sharelink $tag in $installed"
    Write-Host 'Start Sharelink from the Start menu. If Windows Firewall asks, allow private networks.'
}
