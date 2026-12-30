-- PackRates: a click on the trade pack icon reads the current sell percentage of every trade pack on
-- every route and saves it to packrates/. Routes read a short while ago are skipped (RECHECK_S). A click
-- while it is reading stops it; the next click carries on with the routes that are still due.
-- The game allows one request every 5 seconds or so, which makes a full update of 300+ routes take
-- about half an hour. So the routes of the zone the player is in go first, and Shift+click reads only those.
-- Store:GetSpecialtyRatioBetween(from, to) only asks: it returns a cooldown in ms, and the rates come
-- later with the SPECIALTY_RATIO_BETWEEN_INFO event. The event doesn't say which route it is for, so
-- routes are asked one at a time, and a late answer is waited out rather than guessed at.
local api = require("api")
local logbook = require("PlayerDB/features/packrates/logbook")
local icon = require("PlayerDB/features/packrates/icon")
local clock = require("PlayerDB/clock")
local settings = require("PlayerDB/settings")

local feature = {
	id = "packrates",
	label = "PackRates",
}

-- a route read less than this many seconds ago is skipped, by the continent both its ends are on
local RECHECK_S = {
	Nuia = 10 * 60,
	Haranya = 30 * 60,
}
-- ...and every other route: between continents, or to the sea zones
local OTHER_RECHECK_S = 60 * 60
-- Nuia's routes may be read again sooner when the browser sync asks for them (feature.Request)
local REQUEST_NUIA_RECHECK_S = 5 * 60
-- age of a route that was never read
local NEVER = 1000000000
local MAX_AHEAD_S = 5 * 60
-- least time between two requests, longer when the game returns a longer cooldown
local MIN_GAP_MS = 1500
local MAX_COOLDOWN_MS = 60 * 1000
local ANSWER_TIMEOUT_MS = 5 * 1000
-- after a timeout, answers are ignored for this long, so a late one isn't taken for the next route
local LATE_ANSWER_MS = 5 * 1000
-- this many routes in a row without an answer ends the update
local MAX_MISSES = 10
-- the file is written every this many routes, and at the end of an update
local SAVE_EVERY = 10
-- the time per route is measured, and kept for the next update's estimate, from this many routes on
local MIN_MEASURED = 5
local ROUTE_MS_SETTING = "PackRatesRouteMs"

local enabled = false
local running = false
-- true while the update only reads routes the browser sync asked for: no chat lines, and a click starts
-- the player's own update instead of stopping it
local requestOnly = false
-- bumped whenever an update starts or stops; an older timer sees a newer id and stops
local runId = 0
-- the route waiting for its answer, or nil
local pending = nil
local cooldownMs = 0
-- UI time before which nothing may be asked; kept when stopped, so clicking stop and start neither
-- skips the cooldown nor takes the stopped request's answer for the new one
local notBeforeMs = 0
local queue = {}
local total = 0
local answered = 0
local misses = 0
local startedMs = 0
-- how the last update ended, for the tooltip
local lastResult = nil
-- "from_to" -> when (time text) a route last went unanswered. It then waits its turn like a read one: routes the
-- game never answers would otherwise be asked first every time and keep the others from being read
local missedAt = {}

local askNext

local function runSafe(fn)
	local ok, result = pcall(fn)
	if not ok then
		api.Log:Info("[PlayerDB PackRates] error: " .. tostring(result))
		return nil
	end
	return result
end

local function uiMs()
	local ok, msec = pcall(function() return api.Time:GetUiMsec() end)
	return ok and tonumber(msec) or 0
end

local function routeKey(route)
	return route.from_id .. "_" .. route.to_id
end

-- runs fn after ms, unless the update was stopped meanwhile
local function after(ms, fn)
	local id = runId
	api:DoIn(ms, function()
		if running and id == runId then
			runSafe(fn)
		end
	end)
end

