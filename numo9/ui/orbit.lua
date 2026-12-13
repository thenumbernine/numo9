-- putting the orbit stuff that editmesh3d and editvoxelmap both use into here
-- TODO tempted to make this a proper UI component i.e. it includes the viewport and clipping stuff too
local ffi = require 'ffi'
local class = require 'ext.class'
local vec2i = require 'vec-ffi.vec2i'
local vec3d = require 'vec-ffi.vec3d'
local quatd = require 'vec-ffi.quatd'
local gl = require 'gl'

local numo9_rom = require 'numo9.rom'
local matArrType = numo9_rom.matArrType
local clipMax = numo9_rom.clipMax

local Orbit = class()

function Orbit:init(app)
	self.app = app

	self.angle = quatd()
	self.orbit = vec3d()
	self.pos = vec3d()

	-- have to store as a memeber becuase it is used from beginDraw to endDraw
	self.modelMatPush = matArrType()
	self.viewMatPush = matArrType()
	self.projMatPush = matArrType()

	self.ortho = false	-- should this be part of 'reset' as well?
	self:reset()
end

function Orbit:reset()
	self.scale = 1
	self.moveSpeed = .3
	self.orthoWidth = 1.2
	self.angle:fromAngleAxis(1,0,0,30)
	self.orbit:set(0,0,0)
	self.pos:set(self.orbit)
		:madToComp(1.5, self.angle:zAxisUnpack())
	return self
end

function Orbit:beginDraw()
	local app = self.app

	--app:drawSolidRect(0, 8, 256, 256, 0x28, nil, nil, app.paletteMenuTex)
--self:guiSetClipRect(0, 8, 256, 256)

	-- use video's clear so it clears the light depth buf as well (when lighting is enabled)
	-- also clearScreen will flush tris
	-- then again TODO this  might be what caused the lighting + click save to mess up ...
	app:clearScreen(nil, nil, true)
	gl.glEnable(gl.GL_DEPTH_TEST)

	ffi.copy(self.modelMatPush, app.ram.modelMat, ffi.sizeof(self.modelMatPush))
	ffi.copy(self.viewMatPush, app.ram.viewMat, ffi.sizeof(self.viewMatPush))
	ffi.copy(self.projMatPush, app.ram.projMat, ffi.sizeof(self.projMatPush))

	local ar = app.width / app.height

	-- draw orientation widget
	app:matident()
	app:matident(1)
	app:matident(2)
	app:matortho(-(22 * ar - 2), 2, -20, 2)

	-- TODO why does my quat lib use degrees? smh
	local x,y,z,th = self.angle:toAngleAxis():unpack()
	app:matrot(-math.rad(th), x, y, z, 1)	-- -th or +th?

	local thickness = math.max(1, app.width / 256)
	app:drawSolidLine3D(0, 0, 0, 1, 0, 0, 0x19, thickness, app.paletteMenuTex)
	app:drawSolidLine3D(0, 0, 0, 0, 1, 0, 0x1a, thickness, app.paletteMenuTex)
	app:drawSolidLine3D(0, 0, 0, 0, 0, 1, 0x1c, thickness, app.paletteMenuTex)

	app:matident()
	app:matident(1)
	app:matident(2)
	if self.ortho then
		local r = self.orthoWidth
		local zn, zf = -1000, 1000
		app:matortho(
			-ar * r,
			ar * r,
			-r,
			r,
			zn, zf)
		-- notice this is flipping y ... hmm TODO do that in matortho? idk...
	else
		local zn, zf = .1, 1000
		app:matfrustum(
			-ar * zn, ar * zn,
			-zn, zn,
			zn, zf)
	end

	app:matrot(-math.rad(th),x,y,z, 1)
	app:mattrans(-self.pos.x, -self.pos.y, -self.pos.z, 1)
	app:matscale(self.scale, self.scale, self.scale, 1)
end

function Orbit:endDraw()
	local app = self.app
	ffi.copy(app.ram.modelMat, self.modelMatPush, ffi.sizeof(self.modelMatPush))
	app:onModelMatChange()
	ffi.copy(app.ram.viewMat, self.viewMatPush, ffi.sizeof(self.viewMatPush))
	app:onViewMatChange()
	ffi.copy(app.ram.projMat, self.projMatPush, ffi.sizeof(self.projMatPush))
	app:onProjMatChange()
--self:guiSetClipRect(0, 0, clipMax, clipMax)
	-- flush before disable depth test so the flush will use depth test...
	app:triBuf_flush()
	gl.glDisable(gl.GL_DEPTH_TEST)
end

