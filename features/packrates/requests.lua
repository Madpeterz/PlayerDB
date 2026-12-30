-- PackRates browser sync: lets the site's browser sync say which trade routes this player should read, so
-- the routes can be spread over several players. It writes packrates/check.dat, which is looked at every
-- 10 seconds; when its contents change, those routes are read and saved to packrates.dat as usual:
--   { id = "1", from_id = 1, to_id = 2 }                                    one route
--   { id = "2", routes = { { from_id = 1, to_id = 2 }, { from_id = 1, to_id = 4 } } }   up to MAX_ROUTES
-- The addon can't see when a file was written, so asking for the same route again needs a new id. The id
-- has to be text: the engine rounds big numbers, and two times close together would look the same.
local api = require("api")
local packrates = require("PlayerDB/features/packrates/feature")

local feature = {
	id = "packratessync",
	label = "PackRates browser sync",
}

local CHECK_PATH = "PlayerDB/packrates/check.dat"
local CHECK_INTERVAL_MS = 10 * 1000
local MAX_ROUTES = 20

local enabled = false
-- bumped whenever the option is switched; an older timer sees a newer id and stops
local runId = 0
-- the last request that was taken, as text
local lastTaken = nil

local function readFile()
	local ok, request = pcall(function() return api.File:Read(CHECK_PATH) end)
	return ok and type(request) == "table" and request or nil
end

-- the routes asked for, { { from_id, to_id }, ... }, and the whole request as text to compare
local function parse(request)
	local routes = {}
	local parts = { tostring(request.id) }
	local function add(entry)
		local fromId = type(entry) == "table" and tonumber(entry.from_id) or nil
		local toId = type(entry) == "table" and tonumber(entry.to_id) or nil
		if fromId ~= nil and toId ~= nil and #routes < MAX_ROUTES then
			routes[#routes + 1] = { from_id = fromId, to_id = toId }
			parts[#parts + 1] = fromId .. "_" .. toId
		end
	end
	add(request)
	if type(request.routes) == "table" then
		for _, entry in ipairs(request.routes) do
			add(entry)
		end
	end
	return routes, table.concat(parts, ",")
end

local function check()
	local request = readFile()
	if request == nil then
		return -- missing or half written
	end
	local routes, text = parse(request)
	if #routes == 0 or text == lastTaken then
		return
	end
	-- not taken while PackRates is off or the game has no routes yet: tried again at the next look
	if packrates.Request(routes) then
		lastTaken = text
	end
end

local function schedule(id)
	api:DoIn(CHECK_INTERVAL_MS, function()
		if not enabled or id ~= runId then
			return
		end
		local ok, err = pcall(check)
		if not ok then
			api.Log:Info("[PlayerDB PackRates] error: " .. tostring(err))
		end
		schedule(id)
	end)
end

-- check.dat is only a hand-over from the browser sync, nothing logged
function feature.ResetData()
	return 0
end

function feature.Enable()
	if enabled then
		return
	end
	enabled = true
	runId = runId + 1
	schedule(runId)
end

function feature.Disable()
	enabled = false
	runId = runId + 1
end

return feature
