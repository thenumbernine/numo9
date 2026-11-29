local ffi = require 'ffi'
local math = require 'ext.math'
local table = require 'ext.table'
local assert = require 'ext.assert'
local vec2i = require 'vec-ffi.vec2i'
local vec2d = require 'vec-ffi.vec2d'
require 'ffi.req' 'c.string'	-- memcmp
local Image = require 'image'
local sdl = require 'sdl'

local clip = require 'numo9.clipboard'

local UIWidget = require 'numo9.ui.widget'
local UIButton = require 'numo9.ui.button'
local UICheckbox = require 'numo9.ui.checkbox'
local UISpinner = require 'numo9.ui.spinner'
local UIRadio = require 'numo9.ui.radio'
local UIBlobSelect = require 'numo9.ui.blobselect'
local UITextField = require 'numo9.ui.textfield'
local Undo = require 'numo9.ui.undo'
local TileSelect = require 'numo9.ui.tilesel'

local numo9_rom = require 'numo9.rom'
local spriteSize = numo9_rom.spriteSize
local frameBufferSize = numo9_rom.frameBufferSize
local frameBufferSizeInTiles = numo9_rom.frameBufferSizeInTiles
local spriteSheetSizeInTiles = numo9_rom.spriteSheetSizeInTiles
local tilemapSize = numo9_rom.tilemapSize
local clipMax = numo9_rom.clipMax


-- size of the map on the screen, in tiles
local mapSizeInTiles = vec2i(frameBufferSizeInTiles:unpack())

-- TODO instead of using uiRoot and assuming the editor viewport bounds, use a widget for the editor
local mapX = 0
local mapY = spriteSize.y


local uint8_t = ffi.typeof'uint8_t'


local epsilon = 1e-7

-- used by fill
local dirs = {
	{0,-1},
	{0,1},
	{-1,0},
	{1,0},
}

local EditTilemap = require 'numo9.ui':subclass()

