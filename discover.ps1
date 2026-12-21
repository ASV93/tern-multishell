[CmdletBinding()]
param(
    [string[]] $SettingsPath,
    [switch] $SkipInstalledDiscovery,
    [string[]] $WslDistributions,
    [string] $WslExecutable,
    [string] $PowerShellExecutable
)

# Keep the stdout protocol independent of the host's console encoding (Windows PowerShell 5.1).
$utf8 = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
$ErrorActionPreference = 'Stop'
$profiles = New-Object 'System.Collections.Generic.List[object]'
$warnings = New-Object 'System.Collections.Generic.List[object]'
$seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)

function ConvertFrom-Jsonc([string] $Text) {
    # Strip comments without treating URLs, escaped quotes or comment-like string contents as syntax.
    $builder = New-Object System.Text.StringBuilder
    $quoted = $false
    $escaped = $false
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $c = $Text[$i]
        if ($quoted) {
            [void] $builder.Append($c)
            if ($escaped) { $escaped = $false }
            elseif ($c -eq '\') { $escaped = $true }
            elseif ($c -eq '"') { $quoted = $false }
        } elseif ($c -eq '"') {
            $quoted = $true
            [void] $builder.Append($c)
        } elseif ($c -eq '/' -and $i + 1 -lt $Text.Length -and $Text[$i + 1] -eq '/') {
            $i += 2
            while ($i -lt $Text.Length -and $Text[$i] -ne "`n" -and $Text[$i] -ne "`r") { $i++ }
            if ($i -lt $Text.Length) { [void] $builder.Append($Text[$i]) }
        } elseif ($c -eq '/' -and $i + 1 -lt $Text.Length -and $Text[$i + 1] -eq '*') {
            $i += 2
            while ($i + 1 -lt $Text.Length -and -not ($Text[$i] -eq '*' -and $Text[$i + 1] -eq '/')) { $i++ }
            if ($i + 1 -ge $Text.Length) { throw 'Unterminated JSONC comment.' }
            $i++
            [void] $builder.Append(' ')
        } else { [void] $builder.Append($c) }
    }
    $clean = $builder.ToString()
    [void] $builder.Clear()
    $quoted = $false
    $escaped = $false
    for ($i = 0; $i -lt $clean.Length; $i++) {
        $c = $clean[$i]
        if ($quoted) {
            [void] $builder.Append($c)
            if ($escaped) { $escaped = $false }
            elseif ($c -eq '\') { $escaped = $true }
            elseif ($c -eq '"') { $quoted = $false }
        } elseif ($c -eq '"') {
            $quoted = $true
            [void] $builder.Append($c)
        } elseif ($c -eq ',') {
            $next = $i + 1
            while ($next -lt $clean.Length -and [char]::IsWhiteSpace($clean[$next])) { $next++ }
            if ($next -ge $clean.Length -or ($clean[$next] -ne '}' -and $clean[$next] -ne ']')) {
                [void] $builder.Append($c)
            }
        } else { [void] $builder.Append($c) }
    }
    return ConvertFrom-Json -InputObject $builder.ToString()
}

function Quote-NativeArgument([string] $Value) {
    # CommandLineToArgvW quoting, including backslashes before quotes and the closing quote.
    return '"' + [regex]::Replace([regex]::Replace($Value, '(\\*)"', '$1$1\"'), '(\\+)$', '$1$1') + '"'
}

function ConvertFrom-WslOutput([byte[]] $Data) {
    if (($Data.Length -ge 2 -and $Data[0] -eq 255 -and $Data[1] -eq 254) -or ($Data -contains 0)) {
        $text = [System.Text.Encoding]::Unicode.GetString($Data)
    } else { $text = $utf8.GetString($Data) }
    return @($text.TrimStart([char] 0xFEFF) -split '[\r\n]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Find-Executable([string[]] $Names, [string[]] $Candidates) {
    foreach ($name in $Names) {
        $command = Get-Command -Name $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $command) { return $command.Source }
    }
    foreach ($candidate in $Candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) { return $candidate }
    }
    return $null
}

function Add-Profile([string] $Id, [string] $Name, [string] $Commandline, [string] $Cwd, [string] $Source, [string] $NameKey) {
    $Commandline = $Commandline.Trim()
    if (-not $Commandline) { return }
    $key = $Commandline + "`0" + $Cwd
    if (-not $seen.Add($key)) { return }
    $entry = [ordered] @{ id = $Id; name = $Name; commandline = $Commandline; source = $Source }
    if ($Cwd) { $entry.cwd = $Cwd }
    if ($NameKey) { $entry.name_key = $NameKey }
    $profiles.Add([pscustomobject] $entry)
}

