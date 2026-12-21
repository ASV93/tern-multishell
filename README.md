# Tern Multishell

A native shell picker for Tern 1.0.1 on Windows. Open installed shells and Windows Terminal profiles in separate tabs without changing Tern's default shell.

![Multishell picker showing Windows shells and WSL distributions in Tern](docs/shell-picker.png)

## Requirements

- Windows with Tern 1.0.1.
- Windows PowerShell 5.1, included with Windows.

PowerShell 7, Git Bash, and WSL are optional. The plugin does not need Node.js or Python.

## Install

After the repository is published on GitHub, install it with:

```powershell
tern plugin install github.com/ASV93/tern-multishell
```

To install a local checkout:

```powershell
tern plugin install .
```

For development, link the checkout instead:

```powershell
tern plugin link .
```

A linked plugin reloads when its files change, so keep the checkout in place. Run `tern plugin list` to see its status. If the picker does not appear after installation, close and reopen the Tern window.

## Use

Click the **+** button or open the Multishell command in Tern's command palette. Type to filter the list, press Enter to open a profile, or press Escape to cancel. The first entry opens Tern's default shell.

The picker uses Tern's built-in PowerShell, console, and Git icons. WSL uses the Linux folder icon with Tux; other shells use the terminal icon. Choose **Refresh shells** to reread installed shells and Windows Terminal settings. Discovery runs the first time you open the picker and stays cached until you refresh or reload the plugin.

### Languages

The interface follows Tern's language setting. It includes US English and Spanish from Spain, with English as the fallback. There is no separate plugin language setting.

Tern's SDK normalizes underscores to hyphens and falls back to the parent language, so `en-US`, `en_US`, and `en` use the English catalog; `es-ES`, `es_ES`, and `es` use the Spanish catalog. The catalogs are `locales/en.json` and `locales/es.json`. Profile names from Windows Terminal and WSL distribution names stay unchanged.

The command palette lists these commands under Multishell:

| English (US) | Español (España) |
| --- | --- |
| New tab with another shell… | Nueva pestaña con otra shell… |
| Refresh Windows and Windows Terminal shells | Actualizar shells de Windows y Windows Terminal |

The picker's refresh entry is **Refresh shells** in English and **Actualizar shells** in Spanish.

## Profile discovery

The plugin discovers:

- Command Prompt, Windows PowerShell, PowerShell 7, and Git Bash when installed.
- Distributions reported by `wsl.exe --list --quiet`, opened in their Linux home directory by default.
- Windows Terminal stable, Preview, and unpackaged profiles in the usual `%LOCALAPPDATA%` locations.

Windows Terminal settings may contain comments and trailing commas. The importer respects `profiles.defaults`, hidden profiles, command arguments, `%ENV%` variables, and valid starting directories. Profiles with different commands remain separate.

Dynamic WSL and PowerShell profiles are resolved when the corresponding installation can be identified. Other dynamic profiles, including Azure Cloud Shell and Visual Studio, need an explicit `commandline`. Unresolved profiles and damaged settings files produce warnings without blocking discovery of other shells. Windows Terminal colors, fonts, icons, and other visual settings are not imported.

## Persistence and security

The plugin stores each selected tab's executable and arguments in Tern's local plugin storage. Its local host module restores them after a daemon restart, even if the original Windows Terminal profile has been removed. Keep the plugin enabled for argument restoration. Tern restores the tab's working directory and name.

A cold restart launches a new shell process. It does not preserve running commands, shell variables, or child processes. Reopening a window while the daemon is still running is a different case: Tern keeps those processes alive.

Discovery reads local settings and enumerates installed shells; it does not execute imported profile command lines. Selecting a profile executes its command locally. Only use profiles you trust. Executables, arguments, working directories, and diagnostic messages can contain private paths or credentials. Avoid putting secrets in profile arguments, and do not publish Tern's runtime storage, settings, logs, or test captures. The source repository contains no credentials or personal shell configuration.

If you manually delete Tern's saved session state, also remove `plugin-data/multishell/kv.json` inside Tern's configuration directory while Tern is closed. This discards old pane identifiers.

## Known limitations

- Shell launching is local and Windows-only. Other platforms keep Tern's normal new-tab behavior.
- Dynamic profiles without a resolvable command are skipped as described above.
- Tern may still show its close warning for tabs opened by Multishell. This known behavior is unchanged.

## Development

Use the portable [Luau CLI](https://github.com/luau-lang/luau/releases), with `luau.exe` and `luau-compile.exe` in the same directory. With that directory on `PATH`, run the focused compilation and unit checks from the checkout:

```powershell
powershell -NoProfile -File .\tests\run.ps1
```

To use a different installation, pass its `luau.exe` path with `-Luau`.

The optional integration check opens an isolated Tern window and daemon, restarts them, and checks arguments, working directory, and tab name. It also checks WSL if a distribution is installed. It does not change your normal Tern configuration. Keep its artifacts outside a linked checkout to avoid triggering plugin reloads:

```powershell
$workRoot = Join-Path $env:TEMP 'tern-multishell-tests'
powershell -NoProfile -File .\tests\persistence.ps1 -WorkRoot $workRoot
```

The test prints its artifact directory. Remove that directory when you no longer need its logs and captures. Without `-WorkRoot`, it uses the ignored `.test-persistence/` directory in the checkout.

## Uninstall

For an installed copy:

```powershell
tern plugin remove multishell
```

For a linked checkout:

```powershell
tern plugin unlink multishell
```

You can also disable Multishell in Tern's plugin settings to restore the normal new-tab behavior.

## License

[MIT](LICENSE)
