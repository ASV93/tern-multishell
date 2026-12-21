-- Prepended with windowSource by run.ps1; execute the actual entry in an isolated API environment.
local commandline = require("../windows-commandline")
local makeTranslator = require("./i18n-test")
local count = 0
local function check(value, message)
	assert(value, message)
	count += 1
end

local function setup(isWindows, locale)
	local state = { commands = {}, launches = {}, picks = {}, toasts = {}, processes = {}, defaults = 0, events = {}, locale = locale or "es-ES" }
	local cx = {}
	function cx:toast(level, text, sub) table.insert(state.toasts, { level = level, text = text, sub = sub }) end
	function cx:command(id)
		assert(id == "new_tab")
		state.defaults += 1
	end
	function cx:pick(options)
		local pick = { items = options.items, placeholder = options.placeholder, action = options.action }
		table.insert(state.picks, pick)
		return { next = function(_, callback) pick.callback = callback end }
	end
	local api = {
		getenv = function(name)
			if name == "OS" then return if isWindows then "Windows_NT" else "Linux" end
			return nil
		end,
		plugin = { dir = "F:/plugin with spaces" },
		i18n = { t = makeTranslator(localeCatalogs, function() return state.locale end) },
		on = function(name, callback) state.events[name] = callback end,
		log = { warn = function() end },
		json = { decode = function(text)
			if text == "invalid" then error("invalid JSON") end
			return state.catalog
		end },
		process = { run = function(argv, options, callback)
			if state.spawnFailure then error("Access denied") end
			table.insert(state.processes, { argv = argv, options = options, callback = callback })
		end },
		command = function(def) state.commands[def.id] = def end,
		override = function(id, fn) assert(id == "new_tab"); state.override = fn end,
	}
	local entry = assert(loadstring(windowSource, "window.luau"))
	setfenv(entry, setmetatable({ tern = api, require = function(path)
		if path == "./windows-commandline" then return commandline end
		assert(path == "./launch")
		return { open = function(profile) table.insert(state.launches, profile) end }
	end }, { __index = getfenv() }))
	entry()
	function state:finish(catalog, status, stdout)
		self.catalog = catalog
		self.processes[#self.processes].callback({ status = status or 0, stdout = stdout or "valid", stderr = "failed", timed_out = false }, cx)
	end
	function state:choose(index)
		local pick = self.picks[#self.picks]
		pick.callback(if index then pick.items[index] else nil, nil, cx)
	end
	function state:changeLocale(locale)
		local previous = self.locale
		self.locale = locale
		self.events.locale({ locale = locale, prev = previous }, cx)
	end
	return state, cx
end

local profile = { name = "Ubuntu", commandline = '"C:\\Windows\\System32\\wsl.exe" --distribution Ubuntu --cd ~', source = "Windows Terminal: C:\\Users\\someone\\AppData\\Local\\Packages\\Microsoft.WindowsTerminal_8wekyb3d8bbwe\\LocalState\\settings.json" }
local state, cx = setup(true)
check(state.override(cx), "The new-tab button must open the selector on Windows")
state:finish({ profiles = { profile }, warnings = {} })
check(state.picks[1].items[2].group == "Windows Terminal", "A long settings path must not overflow the picker group heading")
state:choose(nil)
check(state.defaults == 0 and #state.launches == 0, "Escape must not create any tab")
state.override(cx)
state:choose(1)
check(state.defaults == 1, "Choosing the default must open the real default shell without recursion")
state.override(cx)
state:choose(2)
check(state.launches[1].commandline == profile.commandline, "The selected WSL distribution and home arguments must be preserved")
check(#state.processes == 1, "Opening cached profiles must not rerun discovery")

state.override(cx)
state:choose(3) -- refresh
state:finish(nil, 1)
check(state.toasts[#state.toasts].level == "error", "Failed refresh must report the discovery failure")
state:choose(2)
check(#state.launches == 2, "A failed refresh must not discard the usable previous catalog")
state.commands.refresh.run(cx)
local updated = { name = "Debian", commandline = "wsl.exe -d Debian --cd ~", source = "WSL" }
state:finish({ profiles = { updated }, warnings = {} })
state:choose(2)
check(state.launches[3].name == "Debian", "A successful refresh must replace stale choices")

state, cx = setup(true)
state.override(cx)
state.override(cx)
check(#state.processes == 1, "Repeated new-tab requests during discovery must not launch duplicate searches")
state:finish(nil, 0, "invalid")
state:choose(1)
check(state.defaults == 1, "Malformed discovery output must leave the default shell accessible")
state.commands.refresh.run(cx)
state:finish({ profiles = {}, warnings = {} })
check(#state.picks[#state.picks].items == 2, "An empty catalog must still offer the default and refresh")

state, cx = setup(true)
state.spawnFailure = true
state.override(cx)
state:choose(1)
check(state.defaults == 1, "A PowerShell spawn failure must not block opening the default shell")
state.spawnFailure = false
state.commands.refresh.run(cx)
state:finish({ profiles = { profile }, warnings = {} })
state:choose(2)
check(#state.launches == 1, "A spawn failure must not leave the selector stuck in loading state")

-- Choose by executable, not by a possibly misleading profile name or a word in its arguments.
state, cx = setup(true)
state.override(cx)
state:finish({ profiles = {
	{ name = "Renamed Linux profile", commandline = [["C:\Windows\System32\WSL.EXE" -d Ubuntu --cd ~]], source = "WSL" },
	{ name = "Ubuntu", commandline = [["C:\Program Files\PowerShell\7\pwsh.exe" -NoExit -Command "echo wsl.exe"]], source = "Installed shell" },
	{ name = "Windows PS", commandline = "powershell.exe", source = "Installed shell" },
	{ name = "Console", commandline = "cmd.exe /K init.cmd", source = "Installed shell" },
	{ name = "Git", commandline = [["D:\Apps\Git\bin\bash.exe" --login -i]], source = "Installed shell" },
	{ name = "Bash", commandline = [["D:\Other\bash.exe" -i]], source = "Installed shell" },
	{ name = "Custom shell", commandline = "custom.exe --name powershell", source = "Installed shell" },
	{ name = "Invalid executable", commandline = '""', source = "Installed shell" },
}, warnings = {} })
local choices = state.picks[1].items
check(choices[1].icon == "terminal" and choices[#choices].icon == "revert", "Default and refresh options must not fall back to puzzle icons")
check(choices[2].icon == "mi-folder-linux", "Renaming a WSL profile must not lose its included Linux icon")
check(choices[3].icon == "mi-powershell" and choices[4].icon == "mi-powershell", "Both PowerShell executables must use their included icon regardless of profile names or arguments")
check(choices[5].icon == "mi-console", "CMD must use the included console icon")
check(choices[6].icon == "mi-git" and choices[7].icon == "terminal", "Git Bash must be distinguished from an unrelated bash installation")
check(choices[8].icon == "terminal" and choices[9].icon == "terminal", "Unknown or invalid executables must retain an accessible generic icon")
state, cx = setup(false)
check(not state.override(cx) and not state.commands.open.available(cx), "Other platforms must keep their native new-tab behavior")
check(#state.processes == 0, "Non-Windows must not start Windows discovery")
for _, locale in { "es_ES", "es-ES", "es", "en_US", "en-US", "en", "fr-FR" } do
	local spanish = locale:sub(1, 2) == "es"
	state, cx = setup(true, locale)
	check(state.commands.open.title == (if spanish then "Nueva pestaña con otra shell…" else "New tab with another shell…"), "Palette title must follow " .. locale)
	state.override(cx)
	state:finish({
		profiles = {
			{ name = "Command Prompt", name_key = "shells.cmd", commandline = "cmd.exe", source = "Installed shell" },
			{ name = "Mi perfil personal", commandline = "cmd.exe /K custom.cmd", source = "Windows Terminal: example/settings.json" },
		},
		warnings = {
			{ key = "discovery.invalid_starting_directory", args = { name = "Example", directory = [[X:\missing]] } },
		},
	})
	local pick = state.picks[1]
	check(pick.items[1].label == (if spanish then "Shell predeterminada de Tern" else "Tern default shell"), "Default choice must follow " .. locale)
	check(pick.items[2].label == (if spanish then "Símbolo del sistema" else "Command Prompt"), "Generated shell names must follow " .. locale)
	check(pick.items[3].label == "Mi perfil personal", "User-defined profile names must not be translated")
	check(pick.items[2].group == (if spanish then "Shells instaladas" else "Installed shells"), "Installed-shell group must follow " .. locale)
	check(pick.placeholder == (if spanish then "Abrir una pestaña con…" else "Open a tab with…"), "Picker placeholder must follow " .. locale)
	check(state.toasts[1].text == (if spanish then "No se han podido importar algunos perfiles" else "Some profiles could not be imported"), "Discovery warning heading must follow " .. locale)
	check(state.toasts[1].sub:find([[X:\missing]], 1, true) ~= nil and not state.toasts[1].sub:find("discovery.", 1, true), "Discovery warning must interpolate its path instead of showing the message key")
	state:changeLocale(if spanish then "en_US" else "es_ES")
	check(state.commands.open.title == (if spanish then "New tab with another shell…" else "Nueva pestaña con otra shell…"), "Changing Tern's language must refresh palette labels")
	state.override(cx)
	check(state.picks[2].items[2].label == (if spanish then "Command Prompt" else "Símbolo del sistema"), "Cached profiles must use the new language")
	check(#state.processes == 1, "Changing language must not require rediscovering shells")
end
print("PASS: " .. count .. " picker edge-case assertions")
