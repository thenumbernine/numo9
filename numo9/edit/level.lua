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
	voxelmap		(voxelmapIndex)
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
local table = require 'ext.table'
local tolua = require 'ext.tolua'
local fromlua = require 'ext.fromlua'
local xpcall = require 'ext.xpcall'{xpcall=xpcall}	-- don't let the env default to _G...
local vec3d = require 'vec-ffi.vec3d'
local box3d = require 'vec-ffi.box3d'

local Orbit = require 'numo9.ui.orbit'

local numo9_geometry = require 'numo9.geometry'
local drawBox = numo9_geometry.drawBox
local EditLevel = require 'numo9.ui':subclass()

local numo9_rom = require 'numo9.rom'
local matArrType = numo9_rom.matArrType

local UIWidget = require 'numo9.ui.widget'
local UITextField = require 'numo9.ui.textfield'
local UIButton = require 'numo9.ui.button'

function EditLevel:init(args)
	EditLevel.super.init(self, args)
	local app = self.app

	-- undo?

	self:newUI_setup()
	self:newUI_addEditTabs()

	-- TODO popup-button, object list, and then key/value list
	-- TODO ortho vs frustum
	local x, y = 40, 0

	self:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = 'L',
		tooltip = 'object list',
		events = {
			click = function(target, e)
				e:stopPropagation()
				if self.objectListPopup.visibility == 'hidden' then
					self.objectListPopup.visibility = 'visible'
				else
					self.objectListPopup.visibility = 'hidden'
				end
			end,
		},
	})
	x = x + 7

	self.orthoButton = UIButton{
		owner = self,
		pos = {x, y},
		text = 'O',
		--[[
		text = function()
			return self.orbit.ortho and 'O' or 'P'
		end,
		isset = function() return false end,	-- maybe it's a button
		--]]
		tooltip = function()
			return self.orbit.ortho and 'ortho' or 'perspective'
		end,
		events = {
			click = function()
				self.orbit.ortho = not self.orbit.ortho
				if self.orbit.ortho then
					self.orthoButton.text = 'O'
				else
					self.orthoButton.text = 'P'
				end
			end
		},
	}
	self:addChild(self.orthoButton)
	x = x + 7


	x, y = 0, y + 8

	self.codeTextField = UITextField{
		owner = self,
		pos = {x, y},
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

	x, y = 0, y + 8

	self.objectListPopup = UIWidget{
		owner = self,
		pos = {0, 16},
		size = {80, 240},
		visibility = 'hidden',
		overflow = 'hidden',
		zIndex = 5,
		-- TODO scrollbars...
		events = {
			mouseup = function(target, e) e:stopPropagation() end,
			mousedown = function(target, e) e:stopPropagation() end,
			mousemove = function(target, e) e:stopPropagation() end,
			click = function(target, e) e:stopPropagation() end,
			wheel = function(target, e)
				-- TODO generic 'scrollable', and bound to max of size & contentSize
				target.scrollOffset.x = target.scrollOffset.x - e.sdl.wheel.x
				target.scrollOffset.y = target.scrollOffset.y - e.sdl.wheel.y
			end,
		},
	}
	self:addChild(self.objectListPopup)

	self.propsList = UIWidget{
		owner = self,
		pos = {0, 16},
		size = {160, 240},
		visibility = 'hidden',
		overflow = 'hidden',
		zIndex = 6,
		-- TODO scrollbars...
		events = {
			mouseup = function(target, e) e:stopPropagation() end,
			mousedown = function(target, e) e:stopPropagation() end,
			mousemove = function(target, e) e:stopPropagation() end,
			click = function(target, e) e:stopPropagation() end,
			wheel = function(target, e)
				target.scrollOffset.x = target.scrollOffset.x - e.sdl.wheel.x
				target.scrollOffset.y = target.scrollOffset.y - e.sdl.wheel.y
			end,
		},
	}
	self:addChild(self.propsList)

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

	for i=#self.objectListPopup.children,1,-1 do
		self.objectListPopup.children[i]:remove()
	end
	self.objectListPopup.scrollOffset:set(0,0)
	local x, y = 0, 0
	self.objectListPopup:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = 'X',
		events = {
			click = function()
				self.objectListPopup.visibility = 'hidden'
			end,
		},
	})
	x = x + 7
	self.objectListPopup:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = '+',
		events = {
			click = function()
				-- TODO
			end,
		},
	})
	x = x + 7
	self.objectListPopup:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = '-',
		events = {
			click = function()
				-- TODO
			end,
		},
	})
	x = x + 7
	self.objectListPopup:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = '^',
		events = {
			click = function()
				-- TODO
			end,
		},
	})
	x = x + 7
	self.objectListPopup:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = 'v',
		events = {
			click = function()
				-- TODO
			end,
		},
	})
	x, y = 0, y + 8
	if self.levelData then
		for i,o in ipairs(self.levelData) do
			self.objectListPopup:addChild(UIButton{
				owner = self,
				pos = {x, y},
				text = '#'..i,
				events = {
					click = function()
						local propsList = self.propsList
						propsList.visibility = 'visible'
						for i=#propsList.children,1,-1 do
							propsList.children[i]:remove()
						end
						propsList.scrollOffset:set(0,0)
						local x, y = 0, 0
						propsList:addChild(UIButton{
							owner = self,
							pos = {x, y},
							text = 'X',
							events = {
								click = function()
									propsList.visibility = 'hidden'
								end,
							},
						})
						x = x + 7
						propsList:addChild(UIButton{
							owner = self,
							pos = {x, y},
							text = '+',
							events = {
								click = function()
									-- TODO
								end,
							},
						})
						x = x + 7
						propsList:addChild(UIButton{
							owner = self,
							pos = {x, y},
							text = '-',
							events = {
								click = function()
									-- TODO
								end,
							},
						})
						x = x + 7
						propsList:addChild(UIButton{
							owner = self,
							pos = {x, y},
							text = '^',
							events = {
								click = function()
									-- TODO
								end,
							},
						})
						x = x + 7
						propsList:addChild(UIButton{
							owner = self,
							pos = {x, y},
							text = 'v',
							events = {
								click = function()
									-- TODO
								end,
							},
						})
						x, y = 0, y + 8
						for j,k in ipairs(table.keys(o):sort()) do
							propsList:addChild(UITextField{
								owner = self,
								pos = {x, y},
								width = 80,
								overflow = 'hidden',
								value = tolua(k),
							})
							propsList:addChild(UITextField{
								owner = self,
								pos = {x+81, y},
								width = 80,
								overflow = 'hidden',
								value = tolua(o[k]),
							})
							x, y = 0, y + 8
						end
					end,
				},
			})
			x, y = 0, y + 8
		end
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
			local x, y, z = 0, 0, 0

			-- draw object here
			local pos = o.pos
			if pos then
				x, y, z = readvec(pos)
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
				app:mattrans(x,y,z)

				if o.scale then
					local sx, sy, sz = readvec(o.scale)
					app:matscale(sx, sy, sz)
				end

				-- TODO angle ...

				local success, result = xpcall(editorDrawObject, nil, o, self.levelData)
				if not success then
					print(result)
				elseif not result then
					-- return true to skip this
					local pushPal
					if o.palette then
						pushPal = app.ram.paletteBlobIndex
						app.ram.paletteBlobIndex = o.palette
					end

					if o.voxelmap then
						app:drawVoxelMap(o.voxelmap, o.sheet, o.paletteOffset)
					end

					if pushPal then
						app.ram.paletteBlobIndex = pushPal
					end
				end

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
