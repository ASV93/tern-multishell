local windows = require("../windows-commandline")
local profiles = require("../spawn-profile")

local function equal(actual, expected)
	assert(#actual == #expected, `argument count: {#actual} vs {#expected}`)
	for i, value in expected do
		assert(actual[i] == value, `argument {i}: {actual[i]} vs {value}`)
	end
end

local cases = {
	{ [["C:\Program Files\PowerShell\7\pwsh.exe" -NoLogo]], { [[C:\Program Files\PowerShell\7\pwsh.exe]], "-NoLogo" } },
	{ [[cmd.exe /K "C:\a b\init.cmd"]], { "cmd.exe", "/K", [[C:\a b\init.cmd]] } },
	{ [[wsl.exe -d "Ubuntu 24.04" --cd ~]], { "wsl.exe", "-d", "Ubuntu 24.04", "--cd", "~" } },
	{ [[p "" tail]], { "p", "", "tail" } },
	{ [[p "C:\a b\\"]], { "p", [[C:\a b\]] } },
	{ [[p a\"b "c\"d"]], { "p", [[a"b]], [[c"d]] } },
	{ [[p "a""b"]], { "p", [[a"b]] } },
	{ [[p "unterminated]], { "p", "unterminated" } },
	{ " \t p\targ  ", { "p", "arg" } },
	{ [[p 'not powershell']], { "p", "'not", "powershell'" } },
	{ [[p a&b $HOME]], { "p", "a&b", "$HOME" } },
	{ "", {} },
}
for _, case in cases do
	equal(windows.parse(case[1]), case[2])
end

local stored = {}
local snapshot = { argv = windows.parse([["C:\Program Files\PowerShell\7\pwsh.exe" -NoLogo -NoProfile]]) }
local tern = {
	json = {
		encode = function(parts) return table.concat(parts, "\31") end,
		decode = function(encoded) assert(encoded == "snapshot"); return snapshot end,
	},
	base64 = { decode = function(encoded) assert(encoded == "encoded"); return "snapshot" end },
	kv = {
		get = function(key) return stored[key] end,
		set = function(key, value) stored[key] = value end,
	},
}
local function spec(pane, program, args)
	return {
		program = program, args = args, cwd = [[F:\work]],
		env = { TERN_PANE_SOCKET = "isolated", TERN_WINDOW_KEY = "window", TERN_PANE = pane },
	}
end
local first = spec("9", "cmd.exe", { "/c", "__TERN_MULTISHELL_V1_encoded" })
assert(profiles.filter(first, tern) == first)
assert(first.program == snapshot.argv[1])
equal(first.args, { "-NoLogo", "-NoProfile" })
local restored = spec("9", first.program, { "-NoLogo" })
restored.cwd = [[F:\changed later]]
assert(profiles.filter(restored, tern) == restored)
equal(restored.args, first.args)
assert(restored.cwd == [[F:\changed later]])
assert(restored.env.TERN_PANE == "9")
assert(profiles.filter(spec("10", first.program, {}), tern) == nil)
assert(profiles.filter(spec("9", "other.exe", {}), tern) == nil)
local resumed = spec("9", first.program, { "-NoLogo", "-c", "omp --resume session" })
assert(profiles.filter(resumed, tern) == nil)
equal(resumed.args, { "-NoLogo", "-c", "omp --resume session" })
local otherWindow = spec("9", first.program, {})
otherWindow.env.TERN_WINDOW_KEY = "other"
assert(profiles.filter(otherWindow, tern) == nil)
local otherSocket = spec("9", first.program, {})
otherSocket.env.TERN_PANE_SOCKET = "other"
assert(profiles.filter(otherSocket, tern) == nil)
print("launch parser and persisted spawn profile edge cases passed")
