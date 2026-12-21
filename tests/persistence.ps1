param(
    [string]$Tern = 'tern',
    [string]$WorkRoot = (Join-Path (Split-Path $PSScriptRoot -Parent) '.test-persistence'),
    [switch]$KeepRunning
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$root = Join-Path $WorkRoot ([Guid]::NewGuid().ToString('N'))
$config = Join-Path $root 'config'
$plugin = Join-Path $config 'plugins/multishell'
$cwd = Join-Path $root 'working directory con espacios'
$socket = '\\.\pipe\tern-multishell-test-' + (Split-Path $root -Leaf)
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$listener.Start()
$endpoint = [string] $listener.LocalEndpoint.Port
$listener.Stop()
$variables = @('TERN_CONFIG_DIR','TERN_DAEMON_SOCKET','TERN_PANE_SOCKET','TERN_WINDOW_SOCKET','TERN_PANE','TERN_WINDOW_KEY','MULTISHELL_TEST_CWD','MULTISHELL_TEST_WSL_DISTRO','STENCIL_LOG_DIR')
$previous = @{}
foreach ($name in $variables) { $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
$daemon = $null
$window = $null
$success = $false
function Invoke-Tern {
    param([string[]]$Arguments)
    $text = & $Tern @Arguments 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "tern $($Arguments -join ' ') failed: $text" }
    return $text
}
function Await-Condition {
    param([scriptblock]$Condition, [string]$Description)
    $deadline = [DateTime]::UtcNow.AddSeconds(25)
    do {
        if (& $Condition) { return }
        Start-Sleep -Milliseconds 150
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Timed out: $Description. Artifacts: $root"
}
function Start-TestProcesses {
    param([string]$Phase)
    $script:daemon = Start-Process -FilePath $Tern -ArgumentList @('daemon','--socket', ('"' + $socket + '"')) -PassThru -RedirectStandardOutput (Join-Path $root "$Phase-daemon.out") -RedirectStandardError (Join-Path $root "$Phase-daemon.err")
    $script:window = Start-Process -FilePath $Tern -ArgumentList @('--control',$endpoint,'--dir', ('"' + $cwd + '"')) -PassThru -RedirectStandardOutput (Join-Path $root "$Phase-window.out") -RedirectStandardError (Join-Path $root "$Phase-window.err")
    Await-Condition {
        if ($script:window.HasExited) { throw "Isolated window exited: $($script:window.ExitCode)" }
        if ($script:daemon.HasExited) { throw "Isolated daemon exited: $($script:daemon.ExitCode)" }
        try { $null = Invoke-Tern @('ctl','--control',$endpoint,'state'); return $true } catch { return $false }
    } 'isolated native window control endpoint'
}
function Stop-TestProcesses {
    # Tern may relaunch its native window or daemon. Match our unique test id,
    # not only the original launcher PIDs, and stop windows before daemons.
    $identity = Split-Path $root -Leaf
    foreach ($daemonPhase in @($false, $true)) {
        $owned = Get-CimInstance Win32_Process | Where-Object {
            $_.Name -eq 'tern.exe' -and $_.CommandLine.Contains($identity) -and
            (($_.CommandLine -match '\sdaemon\s') -eq $daemonPhase)
        }
        foreach ($process in $owned) {
            $handle = Get-Process -Id $process.ProcessId -ErrorAction SilentlyContinue
            if ($handle) {
                Stop-Process -Id $handle.Id -Force -ErrorAction SilentlyContinue
                $handle.WaitForExit()
            }
        }
    }
}
try {
    $null = New-Item -ItemType Directory -Force $plugin, $cwd
    foreach ($file in @('plugin.toml','window.luau','launch.luau','host.luau','spawn-profile.luau','windows-commandline.luau','discover.ps1')) {
        Copy-Item (Join-Path $repo $file) (Join-Path $plugin $file)
    }
    Copy-Item (Join-Path $repo 'locales') (Join-Path $plugin 'locales') -Recurse
    $fixture = @'

local persistenceTern = require("tern")
local persistenceLaunch = require("./launch")
persistenceTern.command({
    id = "persistence_test",
    title = "Isolated persistence test",
    run = function(cx)
        persistenceLaunch.open({
            name = "Multishell persistence test",
            cwd = persistenceTern.getenv("MULTISHELL_TEST_CWD"),
            commandline = [[powershell.exe -NoLogo -NoProfile -NoExit -Command "[Console]::WriteLine('MULTISHELL_TEST_START:'+[DateTime]::UtcNow.Ticks); [Console]::WriteLine('MULTISHELL_TEST_CWD:'+(Get-Location).Path)"]],
        }, cx)
    end,
})
persistenceTern.command({
    id = "persistence_wsl",
    title = "Isolated WSL persistence test",
    run = function(cx)
        local distro = persistenceTern.getenv("MULTISHELL_TEST_WSL_DISTRO")
        assert(distro and not distro:find('"', 1, true), "No test WSL distribution")
        persistenceLaunch.open({
            name = "Multishell WSL persistence test",
            commandline = 'wsl.exe --distribution "' .. distro .. [[" --cd ~ --exec sh -lc "printf 'MULTISHELL_WSL_START:'; date +%s%N; printf 'MULTISHELL_WSL_CWD:'; pwd; printf 'MULTISHELL_WSL_HOME:'; printenv HOME; printf 'MULTISHELL_WSL_DISTRO:'; printenv WSL_DISTRO_NAME; exec sh -i"]],
        }, cx)
    end,
})
'@
    [IO.File]::AppendAllText((Join-Path $plugin 'window.luau'), $fixture, [Text.UTF8Encoding]::new($false))
    $env:TERN_CONFIG_DIR = $config
    $env:TERN_DAEMON_SOCKET = $socket
    $env:TERN_PANE_SOCKET = $socket
    $env:TERN_WINDOW_SOCKET = ''
    $env:TERN_PANE = ''
    $env:TERN_WINDOW_KEY = ''
    $env:MULTISHELL_TEST_CWD = $cwd
    $env:STENCIL_LOG_DIR = Join-Path $root 'logs'
    $distro = $null
    if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
        $wsl = [Diagnostics.Process]::new()
        $wsl.StartInfo = [Diagnostics.ProcessStartInfo]::new('wsl.exe', '--list --quiet')
        $wsl.StartInfo.UseShellExecute = $false
        $wsl.StartInfo.RedirectStandardOutput = $true
        $wsl.StartInfo.RedirectStandardError = $true
        $null = $wsl.Start()
        $stdout = $wsl.StandardOutput.ReadToEndAsync()
        $stderr = $wsl.StandardError.ReadToEndAsync()
        if ($wsl.WaitForExit(5000)) {
            if ($wsl.ExitCode -eq 0) {
                $distro = (($stdout.Result -replace "`0", '') -split "[`r`n]+" | Where-Object { $_.Trim() } | Select-Object -First 1)
            }
        } else {
            $wsl.Kill()
            $wsl.WaitForExit()
        }
        $wsl.Dispose()
    }
    $env:MULTISHELL_TEST_WSL_DISTRO = $distro
    Start-TestProcesses 'before'
    $null = Invoke-Tern @('plugin','reload','multishell','--json')
    $null = Invoke-Tern @('ctl','--control',$endpoint,'plugins','run','plugin.multishell.persistence_test')
    $script:before = ''
    Await-Condition {
        try { $script:before = Invoke-Tern @('capture','@focused','--scrollback'); return $script:before -match 'MULTISHELL_TEST_START:(\d+)' } catch { return $false }
    } 'first profile launch token'
    $pidsBefore = [regex]::Matches($script:before, 'MULTISHELL_TEST_START:(\d+)')
    $firstPid = $pidsBefore[$pidsBefore.Count - 1].Groups[1].Value
    if (-not $script:before.Contains('MULTISHELL_TEST_CWD:' + $cwd)) { throw 'Initial profile cwd did not reach the shell' }
    $script:before | Set-Content (Join-Path $root 'before.capture.txt')
    $beforeInspect = Invoke-Tern @('inspect','--json')
    $beforeInspect | Set-Content (Join-Path $root 'before.inspect.json')
    if (-not $beforeInspect.Contains('Multishell persistence test')) { throw 'Initial tab name missing' }
    $wslStart = $null
    $wslHome = $null
    if ($distro) {
        $null = Invoke-Tern @('ctl','--control',$endpoint,'plugins','run','plugin.multishell.persistence_wsl')
        $script:wslBefore = ''
        Await-Condition {
            try {
                $script:wslBefore = Invoke-Tern @('capture','@focused','--scrollback')
                return $script:wslBefore -match 'MULTISHELL_WSL_START:(\d+)' -and $script:wslBefore -match 'MULTISHELL_WSL_CWD:(/[^\r\n]+)'
            } catch { return $false }
        } 'WSL distribution launch and Linux home'
        $wslStart = [regex]::Matches($script:wslBefore, 'MULTISHELL_WSL_START:(\d+)') | Select-Object -Last 1
        $wslStart = $wslStart.Groups[1].Value
        $wslHome = [regex]::Match($script:wslBefore, 'MULTISHELL_WSL_CWD:(/[^\r\n]+)').Groups[1].Value.Trim()
        $reportedHome = [regex]::Match($script:wslBefore, 'MULTISHELL_WSL_HOME:(/[^\r\n]+)').Groups[1].Value.Trim()
        if ($wslHome -ne $reportedHome) { throw 'WSL profile did not start in Linux home' }
        if (-not $script:wslBefore.Contains('MULTISHELL_WSL_DISTRO:' + $distro)) { throw 'WSL selected distribution mismatch' }
        $script:wslBefore | Set-Content (Join-Path $root 'wsl-before.capture.txt')
        $null = Invoke-Tern @('ctl','--control',$endpoint,'tab','2')
    } else {
        Write-Output 'SKIP WSL: no installed distribution reported within 5 seconds.'
    }
    Await-Condition { @(Get-ChildItem $config -Filter '*.state' -ErrorAction SilentlyContinue).Count -gt 0 } 'daemon state snapshot'
    # Let the incremental pane shard include the new pane and its latest structure.
    $null = Invoke-Tern @('ctl','--control',$endpoint,'wait','1500')
    Start-Sleep -Milliseconds 1500
    Stop-TestProcesses
    Start-TestProcesses 'after'
    $null = Invoke-Tern @('ctl','--control',$endpoint,'tab','2')
    $script:after = ''
    Await-Condition {
        try {
            $script:after = Invoke-Tern @('capture','@focused','--scrollback')
            $ids = [regex]::Matches($script:after, 'MULTISHELL_TEST_START:(\d+)')
            return $ids.Count -gt 0 -and $ids[$ids.Count - 1].Groups[1].Value -ne $firstPid
        } catch { return $false }
    } 'restored profile arguments executing in a new shell process'
    if (-not $script:after.Contains('MULTISHELL_TEST_CWD:' + $cwd)) { throw 'Restored profile cwd missing' }
    $script:after | Set-Content (Join-Path $root 'after.capture.txt')
    $afterInspect = Invoke-Tern @('inspect','--json')
    $afterInspect | Set-Content (Join-Path $root 'after.inspect.json')
    if (-not $afterInspect.Contains('Multishell persistence test')) { throw 'Restored tab name missing' }
    if ($distro) {
        $null = Invoke-Tern @('ctl','--control',$endpoint,'tab','3')
        $script:wslAfter = ''
        Await-Condition {
            try {
                $script:wslAfter = Invoke-Tern @('capture','@focused','--scrollback')
                $starts = [regex]::Matches($script:wslAfter, 'MULTISHELL_WSL_START:(\d+)')
                return $starts.Count -gt 0 -and $starts[$starts.Count - 1].Groups[1].Value -ne $wslStart
            } catch { return $false }
        } 'cold-restored WSL profile arguments executing again'
        if (-not $script:wslAfter.Contains('MULTISHELL_WSL_CWD:' + $wslHome)) { throw 'Restored WSL home missing' }
        if (-not $script:wslAfter.Contains('MULTISHELL_WSL_DISTRO:' + $distro)) { throw 'Restored WSL distribution mismatch' }
        $script:wslAfter | Set-Content (Join-Path $root 'wsl-after.capture.txt')
        $wslInspect = Invoke-Tern @('inspect','--json')
        if (-not $wslInspect.Contains('Multishell WSL persistence test')) { throw 'Restored WSL tab name missing' }
        Write-Output "PASS WSL: distribution $distro, home $wslHome, fresh execution after daemon restart."
    }
    $success = $true
    Write-Output "PASS: real isolated daemon restored profile arguments, cwd and name. Artifacts: $root"
    if ($KeepRunning) {
        Write-Output "Control: $endpoint; TERN_CONFIG_DIR=$config; TERN_DAEMON_SOCKET=$socket; daemon PID=$($daemon.Id); window PID=$($window.Id)"
    }
} finally {
    if (-not $success -and $script:before) {
        [IO.File]::WriteAllText((Join-Path $root 'failed-before.capture.txt'), $script:before)
    }
    if (-not $success -and $script:after) {
        [IO.File]::WriteAllText((Join-Path $root 'failed-after.capture.txt'), $script:after)
    }
    if (-not ($success -and $KeepRunning)) { Stop-TestProcesses }
    foreach ($name in $variables) { [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process') }
}
