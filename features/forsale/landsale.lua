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
-- zone fields are only used in memory, to sort and convert). Only a burst of FULL_BURST_EVENTS or more
-- is written, and it replaces the whole list; a smaller burst (an update of some zone groups) is not
-- written, so the file always holds one whole list from one load, and says so with update = "full"
-- (the site then takes plots missing from it as sold or withdrawn).
local landsale = {}

local FORSALE_DIR = "PlayerDB/ForSale/"
local LISTINGS_PATH = FORSALE_DIR .. "landforsale.dat"
-- a raw row saved when the client's rows lack the zone fields, to see what it sends instead; outside
-- ForSale/ so the sync app doesn't send it to the site as a board (still emptied by a reset)
local RAW_SAMPLE_PATH = "PlayerDB/landforsale_rawsample.dat"

-- events closer together than this are one burst
local BURST_MS = 2000
-- a burst with at least this many events is the client's whole list
local FULL_BURST_EVENTS = 10
-- a full burst that comes out below this share of the saved plots is taken as a bad read, not a
-- sell-out, and is not written (2026-12-01 a 45-event burst came out as 1 plot)
local FULL_MIN_SHARE = 0.5
-- ...when the saved list has at least this many plots
local FULL_GUARD_MIN_SAVED = 20
-- a full list with fewer plots than this is never written (the list normally holds 500+)
local MIN_PLOTS = 100
-- copper per gold
local COPPER_PER_GOLD = 10000
-- chat tab for the "list saved" notice (the filter WorldSatNav uses for its notices)
local CHAT_FILTER = 4

local running = false
-- the burst being collected: event count and zone group id -> listings
local burst = nil
-- bumped on every event; the save timer only runs for the newest one
local burstId = 0
-- the raw sample is saved once a session
local rawSampleSaved = false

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

-- writes a finished burst into landforsale.dat, replacing the whole list; only a full burst is
-- written, a smaller one (an update of some zone groups) leaves the file as it is
local function saveBurst(done)
	if done.events < FULL_BURST_EVENTS then
		return
	end
	local listings = {}
	for _, rows in pairs(done.groups) do
		for _, listing in ipairs(rows) do
			listings[#listings + 1] = listing
		end
	end
	local savedCount = #readSaved()
	if savedCount >= FULL_GUARD_MIN_SAVED and #listings < savedCount * FULL_MIN_SHARE then
		-- far fewer plots than saved: a bad read, not a sell-out, so the saved list stays
		api.Log:Info("[PlayerDB ForSale] full burst of " .. done.events .. " events gave " .. #listings
			.. " plots against " .. savedCount .. " saved; kept the saved list")
		notice("Land For Sale: list came in short (" .. #listings .. " plots), kept the saved "
			.. savedCount .. " plots")
		return
	end
	sortListings(listings)
	local out = {}
	for _, listing in ipairs(listings) do
		out[#out + 1] = slim(listing)
	end
	out = dedupe(out)
	if #out < MIN_PLOTS then
		api.Log:Info("[PlayerDB ForSale] full burst of " .. done.events .. " events gave " .. #out
			.. " plots, under " .. MIN_PLOTS .. "; not saved")
		notice("Land For Sale: list came in short (" .. #out .. " plots, under " .. MIN_PLOTS
			.. "), not saved")
		return
	end

	datafiles.Write(FORSALE_DIR, LISTINGS_PATH, {
		time = clock.NowText(),
		addon_version = addoninfo.version,
		-- the whole board: the site clears plots that aren't in it
		update = "full",
		events = done.events,
		count = #out,
		listings = out,
	})
	notice("Land For Sale saved: " .. #out .. " plots")
end

-- saves one row as the client sent it (key -> type and text), with the event's other arguments
local function saveRawSample(row, a2, a3, a4, a5)
	if rawSampleSaved then
		return
	end
	rawSampleSaved = true
	local fields = {}
	if type(row) == "table" then
		for key, value in pairs(row) do
			fields[tostring(key)] = type(value) .. ": " .. tostring(value)
		end
	else
		fields.row = type(row) .. ": " .. tostring(row)
	end
	datafiles.Write(FORSALE_DIR, RAW_SAMPLE_PATH, {
		time = clock.NowText(),
		addon_version = addoninfo.version,
		fields = fields,
		a2 = stringOrNil(a2),
		a3 = stringOrNil(a3),
		a4 = stringOrNil(a4),
		a5 = stringOrNil(a5),
	})
end

-- main.lua calls this for every RESIDENT_HOUSING_TRADE_LIST event; a1 holds the listings, a2..a5 only
-- go into the raw sample
function landsale.OnTradeList(a1, a2, a3, a4, a5)
	if not running then
		return
	end
	if burst == nil then
		burst = { events = 0, groups = {} }
	end
	burst.events = burst.events + 1
	if type(a1) == "table" then
		-- one event is one zone group's whole list, and the client may send a group twice in a burst
		-- (Heedmar did on 2026-11-28): the later list replaces the earlier one instead of adding to it.
		-- A row without a zone group is kept under this event alone, so such events can't overwrite
		-- each other (2026-12-01 a 45-event burst came out as 1 plot with no sextant)
		local groups = {}
		for _, row in pairs(a1) do
			local listing = toListing(row)
			if listing ~= nil and (listing.zone_group_id == nil or listing.zone_id == nil) then
				safeCall(function()
					saveRawSample(row, a2, a3, a4, a5)
				end)
			end
			if listing ~= nil then
				local group = listing.zone_group_id or ("event" .. burst.events)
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
	rawSampleSaved = false
end

-- the listings file is ForSale data, emptied with the rest by logbook.ResetData
return landsale
