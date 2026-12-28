--[[
I think I'll put the tile-selection widget here,
and use it in mesh3d and voxelmap for tile preview/selection.

TODO if I separate the popup/window from teh content
then I can also put this in the sheet editor
and I can also embed it in the mesh3d for UV-editing ...

--]]
local assert = require 'ext.assert'
local class = require 'ext.class'
local table = require 'ext.table'
local math = require 'ext.math'
local vec2i = require 'vec-ffi.vec2i'
local vec2d = require 'vec-ffi.vec2d'
local sdl = require 'sdl'

local numo9_rom = require 'numo9.rom'
local spriteSize = numo9_rom.spriteSize
local spriteSheetSize = numo9_rom.spriteSheetSize
local spriteSheetSizeInTiles = numo9_rom.spriteSheetSizeInTiles

local TileSelect = class()

--[[
args:
	edit = points to the editor panel using this ui
		used for:
		- edit.app to point back to the app
		- edit.paletteBlobIndex if present for determining what palette to use ...
		- edit.sheetBlobIndex if present for which sheet to use
	onSetTile (optional)
		set this for a callback when .pos changes.

	getMeshIndex = optional, function that returns 0-based mesh3d blob index, for drawing texcoord mesh overlay

TODO 'allowRect' since tilemap select allows a rectangle-box-select for stamping multiple tiles,
 meanwhile mesh3d and voxelmap just need a coordinate for offsetting mesh texture coordiantes.
--]]
function TileSelect:init(args)
	local owner = assert.index(args, 'edit')
	self.edit = owner
	self.onSetTile = args.onSetTile
	self.getMeshIndex = args.getMeshIndex	-- optional, for mesh overlay
	self.getPaletteOffset = args.getPaletteOffset	-- optional

	local UIWidget = require 'numo9.ui.widget'
	self.popup = UIWidget{
		owner = owner,
		pos = {2 * spriteSize.x, 2 * spriteSize.y},
		size = {256 - 2 * spriteSize.x, 256 - 2 * spriteSize.y},
		bgColorIndex = 1,
		borderColorIndex = 10,
		zIndex = 5,
		visibility = 'hidden',
		tooltip = function()
			return self.tooltip
		end,
		events = {
			mousemove = function(popup, e)
				e:stopPropagation()

				local app = owner.app
				local mouseX, mouseY = app:invTransform(app.ram.mousePos:unpack())

				local spriteX = (tonumber(e.sdl.motion.x) - popup.ssbbox.min.x) / (popup.ssbbox.max.x - popup.ssbbox.min.x) * tonumber(spriteSheetSizeInTiles.x)
				local spriteY = (tonumber(e.sdl.motion.y) - popup.ssbbox.min.y) / (popup.ssbbox.max.y - popup.ssbbox.min.y) * tonumber(spriteSheetSizeInTiles.y)

				self.tooltip = math.floor(spriteX)..','..math.floor(spriteY)

				if spriteX < 0 or spriteX >= spriteSheetSizeInTiles.x
				or spriteY < 0 or spriteY >= spriteSheetSizeInTiles.y
				then return end

				if 0 ~= e.sdl.motion.state & sdl.SDL_BUTTON_LMASK then
					self.posUp:set(math.floor(spriteX), math.floor(spriteY))
					self.pos.x = math.min(math.floor(self.posUp.x), math.floor(self.posDown.x))
					self.pos.y = math.min(math.floor(self.posUp.y), math.floor(self.posDown.y))
					self.size.x = math.max(math.floor(self.posUp.x), math.floor(self.posDown.x)) - self.pos.x + 1
					self.size.y = math.max(math.floor(self.posUp.y), math.floor(self.posDown.y)) - self.pos.y + 1
				end

				local spaceDown = app:key'space'
				if spaceDown then
					if app:keyp'space' then
						self.panDownPos:set(mouseX, mouseY)
						self.panPressed = true
					else
						if self.panPressed then
							local winX = 2 * spriteSize.x
							local winY = 2 * spriteSize.y
							local function fbToTileCoord(cx, cy)
								return
									(cx - winX) / (spriteSize.x * self.popup.scale.x) + self.popup.scrollOffset.x / spriteSize.x,
									(cy - winY) / (spriteSize.y * self.popup.scale.y) + self.popup.scrollOffset.y / spriteSize.y
							end


							local tx1, ty1 = fbToTileCoord(mouseX, mouseY)
							local tx0, ty0 = fbToTileCoord(self.panDownPos:unpack())
							-- convert mouse framebuffer pixel movement to sprite texel movement
							local tx = tx1 - tx0
							local ty = ty1 - ty0
							if tx ~= 0 or ty ~= 0 then
								self.popup.scrollOffset.x = self.popup.scrollOffset.x - tx * spriteSize.x
								self.popup.scrollOffset.y = self.popup.scrollOffset.y - ty * spriteSize.y
								self.panDownPos:set(mouseX, mouseY)
							end
						end
					end
				else
					self.panPressed = false
				end
			end,
			mousedown = function(popup, e)
				e:stopPropagation()

				local spriteX = (tonumber(e.sdl.motion.x) - popup.ssbbox.min.x) / (popup.ssbbox.max.x - popup.ssbbox.min.x) * tonumber(spriteSheetSizeInTiles.x)
				local spriteY = (tonumber(e.sdl.motion.y) - popup.ssbbox.min.y) / (popup.ssbbox.max.y - popup.ssbbox.min.y) * tonumber(spriteSheetSizeInTiles.y)

				if spriteX < 0 or spriteX >= spriteSheetSizeInTiles.x
				or spriteY < 0 or spriteY >= spriteSheetSizeInTiles.y
				then return end

				-- TODO rect select
				self.posDown:set(spriteX, spriteY)
				self.posUp:set(spriteX, spriteY)
				self.pos:set(math.floor(spriteX), math.floor(spriteY))
				self.size:set(1, 1)
				if self.onSetTile then
					self:onSetTile()
				end
			end,
			mouseup = function(popup, e)
				e:stopPropagation()
				self.popup.visibility = 'hidden'
			end,
			wheel = function(popup, e)
				e:stopPropagation()
				local spriteX = (tonumber(e.sdl.motion.x) - popup.ssbbox.min.x) / (popup.ssbbox.max.x - popup.ssbbox.min.x) * tonumber(spriteSheetSizeInTiles.x)
				local spriteY = (tonumber(e.sdl.motion.y) - popup.ssbbox.min.y) / (popup.ssbbox.max.y - popup.ssbbox.min.y) * tonumber(spriteSheetSizeInTiles.y)
				if spriteX < 0 or spriteX >= spriteSheetSizeInTiles.x
				or spriteY < 0 or spriteY >= spriteSheetSizeInTiles.y
				then return end

				local function panWheel(dx,dy)	-- dx, dy in screen coords right?
					self.popup.scrollOffset.x = self.popup.scrollOffset.x + dx
					self.popup.scrollOffset.y = self.popup.scrollOffset.y + dy
				end

				local mouseWheelX = -e.sdl.wheel.x
				local mouseWheelY = e.sdl.wheel.y

				local app = owner.app
				local shift = app:key'lshift' or app:key'rshift'
				if shift then
					if mouseWheelY ~= 0 then
						-- 128 is half 256 I guess, which is the sheet size in pixels I guess?
						panWheel(128 / self.popup.scale.x, 128 / self.popup.scale.y)
						local s = math.exp(.1 * mouseWheelY)
						self.popup.scale.x = self.popup.scale.x * s
						self.popup.scale.y = self.popup.scale.y * s
						panWheel(-128 / self.popup.scale.x, -128 / self.popup.scale.y)
					end
				else
					if mouseWheelX ~= 0
					or mouseWheelY ~= 0
					then
						panWheel(
							-spriteSize.x * mouseWheelX,
							-spriteSize.y * mouseWheelY
						)
					end
				end
			end,
		},
	}
	function self.popup.draw(popup)
		-- draw background
		UIWidget.draw(popup)

		local owner = popup.owner
		local app = owner.app

		local paletteOffset = 0
		if self.getPaletteOffset then
			paletteOffset = self:getPaletteOffset()
		end

		local pushPalBlobIndex = app.ram.paletteBlobIndex
		app.ram.paletteBlobIndex = owner.paletteBlobIndex or 0
		app:drawQuad(
			0,
			0,
			popup.size.x,
			popup.size.y,
			-- TODO scrollable pick area ... hmm ...
			-- or TODO use the same scrollable pick area for the sprite editor and the tile editor
			0,		-- tx
			0,		-- ty
			256,	-- tw
			256,	-- th
			0,		-- orientation2D
			owner.sheetBlobIndex,	-- sheetIndex
			paletteOffset,	-- paletteOffset
			-1,		-- transparentIndex
			0,		-- spriteBit
			0xff	-- spriteMask
		)
		app.ram.paletteBlobIndex = pushPalBlobIndex

		self:drawSelected()
	end
	owner:addChild(self.popup)

	self:onCartLoad()
