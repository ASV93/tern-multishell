[CmdletBinding()]
param([string] $Luau = 'luau')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$luauCommand = (Get-Command $Luau -ErrorAction Stop).Source
$compiler = Join-Path (Split-Path -Parent $luauCommand) 'luau-compile.exe'

function ConvertTo-Luau($Value) {
    if ($Value -is [string]) {
        return '"' + $Value.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t') + '"'
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $parts = foreach ($property in $Value.PSObject.Properties) {
            '[' + (ConvertTo-Luau $property.Name) + ']=' + (ConvertTo-Luau $property.Value)
        }
        return '{' + ($parts -join ',') + '}'
    }
    throw 'Locale test catalogs must contain only objects and strings.'
}
function Get-Messages($Value, [string] $Prefix = '') {
    $messages = @{}
    foreach ($property in $Value.PSObject.Properties) {
        $key = if ($Prefix) { $Prefix + '.' + $property.Name } else { $property.Name }
        if ($property.Value -is [string]) {
            if (-not $property.Value) { throw "Empty translation: $key" }
            $messages[$key] = $property.Value
        } else {
            $children = Get-Messages $property.Value $key
            foreach ($child in $children.Keys) { $messages[$child] = $children[$child] }
        }
    }
    return $messages
}

$en = [IO.File]::ReadAllText((Join-Path $root 'locales/en.json')) | ConvertFrom-Json
$es = [IO.File]::ReadAllText((Join-Path $root 'locales/es.json')) | ConvertFrom-Json
$english = Get-Messages $en
$spanish = Get-Messages $es
if (@(Compare-Object @($english.Keys) @($spanish.Keys)).Count) { throw 'English and Spanish translation keys differ.' }
foreach ($key in $english.Keys) {
    $enArgs = @([regex]::Matches($english[$key], '\{(\w+)\}') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    $esArgs = @([regex]::Matches($spanish[$key], '\{(\w+)\}') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    if (($enArgs -join ',') -ne ($esArgs -join ',')) { throw "Translation placeholders differ: $key" }
}
Write-Output ("PASS: {0} matching English/Spanish messages and placeholders" -f $english.Count)

& $compiler --null (Join-Path $root 'window.luau') (Join-Path $root 'host.luau') (Join-Path $root 'launch.luau') (Join-Path $root 'spawn-profile.luau') (Join-Path $root 'windows-commandline.luau')
if ($LASTEXITCODE -ne 0) { throw 'Luau compilation failed.' }
& (Join-Path $PSScriptRoot 'discover.tests.ps1')
& $luauCommand (Join-Path $PSScriptRoot 'launch.tests.luau')
if ($LASTEXITCODE -ne 0) { throw 'Launch/persistence unit tests failed.' }

# Luau CLI intentionally has no filesystem API. Supply actual catalogs and sources to isolated test entries.
$prefix = 'local localeCatalogs = {en=' + (ConvertTo-Luau $en) + ',es=' + (ConvertTo-Luau $es) + '}' + "`n"
$prefix += 'local windowSource = ' + (ConvertTo-Luau ([IO.File]::ReadAllText((Join-Path $root 'window.luau')))) + "`n"
$prefix += 'local launchSource = ' + (ConvertTo-Luau ([IO.File]::ReadAllText((Join-Path $root 'launch.luau')))) + "`n"
foreach ($test in @('window.tests.luau', 'launch-i18n.tests.luau')) {
    $runner = Join-Path $PSScriptRoot ('.test-' + [guid]::NewGuid().ToString('N') + '.luau')
    try {
        $text = $prefix + [IO.File]::ReadAllText((Join-Path $PSScriptRoot $test))
        [IO.File]::WriteAllText($runner, $text, (New-Object Text.UTF8Encoding($false)))
        & $luauCommand $runner
        if ($LASTEXITCODE -ne 0) { throw "Luau test failed: $test" }
    } finally {
        if (Test-Path -LiteralPath $runner) { Remove-Item -LiteralPath $runner -Force }
    }
}
