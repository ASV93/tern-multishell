[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'discover.ps1'
$root = Join-Path $PSScriptRoot ('.discovery-' + [guid]::NewGuid().ToString('N'))
[void] [System.IO.Directory]::CreateDirectory($root)
$encoding = New-Object System.Text.UTF8Encoding($false)
$oldDirectory = $env:TERN_DISCOVERY_TEST_DIRECTORY
$oldCommand = $env:TERN_DISCOVERY_TEST_COMMAND
$oldLocalAppData = $env:LOCALAPPDATA
$passed = 0

function Assert([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
    $script:passed++
}
function Write-Fixture([string] $Name, [string] $Text) {
    $path = Join-Path $root $Name
    [System.IO.File]::WriteAllText($path, $Text, $encoding)
    return $path
}
function Discover([string[]] $Paths) {
    $json = & $scriptPath -SettingsPath $Paths -SkipInstalledDiscovery -WslDistributions @('Ubuntu', 'Distro With Spaces') -WslExecutable 'C:\WSL Tools\wsl.exe' -PowerShellExecutable 'C:\PowerShell\pwsh.exe'
    return $json | ConvertFrom-Json
}

try {
    $env:TERN_DISCOVERY_TEST_DIRECTORY = $root
    $env:TERN_DISCOVERY_TEST_COMMAND = 'cmd.exe /k echo inherited'
    $modern = Write-Fixture 'modern.json' @'
{
  // https://example.test/a//b is not the start of a string comment
  "profiles": {
    "defaults": { "commandline": "%TERN_DISCOVERY_TEST_COMMAND%", "startingDirectory": "%TERN_DISCOVERY_TEST_DIRECTORY%", },
    "list": [
      { "name": "Inherited", "guid": "{stable-id}" },
      { "name": "Duplicate", "commandline": "cmd.exe /k echo inherited" },
      { "name": "Arguments", "commandline": "cmd.exe /k echo different" },
      { "name": "Case-sensitive arguments", "commandline": "cmd.exe /k echo Different" },
      { "name": "URL", "commandline": "tool.exe \"https://example.test/a//b/*x*/\" \\" },
      { "name": "Comma", "commandline": "tool.exe \",}\" \",]\"" },
      /* block comment */ { "name": "Hidden", "hidden": true },
      { "name": "No cwd", "commandline": "cmd.exe /k echo inherited", "startingDirectory": null },
      { "name": "Bad cwd", "commandline": "cmd.exe /k echo badcwd", "startingDirectory": "%TERN_DISCOVERY_TEST_DIRECTORY%\\missing" },
    ],
  },
}
'@
    $result = Discover @($modern)
    Assert ($result.profiles.Count -eq 7) 'Defaults/dedup/hidden handling produced the wrong profiles.'
    $inherited = $result.profiles | Where-Object name -eq 'Inherited'
    Assert ($inherited.commandline -eq 'cmd.exe /k echo inherited') 'Environment expansion or command inheritance failed.'
    Assert ($inherited.cwd -eq $root) 'Starting-directory inheritance/expansion failed.'
    Assert (@($result.profiles | Where-Object name -eq 'Arguments').Count -eq 1) 'Different command arguments were incorrectly deduplicated.'
    Assert (@($result.profiles | Where-Object name -eq 'Case-sensitive arguments').Count -eq 1) 'Case-sensitive arguments were incorrectly deduplicated.'
    Assert (@($result.profiles | Where-Object name -eq 'No cwd').Count -eq 1) 'Different working directories were incorrectly deduplicated.'
    Assert (($result.profiles | Where-Object name -eq 'URL').commandline -eq 'tool.exe "https://example.test/a//b/*x*/" \') 'JSONC stripping damaged a URL, escaped quotes or backslashes.'
    Assert (($result.profiles | Where-Object name -eq 'Comma').commandline -eq 'tool.exe ",}" ",]"') 'Trailing-comma stripping damaged a string.'
    Assert (-not ($result.profiles | Where-Object name -eq 'Bad cwd').cwd) 'Invalid cwd should be omitted.'
    Assert ($result.warnings.Count -eq 1) 'Invalid cwd should produce one warning.'
    Assert ($result.warnings[0].key -eq 'discovery.invalid_starting_directory' -and $result.warnings[0].args.name -eq 'Bad cwd' -and $result.warnings[0].args.directory -eq (Join-Path $root 'missing')) 'Invalid cwd warnings must preserve the profile name and directory as translation arguments.'
    $again = Discover @($modern)
    Assert (($again.profiles | Where-Object name -eq 'Inherited').id -eq $inherited.id) 'Profile IDs must remain stable.'

    $legacy = Write-Fixture 'legacy.json' @'
{"profiles":[
  {"name":"Ubuntu","source":"Windows.Terminal.Wsl"},
  {"name":"Distro With Spaces","source":"Windows.Terminal.Wsl"},
  {"name":"Unknown Linux","source":"Windows.Terminal.Wsl"},
  {"name":"PowerShell","source":"Windows.Terminal.PowershellCore"},
  {"name":"Azure","source":"Windows.Terminal.Azure"},
  {"name":"VS","source":"Windows.Terminal.VisualStudio"},
  {"name":"Explicit dynamic","source":"Windows.Terminal.Azure","commandline":"explicit.exe --argument"},
  {"name":"WSL directory","source":"Windows.Terminal.Wsl","commandline":"wsl.exe","startingDirectory":"\\\\wsl.localhost\\Ubuntu\\home\\me"},
  {"name":"Missing WSL directory","commandline":"cmd.exe /k missing-share","startingDirectory":"\\\\wsl$\\Missing\\home\\me"},
]}
'@
    $result = Discover @($legacy)
    Assert ($result.profiles.Count -eq 6) 'Legacy dynamic profiles were not resolved/skipped correctly.'
    Assert (($result.profiles | Where-Object name -eq 'Ubuntu').commandline -eq '"C:\WSL Tools\wsl.exe" --distribution "Ubuntu" --cd ~') 'WSL must open home without starting a discovery session.'
    Assert (($result.profiles | Where-Object name -eq 'Distro With Spaces').commandline -eq '"C:\WSL Tools\wsl.exe" --distribution "Distro With Spaces" --cd ~') 'WSL distro arguments need native Windows quoting.'
    Assert (($result.profiles | Where-Object name -eq 'PowerShell').commandline -eq '"C:\PowerShell\pwsh.exe"') 'PowerShell dynamic source did not resolve.'
    Assert (($result.profiles | Where-Object name -eq 'Explicit dynamic').commandline -eq 'explicit.exe --argument') 'Explicit commands take precedence over dynamic sources.'
    Assert (($result.profiles | Where-Object name -eq 'WSL directory').cwd -eq '\\wsl.localhost\Ubuntu\home\me') 'Known WSL UNC cwd must survive without probing a share.'
    Assert ($result.warnings.Count -eq 4) 'Unknown dynamic sources and invalid WSL cwd need warnings.'
    $unresolved = @($result.warnings | Where-Object key -eq 'discovery.unresolved_profile')
    Assert ($unresolved.Count -eq 3 -and $unresolved[0].args.name -eq 'Unknown Linux' -and $unresolved[0].args.source -eq 'Windows.Terminal.Wsl') 'Unresolved profile warnings must retain the name and technical source.'
    $unavailable = @($result.warnings | Where-Object key -eq 'discovery.unavailable_starting_directory')
    Assert ($unavailable.Count -eq 1 -and $unavailable[0].args.name -eq 'Missing WSL directory' -and $unavailable[0].args.directory -eq '\\wsl$\Missing\home\me') 'Unavailable WSL directory warnings must retain the name and unprobed directory.'

    $cwdDynamic = Write-Fixture 'dynamic-cwd.json' '{"profiles":{"defaults":{"name":"Ubuntu","source":"Windows.Terminal.Wsl","startingDirectory":"%TERN_DISCOVERY_TEST_DIRECTORY%"},"list":[{}]}}'
    $result = Discover @($cwdDynamic)
    Assert ($result.profiles[0].commandline.EndsWith('--cd "' + $root + '"')) 'A valid WT cwd must override WSL home.'
    $hiddenDefaults = Write-Fixture 'hidden-defaults.json' '{"profiles":{"defaults":{"hidden":true,"commandline":"cmd.exe"},"list":[{"name":"Hidden inherited"},{"name":"Visible override","hidden":false}]}}'
    $result = Discover @($hiddenDefaults)
    Assert ($result.profiles.Count -eq 1 -and $result.profiles[0].name -eq 'Visible override') 'Hidden defaults must permit an explicit false override.'

    $builtins = Write-Fixture 'builtins.json' '{"profiles":[{"guid":"{61c54bbd-c2c6-5271-96e7-009a87ff44bf}","name":"Renamed Windows shell"},{"guid":"{0caa0dad-35be-5f56-a8ff-afceeeaa6101}","name":"Renamed command prompt"}]}'
    $result = Discover @($builtins)
    Assert ($result.profiles.Count -eq 2 -and $result.warnings.Count -eq 0) 'Built-in Windows Terminal profiles must resolve by GUID even when renamed.'
    Assert (($result.profiles | Where-Object name -eq 'Renamed Windows shell').commandline -like '*powershell.exe"') 'The built-in PowerShell GUID must select Windows PowerShell, not PowerShell Core.'
    Assert (@($result.profiles | Where-Object name_key).Count -eq 0) 'Windows Terminal names must remain user-defined even for built-in shell GUIDs.'
    $invalid = Write-Fixture 'broken.json' '{"profiles": [ /* never closed'
    $missing = Join-Path $root 'absent.json'
    $result = Discover @($invalid, $missing, $legacy)
    Assert ($result.profiles.Count -eq 6 -and $result.warnings.Count -eq 6) 'Broken/missing settings must not block other files.'
    $readFailures = @($result.warnings | Where-Object key -eq 'discovery.cannot_read_settings')
    Assert ($readFailures.Count -eq 2 -and $readFailures[0].args.path -eq $invalid -and $readFailures[1].args.path -eq $missing -and $readFailures[0].args.detail -and $readFailures[1].args.detail) 'Settings errors must preserve the path and raw exception detail for translation.'

    $sentinel = Join-Path $root 'must-not-exist'
    $unsafe = Write-Fixture 'unsafe.json' ('{"profiles":[{"name":"Never run","commandline":' + (ConvertTo-Json -Compress ('powershell.exe -NoProfile -Command "New-Item -ItemType File -Path ''' + $sentinel + '''"')) + '}]}')
    $result = Discover @($unsafe)
    Assert ($result.profiles.Count -eq 1 -and -not (Test-Path -LiteralPath $sentinel)) 'Discovery must never execute a discovered commandline.'

    # Default path discovery remains isolated from the real user configuration.
    $env:LOCALAPPDATA = Join-Path $root 'LocalAppData'
    $locations = @(
        'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json',
        'Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState\settings.json',
        'Microsoft\Windows Terminal\settings.json'
    )
    for ($i = 0; $i -lt $locations.Count; $i++) {
        $target = Join-Path $env:LOCALAPPDATA $locations[$i]
        [void] [System.IO.Directory]::CreateDirectory((Split-Path -Parent $target))
        [System.IO.File]::WriteAllText($target, ('{"profiles":[{"name":"Location ' + $i + '","commandline":"shell.exe ' + $i + '"}]}'), $encoding)
    }
    $result = (& $scriptPath -SkipInstalledDiscovery -WslDistributions @()) | ConvertFrom-Json
    Assert ($result.profiles.Count -eq 3) 'Stable, Preview and unpackaged settings locations must all be discovered.'

    # Dot sourcing permits direct byte-decoder checks, without calling a real WSL installation.
    $null = . $scriptPath -SettingsPath @() -SkipInstalledDiscovery -WslDistributions @()
    $decoded = @(ConvertFrom-WslOutput ([System.Text.Encoding]::Unicode.GetBytes("Ubuntu`r`nDistro With Spaces`r`n")))
    Assert ($decoded.Count -eq 2 -and $decoded[1] -eq 'Distro With Spaces') 'WSL UTF-16LE output decoding failed.'
    $withBom = [byte[]] (@(255, 254) + [System.Text.Encoding]::Unicode.GetBytes("Ubuntu`r`n"))
    $decoded = @(ConvertFrom-WslOutput $withBom)
    Assert ($decoded.Count -eq 1 -and $decoded[0] -eq 'Ubuntu') 'WSL UTF-16 BOM was not removed.'
    $decoded = @(ConvertFrom-WslOutput ($encoding.GetBytes("Ubuntu`nDistro With Spaces`n")))
    Assert ($decoded.Count -eq 2) 'WSL UTF-8 output decoding failed.'
    Assert (@(ConvertFrom-WslOutput ([byte[]] @())).Count -eq 0) 'Empty WSL output must not invent a distro.'
    Assert ((Quote-NativeArgument 'a"b\') -eq '"a\"b\\"') 'Windows native quoting must escape quotes and final backslashes.'

    # Verify the actual Windows PowerShell stdout bytes, not just parsed in-process strings.
    $unicodeName = 'Espa' + [char] 0x00F1 + 'ol ' + [char] 0x4E2D
    $unicodePath = Write-Fixture 'unicode.json' ('{"profiles":[{"name":' + (ConvertTo-Json $unicodeName -Compress) + ',"commandline":"cmd.exe","startingDirectory":"%TERN_DISCOVERY_TEST_DIRECTORY%\\missing"}]}')
    $command = "& '" + $scriptPath.Replace("'", "''") + "' -SettingsPath '" + $unicodePath.Replace("'", "''") + "' -SkipInstalledDiscovery -WslDistributions @()"
    $process = New-Object System.Diagnostics.Process
    try {
        $process.StartInfo = New-Object System.Diagnostics.ProcessStartInfo
        $process.StartInfo.FileName = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
        $process.StartInfo.Arguments = '-NoLogo -NoProfile -NonInteractive -EncodedCommand ' + [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command))
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.RedirectStandardOutput = $true
        $process.StartInfo.RedirectStandardError = $true
        $process.StartInfo.CreateNoWindow = $true
        [void] $process.Start()
        $stderr = $process.StandardError.ReadToEndAsync()
        $buffer = New-Object System.IO.MemoryStream
        try {
            $process.StandardOutput.BaseStream.CopyTo($buffer)
            $raw = $buffer.ToArray()
        } finally { $buffer.Dispose() }
        $process.WaitForExit()
        $errorText = $stderr.GetAwaiter().GetResult()
        Assert ($process.ExitCode -eq 0) ('Windows PowerShell discovery failed: ' + $errorText)
        $result = $encoding.GetString($raw) | ConvertFrom-Json
        Assert ($result.profiles[0].name -eq $unicodeName) 'The stdout JSON protocol must be UTF-8 in PowerShell 5.1.'
        Assert ($result.warnings.Count -eq 1 -and $result.warnings[0].key -eq 'discovery.invalid_starting_directory' -and $result.warnings[0].args.name -eq $unicodeName) 'Warning translation arguments must remain UTF-8 in PowerShell 5.1.'
    } finally { $process.Dispose() }
    # Failed WSL enumeration must still emit one JSON document and keep other installed shells.
    # whoami rejects WSL arguments deterministically without depending on an installed distro.
    $nativeJson = & $scriptPath -SettingsPath @() -WslExecutable "$env:WINDIR\System32\whoami.exe"
    $native = ($nativeJson -join "`n") | ConvertFrom-Json
    Assert (@($native.profiles | Where-Object id -eq 'cmd').Count -eq 1) 'A WSL enumeration failure must not block installed Windows shells.'
    $wslFailures = @($native.warnings | Where-Object key -eq 'discovery.cannot_enumerate_wsl')
    Assert ($wslFailures.Count -eq 1 -and $wslFailures[0].args.detail) 'Failed WSL enumeration must produce valid JSON with raw exception detail for translation.'
    $cmd = $native.profiles | Where-Object id -eq 'cmd'
    Assert ($cmd.name -eq 'Command Prompt' -and $cmd.name_key -eq 'shells.cmd') 'Installed Command Prompt must expose a translation key while retaining its English protocol name.'
    Assert (@($native.profiles | Where-Object { $_.id -ne 'cmd' -and $_.name_key }).Count -eq 0) 'Distribution names and shell brands must not gain translation keys.'
    Write-Output ("PASS: {0} discovery assertions (PowerShell {1})" -f $passed, $PSVersionTable.PSVersion)
} finally {
    $env:TERN_DISCOVERY_TEST_DIRECTORY = $oldDirectory
    $env:TERN_DISCOVERY_TEST_COMMAND = $oldCommand
    $env:LOCALAPPDATA = $oldLocalAppData
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
