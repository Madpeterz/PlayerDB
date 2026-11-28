local zonestarts = require("PlayerDB/features/forsale/zonestarts")

local zonecoords = {}

-- sextant degrees per world unit (WorldSatNav core/constants.lua)
zonecoords.COORD_COEF = 0.00097657363894522145695357130138029
local LON_OFFSET = -21
local LAT_OFFSET = -28

local function splitDegrees(value, positiveDir, negativeDir)
	local dir = positiveDir
	if value < 0 then
		dir = negativeDir
		value = -value
	end
	local totalSeconds = math.floor(value * 3600 + 0.5)
	return dir, math.floor(totalSeconds / 3600), math.floor((totalSeconds % 3600) / 60), totalSeconds % 60
end

-- same shape as WorldSatNav's location.dat "location" (and locate.DecimalToSextant)
function zonecoords.DecimalToSextant(lon, lat)
	local longitude, degLong, minLong, secLong = splitDegrees(lon, "E", "W")
	local latitude, degLat, minLat, secLat = splitDegrees(lat, "N", "S")
	return {
		longitude = longitude, deg_long = degLong, min_long = minLong, sec_long = secLong,
		latitude = latitude, deg_lat = degLat, min_lat = minLat, sec_lat = secLat,
	}
end

-- world x, y and decimal lon, lat of a zone-local position, or nil when the zone id is not in the table
function zonecoords.Convert(zoneId, x, y)
	local start = zoneId ~= nil and zonestarts[zoneId] or nil
	if start == nil or x == nil or y == nil then
		return nil
	end
	local worldX, worldY = start[1] + x, start[2] + y
	return worldX, worldY, worldX * zonecoords.COORD_COEF + LON_OFFSET, worldY * zonecoords.COORD_COEF + LAT_OFFSET
end

return zonecoords
