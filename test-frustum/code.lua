-- custom megaman mario kart sprite from : https://www.spriters-resource.com/fullview/23197/

local matpush = require 'numo9.matstack'.push
local matpop = require 'numo9.matstack'.pop
local getScreenSize = require 'numo9.screen'.getScreenSize
local range = require 'ext.range'
local Lights = require 'numo9.lights'

zn, zf = 1, 100
zo = 10
viewDist = 2
viewAlt = 2

--HD2DFlags = 0	-- nah
--HD2DFlags = 1 | 4	-- ssao only (TODO does it work without the rest of lighting?)
HD2DFlags = 0x3f
useCSM = true

pokef(ramaddr'ssaoInfluence', 1.5)

math.randomseed(tstamp())

modes = range(0,49):append{255}
--modeIndex = 0	-- rgb565
--modeIndex = 1	-- 8bppindexed ... shows garbage ofc without quantizing
--modeIndex = 2	-- rgb332
modeIndex = #modes-1-- rgb565 native-resolution
mode(modes[modeIndex+1])


-- divided into 180'.  flip the sprite to get the other 180'
spriteIndexForAngle = {
	0, 4, 8, 12,
	128+0, 128+4, 128+8, 128+12,
	256+0, 256+4, 256+8, 256+12,
}

karts = table()
for i=1,10 do
	karts:insert{
		x = math.random()*20,
		y = math.random()*20,
		angle = math.random()*math.pi*2,
	}
end
player = karts[1]
player.angle = math.pi / 4
player.x = 0 --viewDist * math.cos(player.angle)
player.y = 0 --viewDist * math.sin(player.angle)
viewOfs = 0
viewAngle = player.angle

