local api = require("api")
local addoninfo = require("PlayerDB/addoninfo")
local datafiles = require("PlayerDB/datafiles")
local clock = require("PlayerDB/clock")

-- Stats of party/raid members, read through the Raid Stats addon. One file per first two letters of
-- the name (as Players/ is split), each holding playername = { stats }, values stored as strings.
-- Each stat keeps the highest value seen; an entry is only rewritten when a stat beats its stored value.
local logbook = {}

local STATS_DIR = "PlayerDB/RaidStats/"
local COUNT_PATH = STATS_DIR .. "_count.dat"
local MAX_TEAM_MEMBERS = 50

-- index in the list Raid Stats' GetData returns -> entry field; only the normalized stats are logged
local FIELDS = {
	[8] = "normalized_melee_attack",
	[9] = "normalized_ranged_attack",
	[10] = "normalized_magic_attack",
	[11] = "normalized_healing_power",
	[16] = "normalized_ode",
}
-- normalized melee, ranged and magic health, logged as their average
local HEALTH_FIELD = "normalized_health"
local HEALTH_INDEXES = { 12, 13, 14 }

-- Raid Stats publishes its stat reader on the shared api table. Looked up on every scan, so the
-- order the addons load in doesn't matter. Returns nil when Raid Stats isn't loaded.
local function statReader()
	local addons = api._Addons
	local stats = type(addons) == "table" and addons.AdvStats or nil
	if type(stats) == "table" and type(stats.GetData) == "function" then
		return stats.GetData
	end
	return nil
end

local function playerPath(name)
	local prefix = string.lower(string.sub(name, 1, 2))
	if not string.find(prefix, "^%w%w$") then
		prefix = "_other"
	end
	return STATS_DIR .. prefix .. ".dat"
end

local function readTable(path)
	local tbl = api.File:Read(path)
	if type(tbl) ~= "table" then
		return {}
	end
	return tbl
end

local function writeCount(count)
	api.File:Write(COUNT_PATH, {
		players = string.format("%.0f", count),
		addon_version = addoninfo.version,
	})
end

-- Returns name and stats (field -> whole number), errors when the member can't be read (e.g. out of range).
local function readMember(getData, unit, unitId)
	local name = api.Unit:GetUnitNameById(unitId)
	if type(name) ~= "string" or name == "" then
		error("no name for " .. unit)
	end
	local data = getData(unit)
	local values = {}
	local function add(field, stat)
		local value = math.floor(stat + 0.5)
		-- full damage immunity divides by zero: infinity (or nan) would stay the highest forever
		if value == value and value < math.huge and value > -math.huge then
			values[field] = value
		end
	end
	for index, field in pairs(FIELDS) do
		add(field, data[index])
	end
	local health = 0
	for _, index in ipairs(HEALTH_INDEXES) do
		health = health + data[index]
	end
	add(HEALTH_FIELD, health / #HEALTH_INDEXES)
	return name, values
end

-- Logs every team member that can be read. Returns false when Raid Stats isn't loaded.
function logbook.ScanRaid()
	local getData = statReader()
	if getData == nil then
		return false
	end
	local seen = clock.ExactNowText()
	-- each file is read and written at most once per scan
	local files = {} -- path -> players
	local dirty = {}
	local added = 0
	for i = 1, MAX_TEAM_MEMBERS do
		local unit = "team" .. i
		local unitId = api.Unit:GetUnitId(unit)
		if unitId ~= nil then
			-- one unreadable member must not stop the rest
			local ok, name, values = pcall(readMember, getData, unit, unitId)
			if ok then
				local path = playerPath(name)
				local players = files[path]
				if players == nil then
					players = readTable(path)
					files[path] = players
				end
				local entry = players[name]
				local changed = false
				if entry == nil then
					entry = { first_seen = seen }
					players[name] = entry
					added = added + 1
					changed = true
				end
				for field, value in pairs(values) do
					local best = tonumber(entry[field])
					if best == nil or value > best then
						entry[field] = string.format("%.0f", value)
						changed = true
					end
				end
				if changed then
					entry.info_seen = seen
					entry.addon_version = addoninfo.version
					dirty[path] = true
				end
			end
		end
	end
	for path in pairs(dirty) do
		datafiles.Write(STATS_DIR, path, files[path])
	end
	if added > 0 then
		writeCount(logbook.Count() + added)
	end
	return true
end

-- how many players are logged
function logbook.Count()
	return tonumber(readTable(COUNT_PATH).players) or 0
end

-- Empties every stats file and zeroes the count. Returns how many files were emptied.
function logbook.ResetData()
	local emptied = datafiles.Reset(STATS_DIR)
	writeCount(0)
	return emptied
end

return logbook
