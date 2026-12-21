local tern = require("tern")
local windows = require("./windows-commandline")
local t = tern.i18n.t

local PREFIX = "__TERN_MULTISHELL_V1_"

local function open(profile, cx)
	local argv = windows.parse(profile.commandline)
	if not argv[1] or argv[1] == "" or profile.commandline:find("\0", 1, true) then
		cx:toast("error", t("launch.open_failed"), t("launch.invalid_commandline"))
		return nil, "invalid commandline"
	end
	-- The marker is data only: no shell ever evaluates the profile command line.
	local marker = PREFIX .. tern.base64.encode(tern.json.encode({ argv = argv }), { url = true })
	-- Do not submit a marker to any shell unless our local spawn hook is ready.
	local request = cx.hosts:send("local", { op = "launch_ready", version = 1 })
	request:next(function(result, err, nextCx)
		if err or type(result) ~= "table" or result.version ~= 1 then
			nextCx:toast("error", t("launch.open_failed"), err or t("launch.host_not_ready"))
			return
		end
		local pane = nextCx.hosts:terminal("local", { command = marker, cwd = profile.cwd })
		local tab = nextCx.session:tab_of(pane)
		if tab then
			nextCx.layout:name_tab(tab, profile.name)
		end
		nextCx.hosts:send("local", { op = "launch_saved", version = 1 }):next(function(_, saveErr, saveCx)
			if saveErr then
				saveCx:toast("error", t("launch.save_failed"), saveErr)
			end
		end)
	end)
	return request
end

return { open = open }
