-- Unit-test adapter only; native UI checks exercise Tern's actual catalog loader.
return function(catalogs, currentLocale)
	return function(key, args)
		local locale = (if args and args.locale then args.locale else currentLocale()):gsub("_", "-"):lower()
		local language = locale:match("^[^-]+")
		local function lookup(catalog)
			local value = catalog
			for part in key:gmatch("[^.]+") do
				value = if type(value) == "table" then value[part] else nil
			end
			return value
		end
		local message = lookup(catalogs[language]) or lookup(catalogs.en) or key
		return (message:gsub("{([%w_]+)}", function(name)
			return if args and args[name] ~= nil then tostring(args[name]) else "{" .. name .. "}"
		end))
	end
end
