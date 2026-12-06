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
	pos = {x,y,z} mattrans / center of object
	scale = {x,y,z} matscale /coord-system-scale of an object
	angle = {x,y,z,w} matrot / quaternion rotation of object
	bbox = {{x,y,z},{x,y,z}} min/max extent around pos

--]]
local vec3d = require 'vec-ffi.vec3d'
local box3d = require 'vec-ffi.box3d'

local Orbit = require 'numo9.ui.orbit'

local numo9_geometry = require 'numo9.geometry'
local drawBox = numo9_geometry.drawBox
local EditLevel = require 'numo9.ui':subclass()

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
	else
		self.levelData = assert(load(self.codeBlob:toBinStr()))()
	end
end

local objColor = 12

local function readvec(v)
	return
		v.x or v[1] or 0,
		v.y or v[2] or 0,
		v.z or v[3] or 0
end

function EditLevel:update()
	local app = self.app

	EditLevel.super.update(self)

	if not self.codeBlob then
		app:drawMenuText("specify a code blob: number or require path", 4, 128)
	elseif type(self.levelData) ~= 'table' then
		app:drawMenuText("got level data of type "..type(self.levelData), 4,128)
	else
		app:drawMenuText(#self.levelData.." objects", 4, 16)

		self.orbit:beginDraw()

		for _,o in ipairs(self.levelData) do
			-- draw object here
			local pos = o.pos
			if pos then
				local x, y, z = readvec(pos)
				local size = o.size
				if size then
					local sx, sy, sz = readvec(size)
					drawBox(app,
						box3d(
							vec3d(x,y,z),
							vec3d(x+sx,y+sy,z+sz)
						), objColor)
				else
					app:drawSolidLine3D(
						x - 1, y, z,
						x + 1, y, z,
						objColor, 1, app.paletteMenuTex)
					app:drawSolidLine3D(
						x, y - 1, z,
						x, y + 1, z,
						objColor, 1, app.paletteMenuTex)
					app:drawSolidLine3D(
						x, y, z - 1,
						x, y, z + 1,
						objColor, 1, app.paletteMenuTex)

					local bbox = o.bbox
					if bbox then
						local min = bbox.min or bbox[1]
						local max = bbox.max or bbox[2]
						if min and max then
							local mx, my, mz = readvec(min)
							local nx, ny, nz = readvec(max)
							drawBox(app, box3d(
								vec3d(x+mx, y+my, z+mz),
								vec3d(x+nx, y+ny, z+ny)
							), objColor)
						end
					end
				end
			end
		end

		self.orbit:endDraw()

		self.orbit:handleKeys(self)
	end

	self:newUI_update()
end

return EditLevel
