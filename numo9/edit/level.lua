--[[
level editor.
draws entities based on properties (sprite, tilemap, etc).
allows editing some properties visually (pos, size, etc)

what properties per what blobs should we allow to edit...
blob:
- sprite
	property: (readme arg name):
	size			(tilesWide, tilesHigh)
	pos				(screenX, screenY ... z <-> mattrans)
	scale			(scaleX, scaleY)
	angle			(not an arg / matrot)
	sprite			(spriteIndex)
	sheet			(high bits of spriteIndex)
	orientation2D
	palette			(not an arg.  ram.paletteBlobIndex)
	paletteOffset
	transparentIndex
	spriteBit
	spriteMask

- tilemap
	tileBBox		(tileX, tileY, tilesWide, tilesHigh)
	pos				(screenX, screenY ... z <-> mattrans)
	scale			(not an arg / matscale)
	angle			(not an arg / matrot)
	tilemap			(tilemapIndex)
	sheet			(sheetIndex)
	palette			(not an arg.  ram.paletteBlobIndex)
	tilemapIndexOffset
	draw16x16Sprites
- brush ... is defined in-code
	brush			(brushIndex)
	sheet			(sheetBlobIndex)
	palette			(not an arg.  ram.paletteBlobIndex)
	size			(tilesWide, tilesHigh)
	pos				(screenX, screenY ... z <-> mattrans)
	scale			(not an arg / matscale)
	angle			(not an arg / matrot)
	orientation2D
	draw16x16Sprites
- brushmap ... is a collection of brushes, and can be merged into this.
- mesh3d (notice, coords are 1:1 with original scale, which is +-8192)
	pos				(not an arg / mattrans)
	scale			(not an arg / matscale)
	angle			(not an arg / matrot)
	mesh3d			(mesh3DIndex)
	sheet			(sheetIndex)
	palette			(not an arg.  ram.paletteBlobIndex)
	uvofs			(uofs, vofs)
	palette			(not an arg.  ram.paletteBlobIndex)
	paletteOffset
	transparentIndex
	spriteBit
	spriteMask
- voxel (this is mesh3d but scaled down by 8192 & with orientation3D support)
	- same as above but also:
	orientation3D
- voxelmap
	pos				(not an arg / mattrans)
	scale			(not an arg / matscale)
	angle			(not an arg / matrot)
	voxel			(voxelmapIndex)
	sheet			(sheetIndex)
	palette			(not an arg.  ram.paletteBlobIndex)
	paletteOffset
- voxcolormap
	pos				(not an arg / mattrans)
	scale			(not an arg / matscale)
	angle			(not an arg / matrot)
	voxColorMap		(voxColorMapIndex)
	palette			(paletteIndex)
	paletteOffset

- in general ...
	class = associated classname internally used
		- maybe another predefined `numo9_` global var that maps classname to aforementioned builtin properties?
		- maybe do it so that require (obj.class) .properties... would give the aforementioned builtin properties?
	pos = {x,y,z} mattrans / center of object
	scale = {x,y,z} matscale /coord-system-scale of an object
	angle = {x,y,z,w} matrot / quaternion rotation of object
	bbox = {{x,y,z},{x,y,z}} min/max extent around pos

--]]
local ffi = require 'ffi'
local xpcall = require 'ext.xpcall'{xpcall=xpcall}	-- don't let the env default to _G...
local vec3d = require 'vec-ffi.vec3d'
local box3d = require 'vec-ffi.box3d'

local Orbit = require 'numo9.ui.orbit'

local numo9_geometry = require 'numo9.geometry'
local drawBox = numo9_geometry.drawBox
local EditLevel = require 'numo9.ui':subclass()

local numo9_rom = require 'numo9.rom'
local matArrType = numo9_rom.matArrType

local UITextField = require 'numo9.ui.textfield'

function EditLevel:init(args)
	EditLevel.super.init(self, args)

	-- undo?

	self:newUI_setup()
	self:newUI_addEditTabs()

	local app = self.app

	self.codeTextField = UITextField{
		owner = self,
		pos = {0, 8},
		width = 256,
		events = {
			change = function(target, e)
				local modname = target.value
				local fn = modname:gsub('%.', '/')
				self.codeBlob = app.codeBlobForFilename[fn..'.lua']
					or app.codeBlobForFilename[fn..'.rua']
				-- or if it's just a number (and no 'require #' exists) then just use that blob #
				if not self.codeBlob then
					local index = tonumber(target.value)
					if index then
						self.codeBlob = app.blobs.code[1+index]
					end
				end
				self:refreshCodeBlob()
			end,
		},
	}
	self:addChild(self.codeTextField)

	self:onCartLoad()
end

function EditLevel:onCartLoad()
	local app = self.app
	self.codeTextField.value = ''
	self.codeBlob = nil

	self.orbit = Orbit(self.app)
	self.orbit.pos.z = 5

	self:refreshCodeBlob()
end

function EditLevel:refreshCodeBlob()
	if not self.codeBlob then
		self.levelData = nil
		self.levelLoadErr = nil
	else
		xpcall(function()
			self.levelData = assert(load(self.codeBlob:toBinStr()))()
		end, function(err)
			self.levelLoadErr = err..'\n'..debug.traceback()
		end)
	end
