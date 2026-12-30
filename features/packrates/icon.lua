local api = require("api")
local settings = require("PlayerDB/settings")

-- A trade pack (images/packrates.png). Click to read the rates; while they are read the pack is replaced
-- by a spinning wheel and a click stops it, then a tick when done. Drag it to move it.
-- The wheel is one sprite sheet (images/spinner.png, 8 frames of 64x64 in a row); SetCoords moves along it.
local icon = {}

local IMAGE_DIR = api.baseDir .. "/PlayerDB/images/"
local PACK = IMAGE_DIR .. "packrates.png"
-- the pack with a green tick, shown for DONE_MS after a full update
local PACK_DONE = IMAGE_DIR .. "packrates_done.png"
local DONE_MS = 5 * 1000
local SPINNER = IMAGE_DIR .. "spinner.png"
local SPINNER_FRAMES = 8
local SPINNER_FRAME_SIZE = 64
local SPINNER_FRAME_MS = 100
-- position kept in the addon settings (settings.lua)
local POSITION_X = "PackRatesIconX"
local POSITION_Y = "PackRatesIconY"
local ICON_SIZE = 32
local DEFAULT_X = 400
local DEFAULT_Y = 580

local window = nil
local image = nil
local spinnerImage = nil
local doneImage = nil
-- called when the icon is clicked
local clickFn = nil
-- returns the tooltip's status text
local statusFn = nil
local busy = false
-- bumped whenever the spinner starts or stops; an older frame timer sees a newer id and stops
local spinnerId = 0
-- same for the tick timer; bumped when an update starts, so the tick can't cut its spinner short
local doneId = 0
local TOOLTIP_REFRESH_MS = 1000
-- bumped on every hover change; a refresh loop from an earlier hover sees a newer id and stops
local hoverId = 0

local function loadPosition()
	local x, y = tonumber(settings.Get(POSITION_X)), tonumber(settings.Get(POSITION_Y))
	if x ~= nil and y ~= nil then
		return x, y
	end
	return DEFAULT_X, DEFAULT_Y
end

local function savePosition()
	local x, y = window:GetEffectiveOffset()
	if x == nil or y == nil then
		return
	end
	settings.Update(POSITION_X, math.floor(x + 0.5))
	settings.Update(POSITION_Y, math.floor(y + 0.5))
end

local function tooltipText()
	return "Pack rates\n" .. statusFn()
end

local function attachDrag(widget)
	function widget:OnDragStart()
		window:StartMoving()
		api.Cursor:ClearCursor()
		api.Cursor:SetCursorImage(CURSOR_PATH.MOVE, 0, 0)
	end
	widget:SetHandler("OnDragStart", widget.OnDragStart)
	function widget:OnDragStop()
		window:StopMovingOrSizing()
		api.Cursor:ClearCursor()
		savePosition()
	end
	widget:SetHandler("OnDragStop", widget.OnDragStop)
	if widget.RegisterForDrag ~= nil then
		widget:RegisterForDrag("LeftButton")
	end
	widget:EnableDrag(true)
end

local function showTooltip(button)
	local x, y = button:GetEffectiveOffset()
	-- clear first so the client redraws the text instead of keeping the old tooltip
	api.Interface:SetTooltipOnPos("", button, 0, 0)
	api.Interface:SetTooltipOnPos(tooltipText(), button, x + button:GetWidth(), y)
end

-- keeps the progress ticking while the mouse stays on the icon
local function refreshTooltip(button, id)
	api:DoIn(TOOLTIP_REFRESH_MS, function()
		if id ~= hoverId or window == nil then
			return -- mouse left or unloaded
		end
		pcall(showTooltip, button)
		refreshTooltip(button, id)
	end)
end

-- invisible button over the icon, for the hover tooltip and click
local function createHoverArea()
	local button = window:CreateChildWidget("button", "PlayerDBPackRatesIconHover", 0, true)
	button:AddAnchor("TOPLEFT", window, 0, 0)
	button:SetExtent(ICON_SIZE, ICON_SIZE)
	function button:OnEnter()
		hoverId = hoverId + 1
		showTooltip(button)
		refreshTooltip(button, hoverId)
	end
	button:SetHandler("OnEnter", button.OnEnter)
	function button:OnLeave()
		hoverId = hoverId + 1
		api.Interface:SetTooltipOnPos("", button, 0, 0)
	end
	button:SetHandler("OnLeave", button.OnLeave)
	function button:OnClick()
		if clickFn ~= nil then
			clickFn()
		end
		pcall(showTooltip, button)
	end
	button:SetHandler("OnClick", button.OnClick)
	attachDrag(button)
	button:Show(true)
