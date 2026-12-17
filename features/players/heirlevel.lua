-- Heir level of any player unit, party/raid member or not.
-- GetUnitInfoById only fills heirLevel for team members, but the game's own target frame reads it
-- for everyone: its UpdateLevel (game/scripts/x2ui/unitframe/unitframe.lua) only uses self.target,
-- X2Unit:UnitLevel, X2Unit:UnitHeirLevel and self:SetLevel(level, heirLevel, showHeirFrame).
-- It is called here with a stand-in self, so the real frame is never changed (wrapping the frame's
-- functions hard locked the game in testing).
local heirlevel = {}

local TARGET_FRAME_ID = 2 -- UIC.TARGET_UNITFRAME

local function getUpdateLevel()
	local ok, fn = pcall(function()
		return ADDON:GetContent(TARGET_FRAME_ID).UpdateLevel
	end)
	if ok and type(fn) == "function" then
		return fn
	end
	return nil
end

-- heir level (number, 0 when none earned) of a unit token ("target", "team3", ...), or nil when it
-- can't be read
function heirlevel.Read(unit)
	local updateLevel = getUpdateLevel()
	if updateLevel == nil then
		return nil
	end
	local heir = nil
	local standIn = {
		target = unit,
		SetLevel = function(_, _, heirLevel)
			heir = heirLevel
		end,
	}
	if not pcall(updateLevel, standIn) then
		return nil
	end
	heir = tonumber(heir)
	if heir == nil or heir < 0 then
		return nil
	end
	return heir
end

return heirlevel
