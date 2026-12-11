--[[
this is geometry like highschool geometry.
not geometry like 3d-rendering-geometry.

it's common functions for line/box/plane intersection etc.
--]]
local table = require 'ext.table'
local vec3d = require 'vec-ffi.vec3d'

-- 1- based but key matches typical sideIndex which is 0-based
local dirsForSide = table{
	vec3d(1,0,0),
	vec3d(-1,0,0),
	vec3d(0,1,0),
	vec3d(0,-1,0),
	vec3d(0,0,1),
	vec3d(0,0,-1),
}

local function planeLineIntersectParam(planePt, planeN, linePt, lineDir)
	return (planePt - linePt):dot(planeN) / lineDir:dot(planeN)
end

local function axisAlignedPlaneLineIntersectParam(axis, planePtOnAxis, planeNormalOnAxis, linePt, lineDir)
	local denom = lineDir.s[axis]
	if math.abs(denom) < 1e-7 then return math.huge end
	return ((planePtOnAxis - linePt.s[axis]) * planeNormalOnAxis) / (denom * planeNormalOnAxis)
end

local function lineBoxDist(box, linePt, lineDir, inside)
	inside = inside or false
	-- line intersect with the outer walls of a cube
	local d = math.huge
	local axis
	local sideNormalSignFlag
	for i=0,2 do
		local j = (i+1)%3
		local k = (j+1)%3
		local planeDist, planeNormalOnAxis
		if math.abs(lineDir.s[i]) < 1e-7 then
			-- within epsilon, skip
		else
			if lineDir.s[i] > 0 ~= inside then
				planeDist = box.min.s[i]
				planeNormalOnAxis = -1
			else
				planeDist = box.max.s[i]
				planeNormalOnAxis = 1
			end
			local dxi = axisAlignedPlaneLineIntersectParam(i, planeDist, planeNormalOnAxis, linePt, lineDir)
			if dxi > 0 and dxi < d then
				local ptj = linePt.s[j] + lineDir.s[j] * dxi
				local ptk = linePt.s[k] + lineDir.s[k] * dxi
				if box.min.s[j] <= ptj and ptj < box.max.s[j]
				and box.min.s[k] <= ptk and ptk < box.max.s[k]
				then
					axis = i
					-- why is it sometimes thinking a down-pointing line intersects the bottom when it hits the top of a cube?
					--  Maybe I'm not considering 'inside' when I should be?
					--sideNormalSignFlag = planeNormalOnAxis < 0 and 1 or 0
					-- maybe using lineDir is better, yup
					sideNormalSignFlag = lineDir.s[i] > 0 and 1 or 0
					d = dxi
				end
			end
		end
	end
	-- same as in mesh3d and voxblob
	-- sideIndex is 0-5
	-- bit 0 = negative direction bit
	-- bits 1:2 = 0-2 for xyz, which direction the side is facing
	local sideIndex
	if axis then
		sideIndex = (axis << 1) | sideNormalSignFlag
	end
	return d, sideIndex
end

-- assumes we're already scaled down by voxelVertexScale_x2
local function drawBox(app, box, color)
	local thickness = math.max(1, app.width / 256)
	local epsilon = 1/32
	for i=0,7 do
		for b=0,2 do
			local j = i ~ (1 << b)
			if j > i then
				-- why did I say bit set = min?
				-- looks like mesh lib uses :corner so dont change it
				local ax, ay, az = box:corner_unpack(i)
				if i & 1 == 0 then ax = ax + epsilon else ax = ax - epsilon end
				if i & 2 == 0 then ay = ay + epsilon else ay = ay - epsilon end
				if i & 4 == 0 then az = az + epsilon else az = az - epsilon end
				local bx, by, bz = box:corner_unpack(j)
				if j & 1 == 0 then bx = bx + epsilon else bx = bx - epsilon end
				if j & 2 == 0 then by = by + epsilon else by = by - epsilon end
				if j & 4 == 0 then bz = bz + epsilon else bz = bz - epsilon end
				app:drawSolidLine3D(
					ax, ay, az,
					bx, by, bz,
					color,
					thickness,
					app.paletteMenuTex)
			end
		end
	end
end

--[[
line point closest distance parameter:
r(t) = a + v t
d^2 = (a + v t - x)^2
d^2 = (a-x)^2 - 2(a-x) ⋅ v t + v^2 t^2
∂(d^2)/∂t = 2 (a - x) ⋅ v + 2 v^2 t
minima at:
0 = 2 (a - x) ⋅ v + 2 v^2 t
-2 (a - x) ⋅ v = 2 v^2 t
t = (x - a) ⋅ v / v^2

point on line at closest point to another:
r(t) = a + v * (x - a) ⋅ v / v^2

distance from line's closest point to that point:
|r(t) - a| = |v * (x - a) ⋅ v / v^2|
|r(t) - a| = (x - a) ⋅ v / |v|
--]]
local function linePointClosestParam(linePos, lineDir, pt)
	return lineDir:dotComp(pt.x - linePos.x, pt.y - linePos.y, pt.z - linePos.z)
		/ lineDir:dot(lineDir)
end

return {
	dirsForSide = dirsForSide,
	planeLineIntersectParam = planeLineIntersectParam,
	axisAlignedPlaneLineIntersectParam = axisAlignedPlaneLineIntersectParam,
	lineBoxDist = lineBoxDist,
	linePointClosestParam = linePointClosestParam,
	drawBox = drawBox,
}
