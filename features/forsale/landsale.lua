local api = require("api")
local addoninfo = require("PlayerDB/addoninfo")
local datafiles = require("PlayerDB/datafiles")
local clock = require("PlayerDB/clock")
local zonecoords = require("PlayerDB/features/forsale/zonecoords")

-- Land For Sale: the client's Land For Sale window gets its list through the RESIDENT_HOUSING_TRADE_LIST
-- event (not in api.lua's list, but the sandbox passes it on). The window itself can't be reached: its
-- id is not on the sandbox's UIC whitelist. One event per zone group:
--   a1  the listings, a table keyed "1".."n", each row:
--       zoneGroupId, zoneId, posx, posy, posz (zone-local, the form Map:ToggleMapWithPortal takes),
--       kind (building, e.g. "Stone Slate Cottage"), division (plot size, e.g. "16m x 16m"),
--       price (copper), sellername, decolimitnum, decoextendnum
--   a2  row count, a3 page (always 1 so far), a4 "" (filter?), a5 a number (60482..61000, meaning unknown)
-- Opening the window the first time after a client start sends every zone group in one burst (44 events,
-- some empty). After that the client keeps its copy and opening the window sends nothing.
--
-- ForSale/landforsale.dat gets one slim entry per listing: kind, size, price_gold, seller, sextant (the
-- zone fields are only used in memory, to sort, merge and convert). A burst of FULL_BURST_EVENTS or more
-- replaces the whole list (an empty event carries no zone group, so sold-out groups can only be cleared
-- that way); a smaller burst only replaces the zone groups it names. The groups are known from earlier
-- bursts this session; after a client restart a small burst can't tell which saved entries to replace,
-- so it keeps them all.
local landsale = {}

local FORSALE_DIR = "PlayerDB/ForSale/"
local LISTINGS_PATH = FORSALE_DIR .. "landforsale.dat"

-- events closer together than this are one burst
local BURST_MS = 2000
-- a burst with at least this many events is the client's whole list
local FULL_BURST_EVENTS = 10
-- copper per gold
local COPPER_PER_GOLD = 10000
-- chat tab for the "list saved" notice (the filter WorldSatNav uses for its notices)
local CHAT_FILTER = 4

local running = false
-- zone group id -> full listings, from this session's bursts (the saved file has no zone fields)
local knownGroups = {}
local haveFullList = false
-- the burst being collected: event count and zone group id -> listings
local burst = nil
-- bumped on every event; the save timer only runs for the newest one
local burstId = 0

local function safeCall(fn)
	local ok, result = pcall(fn)
	if not ok then
		return nil
	end
	return result
end

local function stringOrNil(value)
	if value == nil then
		return nil
	end
	return tostring(value)
end

-- "16m x 16m" -> 16 (the plot's side in metres), nil if the text has another form
local function plotSize(division)
	if type(division) ~= "string" then
		return nil
	end
	return tonumber(division:match("^(%d+)m"))
end

-- one client row -> one listing; nil when the row is not a table
local function toListing(row)
	if type(row) ~= "table" then
		return nil
	end
	local price = tonumber(row.price)
	return {
		zone_group_id = tonumber(row.zoneGroupId),
		zone_id = tonumber(row.zoneId),
		x = tonumber(row.posx),
		y = tonumber(row.posy),
		z = tonumber(row.posz),
		kind = stringOrNil(row.kind),
		size = plotSize(row.division),
		price = price,
		price_gold = price ~= nil and price / COPPER_PER_GOLD or nil,
		seller = stringOrNil(row.sellername),
		deco_limit = tonumber(row.decolimitnum),
		deco_extend = tonumber(row.decoextendnum),
	}
end

local function readSaved()
	local saved = api.File:Read(LISTINGS_PATH)
	if type(saved) ~= "table" or type(saved.listings) ~= "table" then
		return {}
	end
	return saved.listings
end

-- what the file keeps of a listing; sextant from the zone fields when the listing still has them
local function slim(listing)
	local sextant = listing.sextant
	local worldX, _, lon, lat = zonecoords.Convert(listing.zone_id, listing.x, listing.y)
	if worldX ~= nil then
		sextant = zonecoords.DecimalToSextant(lon, lat)
	end
	return {
		kind = listing.kind,
		size = listing.size,
		price_gold = listing.price_gold,
		seller = listing.seller,
		sextant = sextant,
	}
end

local function sextantKey(s)
	if type(s) ~= "table" then
		return "?"
	end
	return tostring(s.longitude) .. s.deg_long .. ":" .. s.min_long .. ":" .. s.sec_long
		.. tostring(s.latitude) .. s.deg_lat .. ":" .. s.min_lat .. ":" .. s.sec_lat
end

-- drops repeats of the same plot (building, seller, place); a plot is listed once, so a repeat is a
-- resent list
local function dedupe(listings)
	local out = {}
	local seen = {}
	for _, listing in ipairs(listings) do
		local key = tostring(listing.kind) .. "|" .. tostring(listing.seller) .. "|" .. sextantKey(listing.sextant)
		if not seen[key] then
			seen[key] = true
			out[#out + 1] = listing
		end
	end
	return out
end

local function sortListings(listings)
	table.sort(listings, function(a, b)
		local ga, gb = a.zone_group_id or 0, b.zone_group_id or 0
		if ga ~= gb then
			return ga < gb
		end
		local za, zb = a.zone_id or 0, b.zone_id or 0
		if za ~= zb then
			return za < zb
		end
		local xa, xb = a.x or 0, b.x or 0
		if xa ~= xb then
			return xa < xb
		end
		return (a.y or 0) < (b.y or 0)
	end)
end

local function notice(text)
	safeCall(function()
		api.Chat:DispatchChatMessage(CHAT_FILTER, "[PlayerDB] " .. text)
	end)
end

-- slims a list saved by an older version (zone fields, region, names...) to the entries kept now
local function slimSaved()
	local saved = api.File:Read(LISTINGS_PATH)
	if type(saved) ~= "table" or type(saved.listings) ~= "table" then
		return
	end
	local listings = {}
	local changed = false
	for _, listing in ipairs(saved.listings) do
		if type(listing) == "table" then
			if listing.zone_id ~= nil or listing.region ~= nil or listing.price ~= nil then
				changed = true
			end
			listings[#listings + 1] = slim(listing)
		end
	end
	if not changed then
		return
	end
	saved.listings = dedupe(listings)
	saved.count = #saved.listings
	saved.with_sextant = nil
	datafiles.Write(FORSALE_DIR, LISTINGS_PATH, saved)
end

-- writes a finished burst into landforsale.dat
local function saveBurst(done)
	local full = done.events >= FULL_BURST_EVENTS
	if full then
		knownGroups = {}
	end
	for group, rows in pairs(done.groups) do
		knownGroups[group] = rows
	end
	local listings = {}
	for _, rows in pairs(knownGroups) do
		for _, listing in ipairs(rows) do
			listings[#listings + 1] = listing
		end
	end
	sortListings(listings)
	local out = {}
	for _, listing in ipairs(listings) do
		out[#out + 1] = slim(listing)
	end
	if not full and not haveFullList then
		-- no full list this session: keep what was saved before, the burst's plots on top
		for _, listing in ipairs(readSaved()) do
			if type(listing) == "table" then
				out[#out + 1] = listing
			end
		end
	end
	haveFullList = haveFullList or full
	out = dedupe(out)

	datafiles.Write(FORSALE_DIR, LISTINGS_PATH, {
		time = clock.NowText(),
		addon_version = addoninfo.version,
		-- "full" when this burst replaced everything, "partial" when it only updated some zone groups
		update = full and "full" or "partial",
		events = done.events,
		count = #out,
		listings = out,
	})
	notice("Land For Sale saved: " .. #out .. " plots (" .. (full and "full list" or "update") .. ")")
end

-- main.lua calls this for every RESIDENT_HOUSING_TRADE_LIST event; only a1 (the listings) is used
function landsale.OnTradeList(a1)
	if not running then
		return
	end
	if burst == nil then
		burst = { events = 0, groups = {} }
	end
	burst.events = burst.events + 1
	if type(a1) == "table" then
		-- one event is one zone group's whole list, and the client may send a group twice in a burst
		-- (Heedmar did on 2026-11-28): the later list replaces the earlier one instead of adding to it
		local groups = {}
		for _, row in pairs(a1) do
			local listing = toListing(row)
			if listing ~= nil then
				local group = listing.zone_group_id or 0
				local rows = groups[group]
				if rows == nil then
					rows = {}
					groups[group] = rows
				end
				rows[#rows + 1] = listing
			end
		end
		for group, rows in pairs(groups) do
			burst.groups[group] = rows
		end
	end

	-- save once the events stop coming
	burstId = burstId + 1
	local id = burstId
	api:DoIn(BURST_MS, function()
		if id ~= burstId or burst == nil then
			return
		end
		local done = burst
		burst = nil
		local ok, err = pcall(function()
			saveBurst(done)
		end)
		if not ok then
			api.Log:Info("[PlayerDB ForSale] Land For Sale save error: " .. tostring(err))
		end
	end)
end

-- main.lua passes on how registering RESIDENT_HOUSING_TRADE_LIST went
function landsale.NoteRegistration(ok, result)
	if not ok then
		api.Log:Info("[PlayerDB ForSale] could not listen for the Land For Sale list: " .. tostring(result))
	end
end

function landsale.Start()
	running = true
	local ok, err = pcall(slimSaved)
	if not ok then
		api.Log:Info("[PlayerDB ForSale] Land For Sale convert error: " .. tostring(err))
	end
end

function landsale.Stop()
	running = false
	burst = nil
	burstId = burstId + 1
	knownGroups = {}
	haveFullList = false
end

-- the listings file is ForSale data, emptied with the rest by logbook.ResetData
return landsale
