local tern = require("tern")
local profiles = require("./spawn-profile")

-- Disk I/O cannot live in the synchronous spawn hook: Tern skips it after 50 ms.
-- Hydrate during module load, then commit changes from an ordinary host callback.
local records = tern.kv.get("launches.v1") or {}
local dirty = false
local scheduled = nil
local function flush()
	if dirty then
		tern.kv.set("launches.v1", records)
		dirty = false
	end
end

local spawnApi = {
	json = tern.json,
	base64 = tern.base64,
	kv = {
		get = function(key) return records[key] end,
		set = function(key, value)
			records[key] = value
			dirty = true
			if not scheduled then
				scheduled = tern.timer(0, function()
					scheduled = nil
					flush()
				end)
			end
		end,
	},
}

tern.on("spawn", function(spec)
	return profiles.filter(spec, spawnApi)
end)

tern.on("message", function(ev)
	if type(ev.data) == "table" and ev.data.version == 1
		and (ev.data.op == "launch_ready" or ev.data.op == "launch_saved") then
		flush()
		return { version = 1 }
	end
end)

tern.on("unload", flush)