-- { { id, name }, ... } from a zone list of the Store api
local function readZones(fn)
	local ok, list = pcall(fn)
	local zones = {}
	if ok and type(list) == "table" then
		for _, zone in pairs(list) do
			local id = type(zone) == "table" and tonumber(zone.id) or nil
			if id ~= nil then
				zones[#zones + 1] = { id = id, name = tostring(zone.name or zone.zoneGroupName or id) }
			end
		end
	end
	return zones
end

-- how long a route's rates count as fresh: by continent when both ends are on it, else OTHER_RECHECK_S.
-- Zone names start with their continent ("Nuia - Marianople", "Arcadian Sea - Sunspeck Sea").
local function recheckSeconds(route)
	for continent, seconds in pairs(RECHECK_S) do
		local prefix = continent .. " - "
		if string.sub(route.from, 1, #prefix) == prefix and string.sub(route.to, 1, #prefix) == prefix then
			return seconds
		end
	end
	return OTHER_RECHECK_S
end

-- the same for a route the browser sync asked for
local function requestRecheckSeconds(route)
	local seconds = recheckSeconds(route)
	return seconds == RECHECK_S.Nuia and REQUEST_NUIA_RECHECK_S or seconds
end

-- seconds since timeText, NEVER without one
local function secondsSince(timeText)
	local age = clock.SecondsSince(timeText)
	-- a time well in the future can't be right
	if age == nil or age < -MAX_AHEAD_S then
		return NEVER
	end
	return math.max(0, age)
end

-- zone group the player is in, or nil
local function currentZone()
	local ok, zone = pcall(function() return api.Unit:GetCurrentZoneGroup() end)
	return ok and tonumber(zone) or nil
end

-- every route; near is 1 for packs made in the player's zone, 2 for packs sold there, 3 for the rest
local function allRoutes()
	local here = currentZone()
	local routes = {}
	for _, from in ipairs(readZones(function() return api.Store:GetProductionZoneGroups() end)) do
		for _, to in ipairs(readZones(function() return api.Store:GetSellableZoneGroups(from.id) end)) do
			local route = { from = from.name, from_id = from.id, to = to.name, to_id = to.id }
			route.near = here == from.id and 1 or here == to.id and 2 or 3
			routes[#routes + 1] = route
		end
	end
	return routes
end

-- the routes for the zone the player is in: packs made there, or packs sold there when none are made
local function routesHere(routes)
	for near = 1, 2 do
		local list = {}
		for _, route in ipairs(routes) do
			if route.near == near then
				list[#list + 1] = route
			end
		end
		if #list > 0 then
			return list
		end
	end
	return {}
end

-- the routes that are due, those of the player's zone first and then the one read longest ago; and the
-- seconds until the next one is due (nil when there are no routes)
local function dueRoutes(routes)
	local due, nextDue = {}, nil
	for _, route in ipairs(routes) do
		local age = secondsSince(logbook.LastRead(route))
		local wait = recheckSeconds(route) - age
		nextDue = math.min(nextDue or wait, wait)
		if wait <= 0 then
			-- an unanswered route stays due, but lines up as if it had been read then
			route.order = math.min(age, secondsSince(missedAt[routeKey(route)]))
			due[#due + 1] = route
		end
	end
	table.sort(due, function(a, b)
		if a.near ~= b.near then
			return a.near < b.near
		end
		if a.order ~= b.order then
			return a.order > b.order
		end
		if a.from_id ~= b.from_id then
			return a.from_id < b.from_id
		end
		return a.to_id < b.to_id
	end)
	return due, nextDue
end

-- average time per route: this update's own once it has read enough, else the last update's
local function routeMs()
	if running and answered >= MIN_MEASURED then
		return (uiMs() - startedMs) / answered
	end
	return tonumber(settings.Get(ROUTE_MS_SETTING)) or 0
end

local function formatDuration(ms)
	local minutes = math.max(1, math.ceil(ms / 60000))
	if minutes < 60 then
		return minutes .. " min"
	end
	return math.floor(minutes / 60) .. "h " .. (minutes % 60) .. "m"
end

-- ends the update and saves what was read
local function stop(result)
	if not running then
		return
	end
	if answered >= MIN_MEASURED then
		local measured = math.floor(routeMs() + 0.5)
		if measured > 0 then
			runSafe(function() settings.Update(ROUTE_MS_SETTING, measured) end)
		end
	end
	running = false
	runId = runId + 1
	pending = nil
	queue = {}
	lastResult = result .. ": " .. answered .. " of " .. total .. " routes"
	if answered > 0 then
		runSafe(logbook.Save)
	end
	if not requestOnly then
		api.Log:Info("[PlayerDB PackRates] " .. lastResult .. " saved")
	end
end

local function onMiss(route)
	pending = nil
	misses = misses + 1
	missedAt[routeKey(route)] = clock.ExactNowText()
	after(math.max(LATE_ANSWER_MS, cooldownMs), askNext)
end

askNext = function()
	if misses >= MAX_MISSES then
		stop("No answer from the game")
		icon.SetBusy(false)
		return
	end
	local route = table.remove(queue, 1)
	if route == nil then
		stop("Done")
		if requestOnly then
			icon.SetBusy(false)
		else
			icon.SetDone()
		end
		return
	end
	-- set before asking, in case the answer comes during the call
	pending = route
	cooldownMs = 0
	local ok, cooldown = pcall(function()
		return api.Store:GetSpecialtyRatioBetween(route.from_id, route.to_id)
	end)
	if not ok then
		api.Log:Info("[PlayerDB PackRates] error: " .. tostring(cooldown))
		onMiss(route)
		return
	end
	cooldownMs = math.min(tonumber(cooldown) or 0, MAX_COOLDOWN_MS)
	notBeforeMs = uiMs() + math.max(ANSWER_TIMEOUT_MS + LATE_ANSWER_MS, cooldownMs)
	after(ANSWER_TIMEOUT_MS, function()
		if pending == route then
			onMiss(route)
		end
	end)
end

-- starts reading the routes in list
local function begin(list, isRequest)
	queue = list
	total = #list
	running = true
	requestOnly = isRequest
	runId = runId + 1
	answered = 0
	misses = 0
	startedMs = uiMs()
	icon.SetBusy(true)
	-- never longer than the wait can really be, should the UI time have started over
	local wait = math.min(math.max(0, notBeforeMs - startedMs), MAX_COOLDOWN_MS)
	after(wait, askNext)
end

-- The browser sync asks for routes, { { from_id, to_id }, ... } (requests.lua). They go in front of a
-- running update, or are read on their own. Routes the game doesn't have, and routes read too recently
-- (requestRecheckSeconds), are left out. Returns false when they can't be taken now.
function feature.Request(list)
	if not enabled then
		return false
	end
	local routes = allRoutes()
	if #routes == 0 then
		return false
	end
	local known = {}
	for _, route in ipairs(routes) do
		known[routeKey(route)] = route
	end
	local wanted, isWanted = {}, {}
	for _, entry in ipairs(list) do
		local key = routeKey(entry)
		local route = known[key]
		if route ~= nil and not isWanted[key] and not (pending ~= nil and routeKey(pending) == key)
			and secondsSince(logbook.LastRead(route)) >= requestRecheckSeconds(route) then
			isWanted[key] = true
			wanted[#wanted + 1] = route
		end
	end
	if #wanted == 0 then
		return true
	end
	if not running then
		begin(wanted, true)
		return true
	end
	local before = #queue
	for _, route in ipairs(queue) do
		if not isWanted[routeKey(route)] then
			wanted[#wanted + 1] = route
		end
	end
	queue = wanted
	total = total + #queue - before
	return true
end

local function start(hereOnly)
	local routes = allRoutes()
	if #routes == 0 then
		lastResult = "The game gave no trade routes"
		api.Log:Info("[PlayerDB PackRates] the game gave no trade routes, try again in a moment")
		return
	end
	if hereOnly then
		routes = routesHere(routes)
		if #routes == 0 then
			lastResult = "No trade routes for this zone"
			api.Log:Info("[PlayerDB PackRates] " .. lastResult .. ". Click without Shift to update them all.")
			return
		end
	end
	local routeCount = #routes
	local due, nextDue = dueRoutes(routes)
	if #due == 0 then
		lastResult = "All " .. routeCount .. " routes are up to date"
		api.Log:Info("[PlayerDB PackRates] " .. lastResult .. ", the next one can be read again in about "
			.. formatDuration(nextDue * 1000))
		return
	end
	begin(due, false)
	api.Log:Info("[PlayerDB PackRates] Updating " .. total .. " of " .. routeCount .. (hereOnly and " routes for this zone" or " routes")
		.. (total < routeCount and " (the rest are up to date)" or "") .. ", this takes about "
		.. formatDuration(total * routeMs()) .. ". Click the icon again to stop.")
end

local function onIconClick()
	if not enabled then
		return
	end
	-- what the browser sync asked for and wasn't read yet: read along with the player's own update
	local requested = {}
	if running then
		local wasRequest = requestOnly
		if wasRequest then
			requested = queue
			if pending ~= nil then
				table.insert(requested, 1, pending)
			end
		end
		stop("Stopped")
		icon.SetBusy(false)
		if not wasRequest then
			return
		end
	end
	local ok, shift = pcall(function() return api.Input:IsShiftKeyDown() end)
	runSafe(function() start(ok and shift == true) end)
	if #requested > 0 then
		runSafe(function() feature.Request(requested) end)
	end
end

local function statusText()
	if not running then
		return "Click to update all routes\nShift+click for this zone only" .. (lastResult and ("\n" .. lastResult) or "")
	end
	local text = (requestOnly and "Browser sync: reading route " or "Reading route ") .. math.min(total - #queue, total) .. " of " .. total
	return text .. "\nAbout " .. formatDuration(#queue * routeMs()) .. " left\n"
		.. (requestOnly and "Click to update all routes, Shift+click for this zone only" or "Click to stop")
end

-- SPECIALTY_RATIO_BETWEEN_INFO, passed on by main.lua
function feature.OnRatioInfo(list)
	if not running or pending == nil then
		return
	end
	local route = pending
	local packs = logbook.ParsePacks(list)
	if packs == nil then
		return -- not a pack list; the timeout moves on
	end
	pending = nil
	misses = 0
	answered = answered + 1
	-- from a timer: when the answer comes during the call, the cooldown isn't known yet
	after(0, function()
		local gap = math.max(MIN_GAP_MS, cooldownMs)
		notBeforeMs = uiMs() + gap
		after(gap, askNext)
	end)
	missedAt[routeKey(route)] = nil
	logbook.Store(route, packs)
	if answered % SAVE_EVERY == 0 then
		logbook.Save()
	end
end

-- empties this feature's logged data
function feature.ResetData()
	missedAt = {}
	lastResult = nil
	return logbook.ResetData()
end

function feature.Enable()
	if enabled then
		return
	end
	enabled = true
	runSafe(function()
		icon.Create(onIconClick, statusText)
	end)
end

function feature.Disable()
	if not enabled then
		return
	end
	enabled = false
	stop("Stopped")
	runSafe(icon.Free)
end

return feature