end

-- onClick() is called when the icon is clicked; getStatus() returns the tooltip's status text
function icon.Create(onClick, getStatus)
	if window ~= nil then
		return
	end
	clickFn = onClick
	statusFn = getStatus
	local x, y = loadPosition()
	window = api.Interface:CreateEmptyWindow("PlayerDBPackRatesIcon")
	window:AddAnchor("TOPLEFT", "UIParent", x, y)
	window:SetExtent(ICON_SIZE, ICON_SIZE)
	window:SetCloseOnEscape(false)

	image = window:CreateImageDrawable("PlayerDBPackRatesIconImage", "artwork")
	image:AddAnchor("TOPLEFT", window, 0, 0)
	image:SetExtent(ICON_SIZE, ICON_SIZE)
	image:SetTexture(PACK)
	image:Show(true)

	spinnerImage = window:CreateImageDrawable("PlayerDBPackRatesIconSpinner", "artwork")
	spinnerImage:AddAnchor("TOPLEFT", window, 0, 0)
	spinnerImage:SetExtent(ICON_SIZE, ICON_SIZE)
	spinnerImage:SetTexture(SPINNER)
	spinnerImage:SetCoords(0, 0, SPINNER_FRAME_SIZE, SPINNER_FRAME_SIZE)
	spinnerImage:Show(false)

	doneImage = window:CreateImageDrawable("PlayerDBPackRatesIconDone", "artwork")
	doneImage:AddAnchor("TOPLEFT", window, 0, 0)
	doneImage:SetExtent(ICON_SIZE, ICON_SIZE)
	doneImage:SetTexture(PACK_DONE)
	doneImage:Show(false)
	createHoverArea()
	attachDrag(window)

	window:Show(true)
end

-- frame is 0-based: the nth 64px slice of the sheet
local function showFrame(frame)
	spinnerImage:SetCoords(frame * SPINNER_FRAME_SIZE, 0, SPINNER_FRAME_SIZE, SPINNER_FRAME_SIZE)
end

local function spin(id, frame)
	api:DoIn(SPINNER_FRAME_MS, function()
		if id ~= spinnerId or spinnerImage == nil then
			return -- stopped or unloaded
		end
		frame = (frame + 1) % SPINNER_FRAMES
		showFrame(frame)
		spin(id, frame)
	end)
end

-- Reading rates: the pack turns into a spinning wheel. Stopped: back to the pack.
function icon.SetBusy(isBusy)
	if isBusy == busy then
		return
	end
	busy = isBusy
	spinnerId = spinnerId + 1
	if image == nil or spinnerImage == nil then
		return
	end
	if busy then
		doneId = doneId + 1
		doneImage:Show(false)
		image:Show(false)
		showFrame(0)
		spinnerImage:Show(true)
		spin(spinnerId, 0)
	else
		spinnerImage:Show(false)
		image:Show(true)
	end
end

-- All rates read: the pack shows a tick for DONE_MS, then goes back to the plain pack.
function icon.SetDone()
	busy = false
	spinnerId = spinnerId + 1
	doneId = doneId + 1
	if image == nil or spinnerImage == nil or doneImage == nil then
		return
	end
	spinnerImage:Show(false)
	image:Show(false)
	doneImage:Show(true)
	local id = doneId
	api:DoIn(DONE_MS, function()
		if id ~= doneId or doneImage == nil then
			return -- a new update started, or unloaded
		end
		doneImage:Show(false)
		image:Show(true)
	end)
end

function icon.Free()
	if window == nil then
		return
	end
	-- stop a running spinner and tooltip refresh, then hide before freeing (as WorldSatNav unloads its windows)
	spinnerId = spinnerId + 1
	doneId = doneId + 1
	hoverId = hoverId + 1
	window:Show(false)
	api.Interface:Free(window)
	window = nil
	image = nil
	spinnerImage = nil
	doneImage = nil
	clickFn = nil
	statusFn = nil
	busy = false
end

return icon