function EditTilemap:init(args)
	EditTilemap.super.init(self, args)
	local app = self.app

	self.undo = Undo{
		get = function()
			-- for now I'll just have one undo buffer for the current sheet
			-- TODO palette too
			local tilemapRAM = app.blobs.tilemap[self.tilemapBlobIndex+1].ramgpu
			return {
				tilemap = tilemapRAM.image:clone(),
			}
		end,
		changed = function(entry)
			local tilemapRAM = app.blobs.tilemap[self.tilemapBlobIndex+1].ramgpu
			return 0 ~= ffi.C.memcmp(entry.tilemap.buffer, tilemapRAM.image.buffer, tilemapRAM.image:getBufferSize())
		end,
	}

	self:newUI_setup()
	self:newUI_addEditTabs()

	self.tileSel = TileSelect{
		edit = self,
		onSetTile = function(tileSel)
			self:refreshTileSel()
		end,
	}

	local x = 48
	local y = 0

	self.tilemapBlobSelect = UIBlobSelect{
		owner = self,
		pos = {x, y},
		blobName = 'tilemap',
		valueTable = self,
		valueKey = 'tilemapBlobIndex',
		setValue = function(value)
			-- for now only one undo per tilemap at a time
			self.undo:clear()
		end,
	}
	self:addChild(self.tilemapBlobSelect)
	x = x + 12

	-- the current sheetmap is purely cosmetic, so if it changes no need to push undo
	self.sheetBlobSelect = UIBlobSelect{
		owner = self,
		pos = {x, y},
		blobName = 'sheet',
		valueTable = self,
		valueKey = 'sheetBlobIndex',
	}
	self:addChild(self.sheetBlobSelect)
	x = x + 12

	self.paletteBlobSelect = UIBlobSelect{
		owner = self,
		pos = {x, y},
		blobName = 'palette',
		valueTable = self,
		valueKey = 'paletteBlobIndex',
	}
	self:addChild(self.paletteBlobSelect)
	x = x + 12
	-- TODO add paletteIndex to map() function

	local tileSelButton = self.tileSel:makeButton{
		buttonPos = {x, y},
	}
	tileSelButton:addEventListener('click', function()
		self.tileOrAutotile = 'tile'
	end)
	self:addChild(tileSelButton)
	x = x + 6

	self:addChild(UIButton{
		owner = self,
		text = 'A',
		pos = {x, y},
		isset = function()
			return self.tileOrAutotile == 'autotile'
		end,
		tooltip = function()
			local gameEnv = app.gameEnv
			local canAutoTile = gameEnv and gameEnv.numo9_autotile
			return canAutoTile
				and 'autotile'
				or "define 'numo9_autotile' for autotiling"
		end,
		events = {
			click = function()
				local gameEnv = app.gameEnv
				local canAutoTile = gameEnv and gameEnv.numo9_autotile
				if canAutoTile then
					self.autotileOpen = not self.autotileOpen
				else
					self.autotileOpen = false
				end
			end,
		},
	})
	x = x + 6

	self:addChild(UISpinner{
		owner = self,
		pos = {x, y},
		tooltip = function()
			return 'penSize='..tostring(self.penSize)
		end,
		setValue = function(dx)
			self.penSize = math.max(1, self.penSize + dx)
		end,
	})
	x = x + 12

	self:addChild(UISpinner{
		owner = self,
		pos = {x, y},
		setValue = function(dx)
			self.autotilePreviewBorder = math.max(1, self.autotilePreviewBorder + dx)
		end,
		tooltip = function()
			return 'autotilePreviewBorder='..tostring(self.autotilePreviewBorder)
		end,
	})
	x = x + 12

	self:addChild(UICheckbox{
		owner = self,
		pos = {x, y},
		text = 'X',
		tooltip = function()
			return self.draw16Sprites and '16x16' or '8x8'
		end,
		valueTable = self,
		valueKey = 'draw16Sprites',
	})
	x = x + 6

	-- sprite edit method
	self:addChild(UIRadio{
		owner = self,
		pos = {x, y},
		options = {'draw', 'fill', 'dropper', 'pan', 'select'},
		getSelected = function()
			return self.drawMode
		end,
		setSelected = function(result)
			self.drawMode = result
		end,
	})
	x = x + 6 * 5 + 1

	self:addChild(UISpinner{
		owner = self,
		pos = {x, y},
		setValue = function(dx)
			self.orientation = 7 & (self.orientation + dx)
		end,
		tooltip = function()
			return 'orient='..tostring(self.orientation)
		end,
	})
	x = x + 13

	self:addChild(UISpinner{
		owner = self,
		pos = {x, y},
		setValue = function(dx)
			self.selPalHiOffset = 7 & (self.selPalHiOffset + dx)
		end,
		tooltip = function()
			return 'palhi='..self.selPalHiOffset
		end,
	})
	x = x + 13

	self:addChild(UISpinner{
		owner = self,
		pos = {x, y},
		setValue = function(dx)
			self.gridSpacing = math.clamp(self.gridSpacing + dx, 1, 256)
		end,
		tooltip = function()
			return 'grid='..self.gridSpacing
		end,
	})
	x = x + 13

	self:addChild(UICheckbox{
		owner = self,
		pos = {x, y},
		text = 'G',
		tooltip = 'grid',
		valueTable = self,
		valueKey = 'drawGrid',
	})
	x = x + 6

	self.tileSelPosTextField = UITextField{
		owner = self,
		pos = {202, 0},
		width = 20,
		events = {
			focus = function(target, e)
				self:refreshTileSel()
			end,
			change = function(target, e)
				local result = target.value
				result = tonumber(result, 16)
				if result then
					-- TODO why don't I have a struct for this?
					self.tileSel.pos.x = result % spriteSheetSizeInTiles.x
					self.tileSel.pos.y = (result - self.tileSel.pos.x) / spriteSheetSizeInTiles.x
					self.selPalHiOffset = 7 & (result >> 10)
					self.orientation = 7 & (result >> 13)
					self:refreshTileSel()	-- because we're editing a member, we have to manually refresh tileSelPosTextField
				end
			end,
		},
	}
	self:addChild(self.tileSelPosTextField)

	self.mapView = UIWidget{
		owner = self,
		pos = {0, spriteSize.y},
		size = {9999, 9999},
	}
	function self.mapView.draw(mapView)
	end
	self:addChild(self.mapView)

	self.mapView:addEventListener('keydown', function(mapView, e)
		local sdlkey = e.sdl.key.key

		local app = self.app
		local tilemapRAM = app.blobs.tilemap[self.tilemapBlobIndex+1].ramgpu

		local uikey
		if ffi.os == 'OSX' then
			uikey = app:key'lgui' or app:key'rgui'
		else
			uikey = app:key'lctrl' or app:key'rctrl'
		end
		local shift = app:key'lshift' or app:key'rshift'

		if uikey then
			local selx = math.min(self.tileSelDown.x, self.tileSelUp.x)
			local sely = math.min(self.tileSelDown.y, self.tileSelUp.y)
			local selw = math.max(self.tileSelDown.x, self.tileSelUp.x) - selx + 1
			local selh = math.max(self.tileSelDown.y, self.tileSelUp.y) - sely + 1
			if sdlkey == sdl.SDLK_X or sdlkey == sdl.SDLK_C then
				assert(not tilemapRAM.dirtyGPU)
				local image = tilemapRAM.image:copy{x=selx, y=sely, width=selw, height=selh}
				-- 1-channel uint16_t image
				local channels = 4
				local imageRGBA = Image(image.width, image.height, channels, uint8_t)
				for i=0,image.width*image.height-1 do
					imageRGBA.buffer[0 + channels * i] = 0xff & image.buffer[i]
					imageRGBA.buffer[1 + channels * i] = 0xff & (image.buffer[i] >> 8)
					imageRGBA.buffer[2 + channels * i] = 0
					imageRGBA.buffer[3 + channels * i] = 0xff
				end
				clip.image(imageRGBA)
				if sdlkey == sdl.SDLK_X then
					self.undo:push()
					tilemapRAM.dirtyCPU = true
					assert.eq(tilemapRAM.image.channels, 1)
					for j=sely,sely+selh-1 do
						for i=selx,selx+selw-1 do
							self:edit_tset(self.tilemapBlobIndex, i, j, 0)
						end
					end
				end
			elseif sdlkey == sdl.SDLK_V then
				-- TODO how to specify where to paste? beforehand?
				-- or paste as overlay until you click outside the box?
				-- or use the select rect to specify ... then only paste in select mode?
				-- how about allowing over-paste?  same with over-draw., how about a flag to allow it or not?
				assert(not tilemapRAM.dirtyGPU)
				local image = clip.image()
				if image then
					self.undo:push()
					-- 4-channel uint8_t image
					for j=0,image.height-1 do
						for i=0,image.width-1 do
							local destx = i + selx
							local desty = j + sely
							if destx >= 0 and destx < tilemapRAM.image.width
							and desty >= 0 and desty < tilemapRAM.image.height
							then
								local c = 0
								local readChannels = math.min(image.channels, 2)	-- don't include alpha channel... heck only need R and G ...
								for ch=readChannels-1,0,-1 do
									c = c << 8
									c = c | (image.buffer[ch + image.channels * (i + image.width * j)])
								end
								self:edit_tset(self.tilemapBlobIndex, destx, desty, c)
							end
						end
					end
				end
			elseif sdlkey == sdl.SDLK_Z then
				self:popUndo(shift)
			end
		end
	end)

	-- TODO also need to call /refresh this when the popup window closes
	-- as to what event gets fired, well, even a browser DOM seems confused.  mouseover does, but bubbles to parent.  mouseenter doesn't /shouldn't, because we're still in the parent.
	local function downOrMove(mapView, e)
		-- if it's mousedown then continue
		-- or if it's mousemove and left is down then continue
		if e.type == 'mousemove'
		and 0 == e.sdl.motion.state & sdl.SDL_BUTTON_LMASK
		then return end

		local app = self.app
		local shift = app:key'lshift' or app:key'rshift'

		local mouseX, mouseY = app:invTransform(app.ram.mousePos:unpack())
		mouseX = math.floor(mouseX)
		mouseY = math.floor(mouseY)
		local txf, tyf = self:fbToTileCoord(mouseX, mouseY)
		local tx, ty = math.floor(txf), math.floor(tyf)

		-- size of the map on the screen, in pixels
		local tileBits = self.draw16Sprites and 4 or 3
		local mapSizeInPixels = vec2i(mapSizeInTiles.x << tileBits, mapSizeInTiles.y << tileBits)
		local draw16As0or1 = self.draw16Sprites and 1 or 0

		if self.drawMode == 'dropper'
		or (self.drawMode == 'draw' and shift)
		or (self.drawMode == 'fill' and shift)
		then
			if mouseX >= mapView.ssbbox.min.x and mouseX < mapView.ssbbox.max.x
			and mouseY >= mapView.ssbbox.min.y and mouseY < mapView.ssbbox.max.y
			then
				local tileSelIndex = self:gettile(tx, ty)
				if tileSelIndex then
					self.tileSel.pos.x = tileSelIndex % spriteSheetSizeInTiles.x
					self.tileSel.pos.y = ((tileSelIndex - self.tileSel.pos.x) / spriteSheetSizeInTiles.x) % spriteSheetSizeInTiles.y
					self.selPalHiOffset = 7 & (tileSelIndex >> 10)
					self.orientation = 7 & (tileSelIndex >> 13)
					-- TODO how about getting dropper to work with autotile?
					self.tileOrAutotile = 'tile'
					self:refreshTileSel()	-- because we're editing a member, we have to manually refresh tileSelPosTextField
				end
			end
		-- TODO pen size here
		elseif self.drawMode == 'draw' then
			if mouseX >= mapView.ssbbox.min.x and mouseX < mapView.ssbbox.max.x
			and mouseY >= mapView.ssbbox.min.y and mouseY < mapView.ssbbox.max.y
			and 0 <= tx and tx < tilemapSize.x
			and 0 <= ty and ty < tilemapSize.y
			then
				if self.tileOrAutotile == 'tile' then
					local tx0 = tx -- - math.floor(self.penSize / 2)
					local ty0 = ty -- - math.floor(self.penSize / 2)
					local r = self.penSize
					local l = math.floor((r-1)/2)
					-- hmm right now penSize is the border in tiles around the stamp
					-- should instead penSize be the number of stamps to plot in a grid?
					for dy=-l,-l + r-1 + math.ceil(self.tileSel.size.y / (1 << draw16As0or1))-1 do
						-- hmm how should stamps and pensizes work together?
						local ty = ty0 + dy
						for dx=-l,-l + r-1 + math.ceil(self.tileSel.size.x / (1 << draw16As0or1))-1 do
							local tx = tx0 + dx
							self:puttile(tx, ty, dx << draw16As0or1, dy << draw16As0or1)
						end
					end
				elseif self.tileOrAutotile == 'autotile' then
					local r = self.penSize
					local l = math.floor((r-1)/2)
					local gameEnv = app.gameEnv
					local autotile = gameEnv and gameEnv.numo9_autotile[self.autotileSel]
					if autotile
					and autotile.paint
					then
						self.undo:pushContinuous()
						local tile = autotile:paint(self.tilemapBlobIndex, txf, tyf)
						if tile then
							self:edit_tset(self.tilemapBlobIndex, tx, ty, tile)
						end
						--[[
						for dy=-l,-l+r-1 do
							for dx=-l,-l+r-1 do
								autotile(tx, ty, dx, dy, self.tilemapBlobIndex)
							end
						end
						--]]
						-- [[
						if autotile.change then
							for _,ofs in ipairs{
								{1,0},
								{0,1},
								{-1,0},
								{0,-1},
								{1,1},
								{-1,1},
								{-1,-1},
								{1,-1},
								-- more?
							} do
								local dx, dy = table.unpack(ofs)
								local tile = autotile:change(self.tilemapBlobIndex, tx + dx, ty + dy)
								if tile then
									self:edit_tset(self.tilemapBlobIndex, tx + dx, ty + dy, tile)
								end
							end
						end
						--]]
					end
				end
			elseif self.drawMode == 'fill' then
				if mouseX >= mapView.ssbbox.min.x and mouseX < mapView.ssbbox.max.x
				and mouseY >= mapView.ssbbox.min.y and mouseY < mapView.ssbbox.max.y
				then
					local srcTile = self:gettile(tx, ty)

					local tileSelIndex = (self.tileSel.pos.x + spriteSheetSizeInTiles.x * self.tileSel.pos.y)
						| ((7 & self.selPalHiOffset) << 10)
						| ((7 & self.orientation) << 13)

					if srcTile ~= tileSelIndex then
						local fillstack = table()
						self:puttile(tx, ty, 0, 0)
						fillstack:insert{tx, ty}
						while #fillstack > 0 do
							local tx0, ty0 = table.unpack(fillstack:remove())
							for _,dir in ipairs(dirs) do
								local tx1, ty1 = tx0 + dir[1], ty0 + dir[2]
								-- [[ constrain to entire sheet (TODO flag for this option)
								if tx1 >= 0 and tx1 < tilemapSize.x
								and ty1 >= 0 and ty1 < tilemapSize.y
								--]]
								--[[ constrain to current selection
								if  tx1 >= self.tileSel.pos.x * spriteSize.x
								and ty1 >= self.tileSel.pos.y * spriteSize.y
								and tx1 < (self.tileSel.pos.x + self.tileSel.size.x) * spriteSize.x
								and ty1 < (self.tileSel.pos.y + self.tileSel.size.y) * spriteSize.y
								--]]
								and self:gettile(tx1, ty1) == srcTile
								then
									self:puttile(tx1, ty1, 0, 0)
									fillstack:insert{tx1, ty1}
								end
							end
						end
					end
				end
			elseif self.drawMode == 'select' then
				if event.type == 'mousedown' then
					self.tileSelDownFrac:set(txf, tyf)
					self.tileSelDownFrac.x = math.clamp(self.tileSelDownFrac.x, 0, tilemapSize.x-epsilon)
					self.tileSelDownFrac.y = math.clamp(self.tileSelDownFrac.y, 0, tilemapSize.y-epsilon)
					self.tileSelDown.x = math.floor(self.tileSelDownFrac.x)
					self.tileSelDown.y = math.floor(self.tileSelDownFrac.y)
					self.tileSelUpFrac:set(self.tileSelDownFrac:unpack())
					self.tileSelUp:set(self.tileSelDown:unpack())
				elseif event.type == 'mousemove' then
					self.tileSelUp:set(tx, ty)
				end
			elseif self.drawMode == 'pan' then
				if event.type == 'mousemove' then
					-- same as keydown event below
					if mouseX >= mapView.ssbbox.min.x and mouseX < mapView.ssbbox.max.x
					and mouseY >= mapView.ssbbox.min.y and mouseY < mapView.ssbbox.max.y
					then
						self.tilePanDownPos:set(mouseX, mouseY)
						self.tilePanPressed = true
					end
				-- else, for mousemove, already handled in the mousemove self.tilePanPressed below
				end
			end
		end
	end
	self.mapView:addEventListener('mousedown', downOrMove)
	self.mapView:addEventListener('mousemove', downOrMove)

	self.mapView.tooltip = function()
		return self.tooltipSave
	end

	self.mapView:addEventListener('mousemove', function()
		local app = self.app
		local mouseX, mouseY = app:invTransform(app.ram.mousePos:unpack())
		mouseX = math.floor(mouseX)
		mouseY = math.floor(mouseY)

		local txf, tyf = self:fbToTileCoord(mouseX, mouseY)
		local tx = math.floor(txf)
		local ty = math.floor(tyf)
		self.tooltipSave = tx..','..ty

		if self.tilePanPressed then
			local tx1, ty1 = self:fbToTileCoord(mouseX, mouseY)
			local tx0, ty0 = self:fbToTileCoord(self.tilePanDownPos:unpack())
			-- convert mouse framebuffer pixel movement to sprite texel movement
			local tx = tx1 - tx0
			local ty = ty1 - ty0
			local draw16As0or1 = self.draw16Sprites and 1 or 0
			if tx ~= 0 or ty ~= 0 then
				self.tilemapPanOffset.x = self.tilemapPanOffset.x - tx * (spriteSize.x << draw16As0or1)
				self.tilemapPanOffset.y = self.tilemapPanOffset.y - ty * (spriteSize.y << draw16As0or1)
				self.tilePanDownPos:set(mouseX, mouseY)
			end
		end
	end)
	self.mapView:addEventListener('keydown', function(mapView, e)
		if e.sdl.key.key == sdl.SDLK_SPACE then
			local app = self.app
			local mouseX, mouseY = app:invTransform(app.ram.mousePos:unpack())
			mouseX = math.floor(mouseX)
			mouseY = math.floor(mouseY)

			-- size of the map on the screen, in pixels
			local tileBits = self.draw16Sprites and 4 or 3
			local mapSizeInPixels = vec2i(mapSizeInTiles.x << tileBits, mapSizeInTiles.y << tileBits)

			if mouseX >= mapView.ssbbox.min.x and mouseX < mapView.ssbbox.max.x
			and mouseY >= mapView.ssbbox.min.y and mouseY < mapView.ssbbox.max.y
			then
				self.tilePanDownPos:set(mouseX, mouseY)
				self.tilePanPressed = true
			end
		end
	end)
	self.mapView:addEventListener('keyup', function(mapView, e)
		if e.sdl.key.key == sdl.SDLK_SPACE then
			self.tilePanPressed = false
		end
	end)
	-- well only if we started as a 'pan' click... not as a space-press-and-drag ... hmm
	self.mapView:addEventListener('mouseup', function()
		self.tilePanPressed = false
	end)



	self.mapView:addEventListener('wheel', function(mapView, e)
		local mouseWheelX = -e.sdl.wheel.x
		local mouseWheelY = e.sdl.wheel.y

		local function tilemapPanWheel(dx,dy)	-- dx, dy in screen coords right?
			self.tilemapPanOffset.x = self.tilemapPanOffset.x + dx
			self.tilemapPanOffset.y = self.tilemapPanOffset.y + dy
		end

		local app = self.app
		local shift = app:key'lshift' or app:key'rshift'
		if shift then
			if mouseWheelY ~= 0 then
				-- 128 is half 256 I guess, which is the sheet size in pixels I guess?
				tilemapPanWheel(128 / self.scale, 128 / self.scale)
				self.scale = self.scale * math.exp(.1 * mouseWheelY)
				tilemapPanWheel(-128 / self.scale, -128 / self.scale)
			end
		else
			if mouseWheelX ~= 0
			or mouseWheelY ~= 0
			then
				local draw16As0or1 = self.draw16Sprites and 1 or 0
				tilemapPanWheel(
					-(spriteSize.x << draw16As0or1) * mouseWheelX,
					-(spriteSize.y << draw16As0or1) * mouseWheelY
				)
			end
		end
	end)

	require 'numo9.ui.addgetset'(self, {
		tilemapBlobIndex = {
			set = function(private, self, k, v)
				private[k] = v
				self.tilemapBlobSelect.textfield.value = tostring(v)
			end,
		},
		sheetBlobIndex = {
			set = function(private, self, k, v)
				private[k] = v
				self.sheetBlobSelect.textfield.value = tostring(v)
			end,
		},
		paletteBlobIndex = {
			set = function(private, self, k, v)
				private[k] = v
				self.paletteBlobSelect.textfield.value = tostring(v)
			end,
		},
	})

	-- start these off before initializing them....
	-- make sure the value is not the initial so we trigger a change.
	self.orientation = 1
	self.selPalHiOffset = 1

	require 'numo9.ui.addgetset'(self, {
		selPalHiOffset = {
			set = function(private, self, k, v)
				if v == private[k] then return end
				private[k] = v
				self:refreshTileSel()
			end,
		},
		orientation = {
			set = function(private, self, k, v)
				if v == private[k] then return end
				private[k] = v
				self:refreshTileSel()
			end,
		},
	})

	-- because the two are interdependent, i have to clear and set them one at a time ...
	self.orientation = nil
	self.orientation = 1
	self.selPalHiOffset = nil
	self.selPalHiOffset = 1
	assert.eq(rawget(self, 'orientation'), nil)
	assert.eq(rawget(self, 'selPalHiOffset'), nil)

	self:onCartLoad()
