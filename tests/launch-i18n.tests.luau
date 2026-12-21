local windows = require("../windows-commandline")
local makeTranslator = require("./i18n-test")
local passed = 0
local function check(value, message)
	assert(value, message)
	passed += 1
end

for _, locale in { "es_ES", "en_US" } do
	local spanish = locale == "es_ES"
	local state = { toasts = {}, opened = 0 }
	local api = {
		i18n = { t = makeTranslator(localeCatalogs, function() return locale end) },
		json = { encode = function() return "snapshot" end },
		base64 = { encode = function() return "encoded" end },
	}
	local cx = {
		hosts = {
			send = function(_, _, request)
				return { next = function(_, callback) state[request.op] = callback end }
			end,
			terminal = function()
				state.opened += 1
				return 1
			end,
		},
		session = { tab_of = function() return 2 end },
		layout = { name_tab = function() end },
		toast = function(_, level, text, sub)
			table.insert(state.toasts, { level = level, text = text, sub = sub })
		end,
	}
	local entry = assert(loadstring(launchSource, "launch.luau"))
	setfenv(entry, setmetatable({ require = function(path)
		if path == "tern" then return api end
		assert(path == "./windows-commandline")
		return windows
	end }, { __index = getfenv() }))
	local launch = entry()
	launch.open({ name = "Invalid profile", commandline = '""' }, cx)
	check(state.toasts[1].text == (if spanish then "No se ha podido abrir el perfil" else "Could not open the profile"), "Invalid profile heading must follow " .. locale)
	check(state.toasts[1].sub == (if spanish then "La línea de comandos de Windows no es válida." else "The Windows command line is invalid."), "Invalid profile detail must follow " .. locale)
	check(state.opened == 0, "Invalid command lines must not open a terminal")

	launch.open({ name = "Example", commandline = "cmd.exe" }, cx)
	state.launch_ready({}, nil, cx)
	check(state.toasts[2].sub == (if spanish then "El módulo local de Multishell no está listo." else "The local Multishell module is not ready."), "An unavailable host must explain the failure in " .. locale)
	check(state.opened == 0, "A missing host hook must not execute a launch marker")

	launch.open({ name = "Example", commandline = "cmd.exe" }, cx)
	state.launch_ready({ version = 1 }, nil, cx)
	state.launch_saved(nil, "disk full", cx)
	check(state.toasts[3].text == (if spanish then "No se ha podido guardar la shell de esta pestaña" else "Could not save this tab's shell"), "Persistence failure must follow " .. locale)
	check(state.toasts[3].sub == "disk full", "Native diagnostic details must be retained")
end
print("PASS: " .. passed .. " bilingual launch-error assertions")