function Get-StableId([string] $Value) {
    $hash = [System.Security.Cryptography.SHA256]::Create()
    try { return 'wt-' + ([BitConverter]::ToString($hash.ComputeHash($utf8.GetBytes($Value)))).Replace('-', '').ToLowerInvariant() }
    finally { $hash.Dispose() }
}

if (-not $WslExecutable) {
    $WslExecutable = Find-Executable @('wsl.exe') @("$env:WINDIR\System32\wsl.exe")
}
if (-not $PowerShellExecutable) {
    $PowerShellExecutable = Find-Executable @('pwsh.exe') @(
        "$env:ProgramFiles\PowerShell\7\pwsh.exe",
        "${env:ProgramFiles(x86)}\PowerShell\7\pwsh.exe",
        "$env:LOCALAPPDATA\Microsoft\PowerShell\7\pwsh.exe"
    )
}

$cmdExecutable = Find-Executable @('cmd.exe') @("$env:WINDIR\System32\cmd.exe")
$windowsPowerShellExecutable = Find-Executable @('powershell.exe') @("$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe")

if (-not $PSBoundParameters.ContainsKey('WslDistributions') -and -not $SkipInstalledDiscovery -and $WslExecutable) {
    $process = New-Object System.Diagnostics.Process
    try {
        $process.StartInfo = New-Object System.Diagnostics.ProcessStartInfo
        $process.StartInfo.FileName = $WslExecutable
        $process.StartInfo.Arguments = '--list --quiet'
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.CreateNoWindow = $true
        $process.StartInfo.RedirectStandardOutput = $true
        $process.StartInfo.RedirectStandardError = $true
        [void] $process.Start()
        $stderr = $process.StandardError.ReadToEndAsync()
        $bytes = New-Object System.IO.MemoryStream
        try {
            $output = $process.StandardOutput.BaseStream.CopyToAsync($bytes)
            if (-not $process.WaitForExit(5000)) {
                $process.Kill()
                throw 'wsl.exe --list --quiet exceeded 5 seconds.'
            }
            $null = $output.GetAwaiter().GetResult()
            $data = $bytes.ToArray()
        } finally { $bytes.Dispose() }
        $errorText = $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) { throw "wsl.exe exited with code $($process.ExitCode): $errorText" }
        $WslDistributions = @(ConvertFrom-WslOutput $data)
    } catch { $warnings.Add(@{ key = 'discovery.cannot_enumerate_wsl'; args = @{ detail = [string] $_.Exception.Message } }) }
    finally { $process.Dispose() }
}

if (-not $PSBoundParameters.ContainsKey('SettingsPath')) {
    $SettingsPath = @(
        "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json",
        "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState\settings.json",
        "$env:LOCALAPPDATA\Microsoft\Windows Terminal\settings.json"
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }
}