update=||do
	cls()
	local fwdx = math.cos(player.angle)
	local fwdy = math.sin(player.angle)
	local viewAngle = player.angle + viewOfs
	local viewfwdx = math.cos(viewAngle)
	local viewfwdy = math.sin(viewAngle)
	local viewX = player.x - viewDist * viewfwdx
	local viewY = player.y - viewDist * viewfwdy
	local viewZ = viewAlt

	matident()
	matident(1)
	matident(2)
	local w, h = getScreenSize()
	matortho(0, w, h, 0)
	--[[ ortho
	matortho(-zo,zo,-zo,zo)
	--]]
	-- [==[ frustum
	--projection
	text('mode '..modes[modeIndex+1]..': '..w..'x'..h, 0, 0)
	local ar = w / h

	matident()
	matident(1)
	matident(2)
	matfrustum(-ar * zn, ar * zn, -zn, zn, zn, zf)

--[[
8388608, 0, 0, 8388608
0, 8388608, 0, 8388608
0, 0, -66859, -132395
0, 0, -65536, 0
--]]

	local tiltUpAngle = 70
	--[=[ using explicit inverse rotate/translate
	-- inverse-rotate
		-- rot on x axis so now x+ is right and y+ is forward
		-- by default the view is looking along the z axis , and I'm using XY as my drawing coordinates (cuz that's what the tilemap() and spr() use), so Z is up/down by the renderer.
		-- so I have to tilt up to look along the Y+ plane
	matrot(math.rad(tiltUpAngle), 1, 0, 0, 1)
		-- inv-rot by our viewAngle around
		-- add an extra rot of 90' on z axis to put x+ forward.  now we can use exp(i*viewAngle) for our forward vector.
	matrot(-(viewAngle + .5*math.pi), 0, 0, 1, 1)
	-- inverse-translate
	mattrans(-viewX, -viewY, -viewZ, 1)
--[[
tilUpAngle = 70:
0, -8388608, 0, 8388608
-2869073, 0, -7882713, 18415888
62826, 0, -22867, 38991
61583, 0, -22414, 167994

tiltUpAngle = 90:
0, -8388608, 0, 8388608
0, 0, -8388608, 25165824
66859, 0, 0, 1323
65536, 0, 0, 131072
--]]
	--]=]
	-- [=[ using matlookat
	matlookat(
		viewX, viewY, viewZ,
		viewX + viewfwdx * math.sin(math.rad(tiltUpAngle)),
			viewY + viewfwdy * math.sin(math.rad(tiltUpAngle)),
			viewZ - math.cos(math.rad(tiltUpAngle)),	-- TODO pick a 60' slope to match above
		0, 0, 1
	)
--[[[
tiltUpAngle = 70:
0, -8388608, 0, 8388608
-2869073, 0, -7882713, 18415888
62826, 0, -22867, 38993
61583, 0, -22414, 167996

tiltUpAngle = 90:
0, -8388608, 0, 8388608
0, 0, -8388608, 25165824
66859, 0, 0, 1323
65536, 0, 0, 131072
--]]

	--]=]
	-- then per-model:
	-- modelspace translate
	-- modelspace rotate
	--]==]

	poke(ramaddr'HD2DFlags', HD2DFlags)

	-- NOTICE you must setup lights BEFORE rendering geometry or else the lightmap view matrices will be *one frame* out of sync (and you'll notice with any motion)
	--[[
	Lights:beginFrame()
	Lights.sunlight.znear = -10
	Lights.sunlight.zfar = 10
	Lights.sunlight.distance = 0
	Lights.sunlight.pitch = 90
	Lights.sunlight.yaw = -math.deg(player.angle)	-- oh yeah this is x-flipped, so negative it
	Lights:makeSunLight(3, player.x, player.y, 0)
	Lights:endFrame()
	--]]
	-- [[ manually
	local viewMatrixIndex = require 'numo9.matstack'.viewMatrixIndex
	local projMatrixIndex = require 'numo9.matstack'.projMatrixIndex

	-- push the view & proj mats so I can use their functionality for setting up the lighting mats
	matpush(projMatrixIndex)
	matpush(viewMatrixIndex)

	local lights = {
		{orthoSize=4, dist=2},
		{orthoSize=8, dist=2+4+2},
		{orthoSize=16, dist=2+4+8},
	}
	pokew(ramaddr'numLights', #lights)
	for i,light in ipairs(lights) do

		matident(viewMatrixIndex)
		matrot(-player.angle, 0, 0, 1, viewMatrixIndex)
		matrot(-math.rad(45), 1, 0, 0, viewMatrixIndex) -- how to tilt the sunlight...
		mattrans(
			-(player.x + light.dist * fwdx),
			-(player.y + light.dist * fwdy),
			0,
			viewMatrixIndex)

		matident(projMatrixIndex)
		matortho(-light.orthoSize, light.orthoSize, -light.orthoSize, light.orthoSize, -10, 10)	-- projMatrixIndex by default

		local lightAddr = Lights.lightsAddr + (i-1)*Lights.lightStructSize
		pokew(lightAddr + Lights.lightEnabledOffset, 7)
		pokew(lightAddr + Lights.lightHitIncIndexOffset, useCSM and #lights-i+1 or 0)		-- set up CSM to skip to the end of our multiple sunlights if we get a lighting hit
		memcpy(lightAddr + Lights.lightViewMatOffset, ramaddr'viewMat', 64)	-- matrix #1
		memcpy(lightAddr + Lights.lightProjMatOffset, ramaddr'projMat', 64)	-- matrix #2

		pokef(ramaddr'lightAmbientColor', .1)
		pokef(ramaddr'lightAmbientColor'+4, .1)
		pokef(ramaddr'lightAmbientColor'+8, .1)
		-- TODO ... why does this have to be 1,1,1?  I guess everything is flat so...
		-- but nah it really looks like diffuse is ignored over ambient...
		pokef(lightAddr + Lights.lightAmbientColorOffset, .5)
		pokef(lightAddr + Lights.lightAmbientColorOffset+4, .5)
		pokef(lightAddr + Lights.lightAmbientColorOffset+8, .5)
		pokef(lightAddr + Lights.lightDiffuseColorOffset, .5)
		pokef(lightAddr + Lights.lightDiffuseColorOffset+4, .5)
		pokef(lightAddr + Lights.lightDiffuseColorOffset+8, .5)
		pokef(lightAddr + Lights.lightSpecularColorOffset, 0)
		pokef(lightAddr + Lights.lightSpecularColorOffset+4, 0)
		pokef(lightAddr + Lights.lightSpecularColorOffset+8, 0)
		pokef(lightAddr + Lights.lightSpecularColorOffset+12, 5)
		pokef(lightAddr + Lights.lightDistAttenOffset, 1)
		pokef(lightAddr + Lights.lightDistAttenOffset+4, 0)
		pokef(lightAddr + Lights.lightDistAttenOffset+8, 0)
		--pokef(lightAddr + Lights.lightCosAngleRangeOffset, 1)
		--pokef(lightAddr + Lights.lightCosAngleRangeOffset+4, -1)
	end

	matpop(viewMatrixIndex)
	matpop(projMatrixIndex)
	--]]


	--[[ should be centered in [-10,10]^2 ortho or in FOV=45' at z=10 frustum
	ellib(-5,-5,10,10,0xfc)
	rectb(-5,-5,10,10,0xfc)
	--]]
	--[[ equivalent using matrix transforms (i.e. how to use tilemap() with matrix transforms)
	-- mind you this is just 10 "pixels", while tilemap() is gonna draw 8*size or 16*size "pixels"
	mattrans(-40,-40)
	rectb(0,0,80,80,0xfc)
	--[[
	local x = math.cos(time()) * 10
	local y = math.sin(time()) * 10
	rectb(x-.5,y-.5,1,1,0xfc)
	--]]
	-- [[ map
	local mapsize=21
	matpush()
	matscale(1/16,1/16,1/16)
	tilemap(0,0,mapsize,mapsize,0,0,nil,true,1)
	matpop()
	--]]
	--[[
	-- scale-up to equate with tilemap() or spr() calls
	local s=10
	mattrans(-s*16,-s*16,0)
	for j=0,2*s+1 do
		for i=0,2*s+1 do
			ellib(i*16, j*16, 16, 16, 0xfc)
		end
	end
	--]]

	-- [[ draw bilboard sprite
	--[=[
	local depths = karts:mapi(|kart|((kart.x - viewX) * viewfwdx + (kart.y - viewY) * viewfwdy))
	local order = range(#karts):sort(|a,b| depths[a] > depths[b])
	for _,i in ipairs(order) do
		local kart = karts[i]
	--]=]
	-- [=[ depth buffer?
	for _,kart in ipairs(karts) do
	--]=]
		matpush()
		mattrans(kart.x,kart.y, 0)
		matscale(1/32,1/32,1/32)

		-- undo camera viewAngle to make a billboard
		matrot(viewAngle + .5 * math.pi, 0, 0, 1)
		matrot(math.rad(-60), 1, 0, 0)
		-- recenter

		local angleNorm = (-(viewAngle - kart.angle) / math.pi) % 2
		local orientation2D = 0
		if angleNorm > 1 then
			angleNorm = 2 - angleNorm
			orientation2D = 1
		end
		local spriteIndex = spriteIndexForAngle[math.floor(angleNorm * #spriteIndexForAngle) + 1]
		spr(spriteIndex, -16, -32, 4, 4, orientation2D)
		matpop()
	end
	--]]

	flushHD2D()
	cls(nil, true)
	poke(ramaddr'HD2DFlags', 0)

	local spd = .2
	local rot = .03
	if btn'up' then
		player.x += spd * fwdx
		player.y += spd * fwdy
	end
	if btn'down' then
		player.x -= spd * fwdx
		player.y -= spd * fwdy
	end
	if btn'left' then
		player.angle+=rot
	end
	if btn'right' then
		player.angle-=rot
	end
	if btnp'a' then
		modeIndex += 1
		modeIndex %= #modes
		mode(modes[modeIndex+1])
	end
	if btnp'b' then
		modeIndex -= 1
		modeIndex %= #modes
		mode(modes[modeIndex+1])
	end
	if btn'l' then
		viewOfs -= .05
	end
	if btn'r' then
		viewOfs += .05
	end
	if btnp'l2' then
		useCSM = not useCSM
	end
end