end

function TileSelect:onCartLoad()
	self.popup.visibility = 'hidden'		-- if this is open or not
	self.posDown = vec2d()		-- mouseX/mouseY upon mouse left press, in tiles
	self.posUp = vec2d()		-- mouseX/mouseY while dragging / waiting for a mouse left release, in tiles
	self.pos = vec2i()			-- selected pos, in tiles, upper-left of downPos/upPos
	self.size = vec2i(1,1)		-- selected size, in tiles

	self.panDownPos = vec2d()
	self.popup.scrollOffset:set(0,0)
	self.popup.scale:set(1,1)			-- for zooming
end

-- make a new-UI button:
function TileSelect:makeButton(args)
	local UIButton = require 'numo9.ui.button'
	local owner = self.edit
	return UIButton{
		owner = owner,
		pos = args.buttonPos,
		text = 'T',
		isset = function()
			return self.popup.visibility == 'visible'
		end,
		tooltip = function()
			local tileIndex = self.pos.x | (self.pos.y << 5)
			return 'tile='..tileIndex
		end,
		events = {
			click = function()
				if self.popup.visibility == 'hidden' then
					self.popup.visibility = 'visible'
				else
					self.popup.visibility = 'hidden'
				end
			end,
		},
	}
end

function TileSelect:drawSelected()
	local edit = self.edit
	local app = edit.app

	local colorIndex = 0x1f
	local thickness = math.clamp(app.width / 256, 1, 2)
	local function tc(vtx)
		return
			tonumber(vtx.u + (edit.tileSel.pos.x << 3)) / 256 * self.popup.size.x,
			tonumber(vtx.v + (edit.tileSel.pos.y << 3)) / 256 * self.popup.size.x
	end
	-- draw the texcoords offset by the getMeshIndex tileSel.pos etc
	local mesh3DIndex = self.getMeshIndex and self:getMeshIndex()
	local mesh = mesh3DIndex and app.blobs.mesh3d[mesh3DIndex+1]
	if not mesh then
		-- no mesh3d? just draw a rect
		app:drawBorderRect(
			self.pos.x * spriteSize.x / 256 * self.popup.size.x,
			self.pos.y * spriteSize.y / 256 * self.popup.size.x,
			self.size.x * spriteSize.x / 256 * self.popup.size.x,
			self.size.y * spriteSize.y / 256 * self.popup.size.x,
			13,
			nil,
			app.paletteMenuTex
		)
	else
		-- mesh3d? draw its texcoords
		local vtxs = mesh:getVertexPtr()
		for ti=0,#mesh.triList-1 do
			local i,j,k = mesh.triList.v[ti]:unpack()
			local u1, v1 = tc(vtxs + i)
			local u2, v2 = tc(vtxs + j)
			local u3, v3 = tc(vtxs + k)
			local triColor = self.selectedTriIndexSet and self.selectedTriIndexSet[ti] and 0x1a or colorIndex
			app:drawSolidLine(u1, v1, u2, v2, triColor, thickness, app.paletteMenuTex)
			app:drawSolidLine(u2, v2, u3, v3, triColor, thickness, app.paletteMenuTex)
			app:drawSolidLine(u3, v3, u1, v1, triColor, thickness, app.paletteMenuTex)
		end
	end
end

return TileSelect