function Orbit:handleInput()
	local app = self.app

	local dx = app.ram.mousePos.x - app.ram.lastMousePos.x
	local dy = app.ram.mousePos.y - app.ram.lastMousePos.y

	local alt = app:key'lalt' or app:key'ralt'
	local uikey = app:uikey()

	-- this is for voxelmap:
	-- block all if ctrl or alt are used
	-- (leaving shift for the editor to use for the dropper)
	-- TODO maybe use right mouse here (in combination with some modifier keys that the editor doesn't use ...)
	local mouseHandled = alt or uikey

	local height = 256
	if app:key'mouse_left'
	and (dx ~= 0 or dy ~= 0)
	then
		-- pan
		if uikey and alt then
			local dist = (self.pos - self.orbit):length()
			self.orbit = self.orbit + self.angle:rotate(vec3d(-dx,dy,0) * (dist / height))
			self.pos = self.angle:zAxis() * dist + self.orbit
		-- rotate
		elseif uikey then
			self.angle = self.angle * quatd():fromAngleAxis(-dy,-dx, 0, 3*math.sqrt(dx^2+dy^2))
			self.pos = self.angle:zAxis() * (self.pos - self.orbit):length() + self.orbit
		-- zoom
		elseif alt then
			if self.ortho then
				self.scale = self.scale * math.exp(.1 * dy)
			else
				self.pos = (self.pos - self.orbit) * math.exp(dy * -.03) + self.orbit
			end
		end
	end

	return mouseHandled
end

function Orbit:handleMouseMove()
	local app = self.app

	local dx = app.ram.mousePos.x - app.ram.lastMousePos.x
	local dy = app.ram.mousePos.y - app.ram.lastMousePos.y

	local alt = app:key'lalt' or app:key'ralt'
	local uikey = app:uikey()

	local height = 256
	if app:key'mouse_left'
	and (dx ~= 0 or dy ~= 0)
	then
		-- pan
		if uikey and alt then
			local dist = (self.pos - self.orbit):length()
			self.orbit = self.orbit + self.angle:rotate(vec3d(-dx,dy,0) * (dist / height))
			self.pos = self.angle:zAxis() * dist + self.orbit
		-- rotate
		elseif uikey then
			self.angle = self.angle * quatd():fromAngleAxis(-dy,-dx, 0, 3*math.sqrt(dx^2+dy^2))
			self.pos = self.angle:zAxis() * (self.pos - self.orbit):length() + self.orbit
		-- zoom
		elseif alt then
			if self.ortho then
				self.scale = self.scale * math.exp(.1 * dy)
			else
				self.pos = (self.pos - self.orbit) * math.exp(dy * -.03) + self.orbit
			end
		end
	end
end

-- handle the wasd ijkl and 0-9 keys
function Orbit:handleKeys(edit)
	local app = self.app

	-- wasd should have been esdf ...
	-- home row!
	if app:key'w' then
		if self.ortho then
			self.orthoWidth = self.orthoWidth * math.exp(-.1 * self.moveSpeed)
		else
			local x,y,z = self.angle:zAxisUnpack()
			self.pos:madToComp(-self.moveSpeed, x,y,z)
			self.orbit:madToComp(-self.moveSpeed, x,y,z)
		end
	end
	if app:key's' then
		if self.ortho then
			self.orthoWidth = self.orthoWidth * math.exp(.1 * self.moveSpeed)
		else
			local x,y,z = self.angle:zAxisUnpack()
			self.pos:madToComp(self.moveSpeed, x,y,z)
			self.orbit:madToComp(self.moveSpeed, x,y,z)
		end
	end
	if app:key'a' then
		local x,y,z = self.angle:xAxisUnpack()
		self.pos:madToComp(-self.moveSpeed, x,y,z)
		self.orbit:madToComp(-self.moveSpeed, x,y,z)
	end
	if app:key'd' then
		local x,y,z = self.angle:xAxisUnpack()
		self.pos:madToComp(self.moveSpeed, x,y,z)
		self.orbit:madToComp(self.moveSpeed, x,y,z)
	end
	if app:key'q' then
		local x,y,z = self.angle:yAxisUnpack()
		self.pos:madToComp(self.moveSpeed, x,y,z)
		self.orbit:madToComp(self.moveSpeed, x,y,z)
	end
	if app:key'e' then
		local x,y,z = self.angle:yAxisUnpack()
		self.pos:madToComp(-self.moveSpeed, x,y,z)
		self.orbit:madToComp(-self.moveSpeed, x,y,z)
	end

	local turnSpeed = 3
	if app:key'i' then
		self.angle:mulRTo(quatd.fromAngleAxisComp(1, 0, 0, turnSpeed))
		self.orbit:madObjComp(self.pos, -self.pos:distance(self.orbit), self.angle:zAxisUnpack())
	end
	if app:key'k' then
		self.angle:mulRTo(quatd.fromAngleAxisComp(-1, 0, 0, turnSpeed))
		self.orbit:madObjComp(self.pos, -self.pos:distance(self.orbit), self.angle:zAxisUnpack())
	end
	if app:key'j' then
		self.angle:mulRTo(quatd.fromAngleAxisComp(0, 1, 0, turnSpeed))
		self.orbit:madObjComp(self.pos, -self.pos:distance(self.orbit), self.angle:zAxisUnpack())
	end
	if app:key'l' then
		self.angle:mulRTo(quatd.fromAngleAxisComp(0, -1, 0, turnSpeed))
		self.orbit:madObjComp(self.pos, -self.pos:distance(self.orbit), self.angle:zAxisUnpack())
	end
	if app:key'u' then
		self.angle:mulRTo(quatd.fromAngleAxisComp(0, 0, 1, turnSpeed))
		self.orbit:madObjComp(self.pos, -self.pos:distance(self.orbit), self.angle:zAxisUnpack())
	end
	if app:key'o' then
		self.angle:mulRTo(quatd.fromAngleAxisComp(0, 0, -1, turnSpeed))
		self.orbit:madObjComp(self.pos, -self.pos:distance(self.orbit), self.angle:zAxisUnpack())
	end

	for ch = 1,10 do
		if app:keyp( string.char(('0'):byte() + (ch % 10)) ) then
			self.moveSpeed = 10 ^ ((ch - 6) / 4)
		end
	end
end

return Orbit
