local launch = require("./launch")
local commandline = require("./windows-commandline")
local t = tern.i18n.t
local windows = tern.getenv("OS") == "Windows_NT"
local profiles = nil
local loading = false

local showPicker
local discover

local function shellIcon(profile)
	local executable = (commandline.parse(profile.commandline)[1] or ""):gsub("\\", "/"):lower()
	local program = (executable:match("([^/]+)$") or ""):gsub("%.exe$", "")
	if program == "wsl" then
		return "mi-folder-linux"
	elseif program == "pwsh" or program == "powershell" then
		return "mi-powershell"
	elseif program == "cmd" then
		return "mi-console"
	elseif program == "git-bash" or (program == "bash" and (profile.id == "git-bash" or executable:find("/git/", 1, true))) then
		return "mi-git"
	end
	return "terminal"
end

showPicker = function(cx)
	local items = {
		{ label = t("picker.default"), group = "Tern", kind = "default", icon = "terminal" },
	}
	for _, profile in profiles or {} do
		local group = profile.source
		if group:sub(1, 17) == "Windows Terminal:" then
			group = if group:find("WindowsTerminalPreview_", 1, true) then "Windows Terminal Preview" else "Windows Terminal"
		elseif group == "Installed shell" then
			group = t("groups.installed")
		end
		table.insert(items, {
			label = if profile.name_key then t(profile.name_key) else profile.name,
			detail = profile.commandline,
			group = group,
			icon = profile.icon,
			profile = profile,
		})
	end
	table.insert(items, { label = t("picker.refresh"), group = "Multishell", kind = "refresh", icon = "revert" })
	cx:pick({ items = items, placeholder = t("picker.placeholder"), icon = "terminal", action = t("picker.action") }):next(function(item, err, nextCx)
		if err then
			nextCx:toast("error", t("errors.picker"), err)
		elseif item then
			if item.kind == "default" then
				-- A built-in invoked here bypasses the override; no recursion.
				nextCx:command("new_tab")
			elseif item.kind == "refresh" then
				discover(nextCx)
			else
				launch.open(item.profile, nextCx)
			end
		end
	end)
end

discover = function(cx)
	if loading then
		cx:toast("info", t("errors.discovery_loading"))
		return
	end
	loading = true
	local systemRoot = tern.getenv("SystemRoot") or "C:\\Windows"
	local ok, failure = pcall(function()
		tern.process.run({
			systemRoot .. "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe",
			"-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
			"-File", tern.plugin.dir .. "/discover.ps1",
		}, { timeout_ms = 20000 }, function(result, nextCx)
			loading = false
			if result.status ~= 0 then
				nextCx:toast("error", t("errors.discovery"),
					if result.timed_out then t("errors.discovery_timeout") else result.stderr)
				-- Keep the default shell usable even if discovery fails.
				showPicker(nextCx)
				return
			end
			local decoded, catalog = pcall(tern.json.decode, result.stdout)
			if not decoded or type(catalog) ~= "table" or type(catalog.profiles) ~= "table" then
				nextCx:toast("error", t("errors.discovery_catalog"))
				showPicker(nextCx)
				return
			end
			profiles = catalog.profiles
			for _, profile in profiles do
				profile.icon = shellIcon(profile)
			end
			local warnings = catalog.warnings or {}
			if #warnings > 0 then
				local messages = table.create(#warnings)
				for _, warning in warnings do
					local message = t(warning.key, warning.args)
					table.insert(messages, message)
					tern.log.warn(message)
				end
				nextCx:toast("warning", t("errors.discovery_partial"), table.concat(messages, "\n"))
			end
			showPicker(nextCx)
		end)
	end)
	if not ok then
		loading = false
		cx:toast("error", t("errors.discovery_start"), tostring(failure))
		showPicker(cx)
	end
end

local function open(cx)
	if profiles then
		showPicker(cx)
	else
		discover(cx)
	end
end

local function registerCommands()
	tern.command({
		id = "open",
		title = t("commands.open"),
		icon = "terminal",
		group = "Multishell",
		available = function() return windows end,
		run = open,
	})

	tern.command({
		id = "refresh",
		title = t("commands.refresh"),
		icon = "revert",
		group = "Multishell",
		available = function() return windows end,
		run = discover,
	})
end

registerCommands()
tern.on("locale", registerCommands)

tern.override("new_tab", function(cx)
	if not windows then
		return false
	end
	open(cx)
	return true
end)
