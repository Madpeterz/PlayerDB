local api = require("api")
local addoninfo = require("PlayerDB/addoninfo")
local datafiles = require("PlayerDB/datafiles")
local clock = require("PlayerDB/clock")

-- Pack rates: what percentage every trade pack currently sells at, for every route, in
-- packrates/packrates.dat. One entry per route (from zone, to zone) with the time it was read; a route
-- that couldn't be read keeps its last known rates and their older time.
local logbook = {}

local RATES_DIR = "PlayerDB/packrates/"
local RATES_PATH = RATES_DIR .. "packrates.dat"

-- route key -> entry, loaded from the file on first use
local routes = nil

local function routeKey(fromId, toId)
	return tostring(fromId) .. "_" .. tostring(toId)
end

local function ensureLoaded()
	if routes ~= nil then
		return routes
	end
	routes = {}
	local ok, saved = pcall(function() return api.File:Read(RATES_PATH) end)
	if ok and type(saved) == "table" and type(saved.routes) == "table" then
		for _, entry in ipairs(saved.routes) do
			if type(entry) == "table" and entry.from_id ~= nil and entry.to_id ~= nil then
				routes[routeKey(entry.from_id, entry.to_id)] = entry
			end
		end
	end
	return routes
end

-- when a route was last read, as time text (clock.ExactNowText), or nil when never
function logbook.LastRead(route)
	local entry = ensureLoaded()[routeKey(route.from_id, route.to_id)]
	return entry and entry.time or nil
end

-- The event's list as { { name, item_type, ratio }, ... } sorted by name, or nil when it isn't a list
-- of packs. Rows are { itemInfo = { name, itemType, ... }, ratio = 130 }.
function logbook.ParsePacks(list)
	if type(list) ~= "table" then
		return nil
	end
	local packs, rows = {}, 0
	for _, row in pairs(list) do
		rows = rows + 1
		local info = type(row) == "table" and row.itemInfo or nil
		local ratio = type(row) == "table" and tonumber(row.ratio) or nil
		if type(info) == "table" and info.name ~= nil and ratio ~= nil then
			packs[#packs + 1] = {
				name = tostring(info.name),
				item_type = tonumber(info.itemType),
				ratio = ratio,
			}
		end
	end
	if rows > 0 and #packs == 0 then
		return nil
	end
	table.sort(packs, function(a, b) return a.name < b.name end)
	return packs
end

-- keeps a route's rates in memory; Save writes them
function logbook.Store(route, packs)
	ensureLoaded()[routeKey(route.from_id, route.to_id)] = {
		from = route.from,
		from_id = route.from_id,
		to = route.to,
		to_id = route.to_id,
		time = clock.ExactNowText(),
		packs = packs,
	}
end

function logbook.Save()
	local list = {}
	for _, entry in pairs(ensureLoaded()) do
		list[#list + 1] = entry
	end
	table.sort(list, function(a, b)
		if a.from_id ~= b.from_id then
			return a.from_id < b.from_id
		end
		return a.to_id < b.to_id
	end)
	datafiles.Write(RATES_DIR, RATES_PATH, {
		time = clock.ExactNowText(),
		addon_version = addoninfo.version,
		route_count = #list,
		routes = list,
	})
end

-- Empties the rates file. Returns how many files were emptied.
function logbook.ResetData()
	routes = {}
	return datafiles.Reset(RATES_DIR)
end

return logbook