end

function EditTilemap:onCartLoad()
	self.sheetBlobIndex = 0
	self.tilemapBlobIndex = 0
	self.paletteBlobIndex = 0	-- TODO :drawTileMap() allow specifying palette #

	self.tileSel:onCartLoad()
	self.autotileOpen = false
	self.autotilePreviewBorder = 1

	self.tileOrAutotile = 'tile'	-- 'tile' or 'autotile' depending on which you're painting with
	self.autotileSel = nil			-- index into `numo9_autotile` array

	-- and this is for copy paste in the tilemap
	self.tileSelDownFrac = vec2d()
	self.tileSelUpFrac = vec2d()
	self.tileSelDown = vec2i()
	self.tileSelUp = vec2i()

	self.orientation = 0	-- 2D orientation: bit 0 = hflip bits 12 = rotation
	self.selPalHiOffset = 0

	self.drawMode = 'draw'
	self.gridSpacing = 1
	self.penSize = 1
	self.tilePanDownPos = vec2i()
	self.tilemapPanOffset = vec2d()
	self.tilePanPressed = false
	self.scale = 1

	self.drawGrid = false
	self.draw16Sprites = false

	self.undo:clear()
end

function EditTilemap:refreshTileSel()
	-- on any of tileSel.pos, selPalHiOffset, orientation ....
	local tileSelIndex =  (self.tileSel.pos.x + spriteSheetSizeInTiles.x * self.tileSel.pos.y)
		| ((7 & self.selPalHiOffset) << 10)
		| ((7 & self.orientation) << 13)
	self.tileSelPosTextField.value = ('%04X'):format(tileSelIndex)