end

local objColor = 12

local function readvec(v)
	return
		v.x or v[1] or 0,
		v.y or v[2] or 0,
		v.z or v[3] or 0
end

local b = box3d()
local modelMatPush = matArrType()
function EditLevel:update()
	local app = self.app
	local ram = app.ram
	local gameEnv = app.gameEnv

	-- accepts object
	local editorDrawObject = gameEnv and gameEnv.numo9_editorDrawObject
	if type(editorDrawObject) ~= 'function' then editorDrawObject = nil end

	EditLevel.super.update(self)

	if not self.codeBlob then
		app:drawMenuText("specify a code blob: number or require path", 4, 128)
	elseif type(self.levelData) ~= 'table' then
		app:drawMenuText("got level data of type "..type(self.levelData), 4, 128)
		if self.levelLoadErr then
			app:drawMenuText(self.levelLoadErr, 0, 16)
		end
	else
		self.orbit:beginDraw()

		for objIndex,o in ipairs(self.levelData) do
			local color = objColor
			-- draw object here
			local pos = o.pos
			if pos then
				local x, y, z = readvec(pos)
				local size = o.size
				if size then
					local sx, sy, sz = readvec(size)
					b.min.x, b.min.y, b.min.z = x,y,z
					b.max.x, b.max.y, b.max.z = x+sx,y+sy,z+sz
					drawBox(app, b, color)
				else
					app:drawSolidLine3D(
						x - .5, y, z,
						x + .5, y, z,
						color, 1, app.paletteMenuTex)
					app:drawSolidLine3D(
						x, y - .5, z,
						x, y + .5, z,
						color, 1, app.paletteMenuTex)
					app:drawSolidLine3D(
						x, y, z - .5,
						x, y, z + .5,
						color, 1, app.paletteMenuTex)

					local bbox = o.bbox
					if bbox then
						local min = bbox.min or bbox[1]
						local max = bbox.max or bbox[2]
						if min and max then
							local mx, my, mz = readvec(min)
							local nx, ny, nz = readvec(max)
							b.min.x, b.min.y, b.min.z = x+mx, y+my, z+mz
							b.max.x, b.max.y, b.max.z = x+nx, y+ny, z+ny
							drawBox(app, b, color)
						end
					end
				end
			end

			if editorDrawObject
			--or o.class
			then
				ffi.copy(modelMatPush, ram.modelMat, ffi.sizeof(modelMatPush))
				-- should I even mattrans?
				app:mattrans(x,y,z)

				local res, msg = xpcall(editorDrawObject, nil, o, self.levelData)
				if not res then print(msg) end

				--[[[
				if o.class then
					app:matscale(-1/8, -1/8, 1/8)
					-- now draw a classname? maybe?
					-- billboard rotate?
					-- (same as drawVoxel)
					local v = ram.viewMat
					local v0, v1, v2  = v.ptr[0], v.ptr[1], v.ptr[ 2]
					local v4, v5, v6  = v.ptr[4], v.ptr[5], v.ptr[ 6]
					local v8, v9, v10 = v.ptr[8], v.ptr[9], v.ptr[10]

					-- normalize rows
					local ilvx = 1 / math.sqrt(v0 * v0 + v4 * v4 + v8  * v8 )
					local ilvy = 1 / math.sqrt(v1 * v1 + v5 * v5 + v9  * v9 )
					local ilvz = 1 / math.sqrt(v2 * v2 + v6 * v6 + v10 * v10)

					-- multiply
					local m = ram.modelMat
					local m0, m1, m2  = m.ptr[0], m.ptr[1], m.ptr[ 2]
					local m4, m5, m6  = m.ptr[4], m.ptr[5], m.ptr[ 6]
					local m8, m9, m10 = m.ptr[8], m.ptr[9], m.ptr[10]

					-- x axis
					m.ptr[0] = (v0 * m0 + v4 * m4 + v8  * m8) * ilvx
					m.ptr[4] = (v1 * m0 + v5 * m4 + v9  * m8) * ilvy
					m.ptr[8] = (v2 * m0 + v6 * m4 + v10 * m8) * ilvz

					-- y axis
					m.ptr[1] = (v0 * m1 + v4 * m5 + v8  * m9) * ilvx
					m.ptr[5] = (v1 * m1 + v5 * m5 + v9  * m9) * ilvy
					m.ptr[9] = (v2 * m1 + v6 * m5 + v10 * m9) * ilvz

					-- z axis
					m.ptr[ 2] = (v0 * m2 + v4 * m6 + v8  * m10) * ilvx
					m.ptr[ 6] = (v1 * m2 + v5 * m6 + v9  * m10) * ilvy
					m.ptr[10] = (v2 * m2 + v6 * m6 + v10 * m10) * ilvz

					app:drawMenuText(tostring(o.class))
				end
				--]]

				ffi.copy(ram.modelMat, modelMatPush, ffi.sizeof(modelMatPush))
				app:onModelMatChange()
			end
		end

		self.orbit:endDraw()
		app:drawMenuText(#self.levelData.." objects", 4, 16)

		self.orbit:handleKeys(self)
	end

	self:newUI_update()
end

return EditLevel
