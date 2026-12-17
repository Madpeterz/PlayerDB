local api = require("api")
local addoninfo = require("PlayerDB/addoninfo")
local datafiles = require("PlayerDB/datafiles")

-- Player activity: when each player was last seen, kept apart from their info (Players/) so a
-- sighting never rewrites the info entry. One entry per player in Activity/<first two letters>.dat:
-- { name, last_seen, source, addon_version }, source being what saw them last:
-- "target", "raid", "self", "chat" or "regrade".
local activity = {}

local ACTIVITY_DIR = "PlayerDB/Activity/"

activity.TARGET = "target"
activity.RAID = "raid"
activity.SELF = "self"
activity.CHAT = "chat"
activity.REGRADE = "regrade"

-- Players are split into one file per first two letters of their name, e.g. "Madpeter" -> ma.dat;
-- names that don't start with two letters/digits go to _other.dat. Players/ and Activity/ share it.
function activity.FileName(name)
	local prefix = string.lower(string.sub(name, 1, 2))
	if not string.find(prefix, "^%w%w$") then
		prefix = "_other"
	end
	return prefix .. ".dat"
end

local function activityPath(name)
	return ACTIVITY_DIR .. activity.FileName(name)
end

local function readList(path)
	local list = api.File:Read(path)
	if type(list) ~= "table" then
		return {}
	end
	return list
end

-- timestamps are whole-second strings, so a longer one is always later
local function isLater(seenText, previous)
	if previous == nil then
		return true
	end
	return #seenText > #previous or (#seenText == #previous and seenText > previous)
end

-- Records sightings. seen maps name => { time = timestamp text, source = activity.* }.
-- Each file is read and written once; only entries that move forward are changed.
-- Returns how many entries were added or updated.
function activity.Record(seen)
	local lists = {}
	local dirty = {}
	local updated = 0
	for name, sighting in pairs(seen) do
		if type(name) == "string" and name ~= "" and type(sighting) == "table" and type(sighting.time) == "string" then
			local path = activityPath(name)
			local list = lists[path]
			if list == nil then
				list = readList(path)
				lists[path] = list
			end
			local entry = nil
			for _, other in ipairs(list) do
				if other.name == name then
					entry = other
					break
				end
			end
			if entry == nil then
				entry = { name = name }
				list[#list + 1] = entry
			end
			if isLater(sighting.time, entry.last_seen) then
				entry.last_seen = sighting.time
				entry.source = sighting.source
				entry.addon_version = addoninfo.version
				dirty[path] = true
				updated = updated + 1
			end
		end
	end
	for path in pairs(dirty) do
		datafiles.Write(ACTIVITY_DIR, path, lists[path])
	end
	return updated
end

-- Adds a sighting to a pending set for Record, keeping the latest per name.
function activity.Add(seen, name, time, source)
	if type(name) ~= "string" or name == "" or type(time) ~= "string" then
		return false
	end
	local previous = seen[name]
	if previous ~= nil and not isLater(time, previous.time) then
		return false
	end
	seen[name] = { time = time, source = source }
	return previous == nil
end

-- Empties every activity file. Returns how many files were emptied.
function activity.ResetData()
	return datafiles.Reset(ACTIVITY_DIR)
end

return activity