end

function EditTilemap:fbToTileCoord(cx, cy)
	-- TODO instead of using uiRoot and assuming the editor viewport bounds, use a widget for the editor
	local draw16As0or1 = self.draw16Sprites and 1 or 0
	return
		(cx - mapX) / ((spriteSize.x << draw16As0or1) * self.scale) + self.tilemapPanOffset.x / (spriteSize.x << draw16As0or1),
		(cy - mapY) / ((spriteSize.y << draw16As0or1) * self.scale) + self.tilemapPanOffset.y / (spriteSize.y << draw16As0or1)
end

function EditTilemap:gettile(tx, ty)
	return self.app:tget(self.tilemapBlobIndex, tx, ty)
end

-- TODO move the dx,dy out of this function ... and fix it.
function EditTilemap:puttile(tx, ty, dx, dy)
	local tileSelIndex = (self.tileSel.pos.x + (dx % self.tileSel.size.x) + spriteSheetSizeInTiles.x * (self.tileSel.pos.y + (dy % self.tileSel.size.y)))
		| ((7 & self.selPalHiOffset) << 10)
		| ((7 & self.orientation) << 13)

	self.undo:pushContinuous()
	self:edit_tset(self.tilemapBlobIndex, tx, ty, tileSelIndex)
end

function EditTilemap:update()
	local app = self.app

	self:newUI_realignChildren()

	self.mapView.pos:set(0, spriteSize.y)
	self.mapView.size:set(self.mapView.parent.size)
	self.mapView.size.y = self.mapView.size.y - spriteSize.y

	local mouseX, mouseY = app:invTransform(app.ram.mousePos:unpack())

	-- hmm without this the panning starts to drift
	-- TODO fix all this coordinate conversion stuff someday
	mouseX = math.floor(mouseX)
	mouseY = math.floor(mouseY)

	EditTilemap.super.update(self)

	local tileBits = self.draw16Sprites and 4 or 3
	local tileSize = 1 << tileBits
	-- size of the map on the screen, in pixels
	local mapSizeInPixels = vec2i(mapSizeInTiles.x << tileBits, mapSizeInTiles.y << tileBits)

	-- draw map
	--self:guiSetClipRect(mapX, mapY, mapSizeInPixels.x-1, mapSizeInPixels.y-1)
	self:guiSetClipRect(-1000, mapY, 3000, mapSizeInPixels.y-1)

	app:matMenuReset()
	app:mattrans(mapX, mapY)
	app:matscale(self.scale, self.scale)
	app:mattrans(-self.tilemapPanOffset.x, -self.tilemapPanOffset.y)

	app:drawQuadTex(
		app.paletteMenuTex,
		app.checkerTex,
		-1, -1,								-- x y
		2 + (tilemapSize.x << tileBits),	-- w
		2 + (tilemapSize.y << tileBits),	-- h
		0, 0,								-- tx ty tw th
		self.scale*1024, self.scale*1024	--2+mapSizeInPixels.x*2, 2+mapSizeInPixels.y*2
	)

	-- set the current selected palette via RAM registry to self.paletteBlobIndex
	local pushPalBlobIndex = app.ram.paletteBlobIndex
	app.ram.paletteBlobIndex = self.paletteBlobIndex
	app:drawTileMap(
		0,		-- upper-left index in the tile tex
		0,
		tilemapSize.x,	-- tiles wide
		tilemapSize.y,	-- tiles high
		0,		-- pixel x
		0,		-- pixel y
		0,		-- map index offset / high page
		self.draw16Sprites,	-- draw 16x16 vs 8x8
		self.sheetBlobIndex,	-- sprite vs tile sheet
		self.tilemapBlobIndex
	)
	app.ram.paletteBlobIndex = pushPalBlobIndex

	if self.drawGrid then
		local step = self.gridSpacing << tileBits
		local gx = math.floor(self.tilemapPanOffset.x / step) * step
		local gy = math.floor(self.tilemapPanOffset.y / step) * step
		local xmin = math.max(0, gx-step)
		local xmax = math.min(gx+3*step+frameBufferSize.x/self.scale, tilemapSize.x << tileBits)
		local ymin = math.max(0, gy-step)
		local ymax = math.min(gy+3*step+frameBufferSize.y/self.scale, tilemapSize.y << tileBits)
		for i=xmin,xmax,step do
			app:drawSolidLine(i, ymin, i, ymax, 1)
		end
		for j=ymin,ymax,step do
			app:drawSolidLine(xmin, j, xmax, j, 1)
		end
	end

	if self.drawMode == 'select' then
		local selx = math.min(self.tileSelDown.x, self.tileSelUp.x)
		local sely = math.min(self.tileSelDown.y, self.tileSelUp.y)
		local selw = math.max(self.tileSelDown.x, self.tileSelUp.x) - selx + 1
		local selh = math.max(self.tileSelDown.y, self.tileSelUp.y) - sely + 1
		app:drawBorderRect(
			tileSize * selx,
			tileSize * sely,
			tileSize * selw,
			tileSize * selh,
			0xd,
			nil,
			app.paletteMenuTex
		)
	end

	local txf, tyf = self:fbToTileCoord(mouseX, mouseY)
	local tx = math.floor(txf)
	local ty = math.floor(tyf)

	-- while we're here, draw over the selected tile
	if tx >= 0 and tx < tilemapSize.x
	and ty >= 0 and ty < tilemapSize.y
	then
		app:drawBorderRect(tx * tileSize, ty * tileSize, tileSize, tileSize, 0x1b, nil, app.paletteMenuTex)
	end

	-- since when is clipMax having problems?
	-- TODO FIXME since guiSeetClipRect uses the matrix state ...
	app:matMenuReset()
	--self:guiSetClipRect(0, 0, clipMax, clipMax)
	self:guiSetClipRect(0, 0, 256, 256)

	if self.autotileOpen then
		-- autotile box
		local winX = 2 * spriteSize.x
		local winY = 2 * spriteSize.y
		local winW = 256 - 2 * winX
		local winH = 256 - 2 * winY
		app:drawBorderRect(
			winX-1,
			winY-1,
			winW+2,
			winH+2,
			10,
			nil,
			app.paletteMenuTex
		)
		app:drawSolidRect(
			winX,
			winY,
			winW,
			winH,
			1,
			nil,
			nil,
			app.paletteMenuTex
		)

		local gameEnv = app.gameEnv
		if gameEnv.numo9_autotile then
			local selx, sely = self.tileSelDownFrac:unpack()
			for autotileIndex,autotile in ipairs(gameEnv.numo9_autotile) do
				local pw, ph = 32, 32
				local px = winX + (pw + 16) * ((autotileIndex - 1) % 4)
				local py = winY + (ph + 16) * math.floor((autotileIndex - 1) / 4)

				if self.tileOrAutotile == 'autotile'
				and self.autotileSel == autotileIndex
				then
					app:drawBorderRect(px-1, py-1, pw+2, ph+2, 0xd, nil, app.paletteMenuTex)
				end

				local pushPalBlobIndex = app.ram.paletteBlobIndex
				app.ram.paletteBlobIndex = self.paletteBlobIndex

				-- show a rect around what the current selected tile would be like if it was painted with this autotile brush
				local r = self.penSize - 1 + 2 * self.autotilePreviewBorder
				app:drawTileMap(
					math.floor(selx) - self.autotilePreviewBorder,		-- upper-left index in the tile tex
					math.floor(sely) - self.autotilePreviewBorder,
					r,		-- tiles wide
					r,		-- tiles high
					px,		-- pixel x
					py,		-- pixel y
					0,		-- map index offset / high page
					self.draw16Sprites,	-- draw 16x16 vs 8x8
					self.sheetBlobIndex	-- sprite vs tile sheet
				)
				--[[ hmm how to use bigger previews ...
				for dx=-self.autotilePreviewBorder,self.autotilePreviewBorder + self.penSize do
					for dy=-self.autotilePreviewBorder,self.autotilePreviewBorder + self.penSize do
				--]]
				-- [[ for now the autotile functions should only accept -1,1 for dx
				-- but TODO soon, dont use dx at all
				for dx=-1,1 do
					for dy=-1,1 do
				--]]
						-- autotile needs a function for returning an autotiling when you mousepress on a decimal location (to allow corner precision)
						local tile = autotile
							and autotile.paint
							and autotile:paint(self.tilemapBlobIndex, selx, sely)
						if tile then
							-- TODO how about a 'drawTile' function like we have 'drawvoxel' to go with 'voxelmap'
							app:drawSprite(
								(tile & 0x3ff) | (self.sheetBlobIndex << 10),
								px + (dx + self.autotilePreviewBorder) * tileSize,
								py + (dy + self.autotilePreviewBorder) * tileSize,
								1,
								1,
								7 & (tile >> 13),
								1,
								1,
								(7 & (tile >> 10)) >> 5,	-- palette offset
								nil,
								nil,
								nil
							)
						end
					end
				end

				app.ram.paletteBlobIndex = pushPalBlobIndex

				local leftButtonRelease = app:keyr'mouse_left'
				if leftButtonRelease
				and mouseX >= px and mouseX < px + pw
				and mouseY >= py and mouseY < py + ph
				then
					self.tileOrAutotile = 'autotile'
					self.autotileSel = autotileIndex
					self.autotileOpen = false
				end
			end
		end
	end

	self:guiSetClipRect(-9999, -9999, 9999, 9999)
	self:newUI_update()
end

function EditTilemap:popUndo(redo)
	local app = self.app
	local undoEntry = self.undo:pop(redo)
	if undoEntry then
		local tilemapBlob = app.blobs.tilemap[self.tilemapBlobIndex+1]
		-- copy to ROM
		ffi.copy(tilemapBlob.image.buffer, undoEntry.tilemap.buffer, tilemapBlob.image:getBufferSize())
		-- copy to RAM
		ffi.copy(tilemapBlob.ramgpu.image.buffer, undoEntry.tilemap.buffer, tilemapBlob.ramgpu.image:getBufferSize())
		tilemapBlob.ramgpu.dirtyCPU = true
	end
end

return EditTilemap
