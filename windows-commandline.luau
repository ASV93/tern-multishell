-- Windows CRT argument rules, not PowerShell expression parsing.
local function parse(line: string): { string }
	local args = {}
	local i, n = 1, #line
	while i <= n do
		while i <= n and (line:sub(i, i) == " " or line:sub(i, i) == "\t") do
			i += 1
		end
		if i > n then
			break
		end
		local word = {}
		local quoted = false
		while i <= n do
			local char = line:sub(i, i)
			if not quoted and (char == " " or char == "\t") then
				break
			end
			if char == "\\" then
				local start = i
				while i <= n and line:sub(i, i) == "\\" do
					i += 1
				end
				local count = i - start
				if line:sub(i, i) == '"' then
					table.insert(word, string.rep("\\", math.floor(count / 2)))
					if count % 2 == 1 then
						table.insert(word, '"')
						i += 1
					end
				else
					table.insert(word, string.rep("\\", count))
				end
			elseif char == '"' then
				if quoted and line:sub(i + 1, i + 1) == '"' then
					table.insert(word, '"')
					i += 2
				else
					quoted = not quoted
					i += 1
				end
			else
				table.insert(word, char)
				i += 1
			end
		end
		table.insert(args, table.concat(word))
	end
	return args
end

return { parse = parse }