foreach ($path in $SettingsPath) {
    try {
        $settings = ConvertFrom-Jsonc ([System.IO.File]::ReadAllText($path))
        $container = $settings.profiles
        $defaults = $null
        if ($container -is [array]) { $items = $container }
        else { $defaults = $container.defaults; $items = $container.list }
        foreach ($item in $items) {
            try {
                $profile = @{}
                if ($null -ne $defaults) {
                    foreach ($property in $defaults.PSObject.Properties) { $profile[$property.Name] = $property.Value }
                }
                foreach ($property in $item.PSObject.Properties) { $profile[$property.Name] = $property.Value }
                if ($profile.hidden -eq $true) { continue }
                $name = [string] $profile.name
                if (-not $name) { $name = [string] $profile.guid }
                if (-not $name) { $name = 'Windows Terminal' }
                $cwd = $null
                if ($profile.startingDirectory) {
                    $directory = [Environment]::ExpandEnvironmentVariables([string] $profile.startingDirectory)
                    # Do not probe a WSL UNC share: even Test-Path could start a distribution.
                    if ($directory -match '^\\\\(?:wsl\$|wsl\.localhost)\\([^\\]+)(?:\\|$)') {
                        if ($WslDistributions -contains $Matches[1]) { $cwd = $directory }
                        else { $warnings.Add(@{ key = 'discovery.unavailable_starting_directory'; args = @{ name = $name; directory = $directory } }) }
                    } elseif (Test-Path -LiteralPath $directory -PathType Container) { $cwd = $directory }
                    else { $warnings.Add(@{ key = 'discovery.invalid_starting_directory'; args = @{ name = $name; directory = $directory } }) }
                }
                $commandline = [Environment]::ExpandEnvironmentVariables([string] $profile.commandline)
                if (-not $commandline.Trim()) {
                    switch ([string] $profile.source) {
                        'Windows.Terminal.Wsl' {
                            $distro = $WslDistributions | Where-Object { $_ -eq $name } | Select-Object -First 1
                            if ($distro -and $WslExecutable) {
                                $directoryArgument = '~'
                                if ($cwd) { $directoryArgument = Quote-NativeArgument $cwd }
                                $commandline = (Quote-NativeArgument $WslExecutable) + ' --distribution ' + (Quote-NativeArgument $distro) + ' --cd ' + $directoryArgument
                            }
                        }
                        'Windows.Terminal.PowershellCore' {
                            if ($PowerShellExecutable) { $commandline = Quote-NativeArgument $PowerShellExecutable }
                        }
                    }
                }
                if (-not $commandline.Trim()) {
                    # Built-in WT profiles commonly store only their well-known GUID and a name.
                    switch ([string] $profile.guid) {
                        '{61c54bbd-c2c6-5271-96e7-009a87ff44bf}' {
                            if ($windowsPowerShellExecutable) { $commandline = Quote-NativeArgument $windowsPowerShellExecutable }
                        }
                        '{0caa0dad-35be-5f56-a8ff-afceeeaa6101}' {
                            if ($cmdExecutable) { $commandline = Quote-NativeArgument $cmdExecutable }
                        }
                    }
                }
                if (-not $commandline.Trim()) {
                    $warnings.Add(@{ key = 'discovery.unresolved_profile'; args = @{ name = $name; source = [string] $profile.source } })
                    continue
                }
                $identity = [string] $profile.guid
                if (-not $identity) { $identity = $name + "`0" + $commandline + "`0" + $cwd }
                Add-Profile (Get-StableId ($path + "`0" + $identity)) $name $commandline $cwd ('Windows Terminal: ' + $path)
            } catch { $warnings.Add(@{ key = 'discovery.cannot_read_profile'; args = @{ path = [string] $path; detail = [string] $_.Exception.Message } }) }
        }
    } catch { $warnings.Add(@{ key = 'discovery.cannot_read_settings'; args = @{ path = [string] $path; detail = [string] $_.Exception.Message } }) }
}

if (-not $SkipInstalledDiscovery) {
    if ($cmdExecutable) { Add-Profile 'cmd' 'Command Prompt' (Quote-NativeArgument $cmdExecutable) $null 'Installed shell' 'shells.cmd' }
    if ($windowsPowerShellExecutable) { Add-Profile 'windows-powershell' 'Windows PowerShell' (Quote-NativeArgument $windowsPowerShellExecutable) $null 'Installed shell' }
    if ($PowerShellExecutable) { Add-Profile 'pwsh' 'PowerShell' (Quote-NativeArgument $PowerShellExecutable) $null 'Installed shell' }
    $git = Get-Command -Name 'git.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $gitPathBash = $null
    if ($git) {
        $gitRoot = Split-Path -Parent (Split-Path -Parent $git.Source)
        $gitPathBash = Join-Path $gitRoot 'bin\bash.exe'
    }
    $gitBash = Find-Executable @() @(
        $gitPathBash,
        "$env:ProgramFiles\Git\bin\bash.exe",
        "${env:ProgramFiles(x86)}\Git\bin\bash.exe",
        "$env:LOCALAPPDATA\Programs\Git\bin\bash.exe"
    )
    if ($gitBash) { Add-Profile 'git-bash' 'Git Bash' ((Quote-NativeArgument $gitBash) + ' --login -i') $null 'Installed shell' }
    if ($WslExecutable) {
        foreach ($distro in $WslDistributions) {
            Add-Profile ('wsl:' + $distro) $distro ((Quote-NativeArgument $WslExecutable) + ' --distribution ' + (Quote-NativeArgument $distro) + ' --cd ~') $null 'WSL'
        }
    }
}

[pscustomobject] @{ profiles = @($profiles.ToArray()); warnings = @($warnings.ToArray()) } | ConvertTo-Json -Depth 8 -Compress
