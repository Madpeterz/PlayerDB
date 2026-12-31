-- RaidStats: logs the normalized stats of party/raid members to RaidStats/. The stats come from the
-- Raid Stats addon (folder "raidstats"), which must be installed and enabled; without it nothing is logged.
local api = require("api")
local logbook = require("PlayerDB/features/raidstats/logbook")

local feature = {
	id = "raidstats",
	label = "Raid stats",
}

-- TEAM_MEMBERS_CHANGED fires in bursts and member info is not always ready yet: wait, then scan once
local SCAN_DELAY_MS = 2000
-- keep scanning while enabled, for gear/buff changes and members who were out of range
local RESCAN_DELAY_MS = 3 * 60 * 1000

local enabled = false
-- DoIn can't be cancelled: bumped to make every older timer skip
local timerId = 0
local soonPending = false
-- the missing addon is reported once per enable
local missingReported = false

local function scan()
	local ok, result = pcall(logbook.ScanRaid)
	if not ok then
		api.Log:Info("[PlayerDB] raid stats error: " .. tostring(result))
	elseif result == false and not missingReported then
		missingReported = true
		api.Log:Info("[PlayerDB] Raid Stats addon not loaded, raid stats are not logged")
	end
end

local function queueScan(delay)
	timerId = timerId + 1
	local id = timerId
	api:DoIn(delay, function()
		if id ~= timerId or not enabled then
			return
		end
		soonPending = false
		scan()
		queueScan(RESCAN_DELAY_MS)
	end)
end

local function queueScanSoon()
	if soonPending then
		return
	end
	soonPending = true
	queueScan(SCAN_DELAY_MS)
end

-- for the startup line
function feature.StartupInfo()
	return string.format("%.0f", logbook.Count()) .. " players logged"
end

-- empties this feature's logged data
function feature.ResetData()
	return logbook.ResetData()
end

function feature.Enable()
	if enabled then
		return
	end
	enabled = true
	missingReported = false
	-- may already be in a raid
	queueScanSoon()
end

function feature.Disable()
	enabled = false
	soonPending = false
	timerId = timerId + 1
end

-- main.lua calls this from its event window
function feature.OnTeamMembersChanged()
	if enabled then
		queueScanSoon()
	end
end

return feature
