local PREFIX = "__TERN_MULTISHELL_V1_"

local function key(spec, tern)
	local socket, pane = spec.env.TERN_PANE_SOCKET, spec.env.TERN_PANE
	assert(type(socket) == "string" and socket ~= "" and type(pane) == "string" and pane ~= "", "Missing multishell pane identity")
	return "launch.v1:" .. tern.json.encode({
		socket,
		spec.env.TERN_WINDOW_KEY or "",
		pane,
	})
end

local function program_key(program)
	return program:gsub("\\", "/"):lower()
end

local function filter(spec, tern)
	local recordKey = key(spec, tern)
	local marker
	for _, arg in spec.args do
		if arg:sub(1, #PREFIX) == PREFIX then
			marker = arg:sub(#PREFIX + 1)
			break
		end
	end
	if marker then
		local snapshot = tern.json.decode(tern.base64.decode(marker))
		local argv = snapshot.argv
		assert(type(argv) == "table" and type(argv[1]) == "string" and argv[1] ~= "", "Invalid multishell launch")
		local args = {}
		for i, arg in argv do
			assert(type(arg) == "string" and not arg:find("\0", 1, true), "Invalid multishell argument")
			if i > 1 then
				table.insert(args, arg)
			end
		end
		local record = { program = argv[1], args = args }
		-- Record the identity before starting; the host commits outside the timed spawn hook.
		tern.kv.set(recordKey, record)
		spec.program = record.program
		spec.args = args
		return spec
	end
	local record = tern.kv.get(recordKey)
	if record and program_key(spec.program) == program_key(record.program) then
		-- A restart may intentionally resume a chat through its shell. Preserve that plan.
		for _, arg in spec.args do
			if arg == "-c" or arg:lower() == "/c" or arg:lower() == "-command" then
				return nil
			end
		end
		spec.program = record.program
		spec.args = record.args
		-- Keep the daemon's restored cwd, including subsequent user directory changes.
		return spec
	end
	return nil
end

return { filter = filter }
