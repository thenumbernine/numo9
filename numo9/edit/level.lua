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
	tileBBox		(tileX, tileY, tilesWide, tilesHigh) ... or .tilePos & .tileSize or .tilePos & .size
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
local assert = require 'ext.assert'
local string = require 'ext.string'
local table = require 'ext.table'
local math = require 'ext.math'
local tolua = require 'ext.tolua'
local fromlua = require 'ext.fromlua'
local xpcall = require 'ext.xpcall'{xpcall=xpcall}	-- don't let the env default to _G...
local vec2d = require 'vec-ffi.vec2d'
local vec3d = require 'vec-ffi.vec3d'
local box3d = require 'vec-ffi.box3d'
local quatd = require 'vec-ffi.quatd'
local vec4x4fcol = require 'vec-ffi.vec4x4fcol'
local sdl = require 'sdl'

local Orbit = require 'numo9.ui.orbit'

local numo9_geometry = require 'numo9.geometry'
local drawBox = numo9_geometry.drawBox
local lineBoxDist = numo9_geometry.lineBoxDist
local axisAlignedPlaneLineIntersectParam = numo9_geometry.axisAlignedPlaneLineIntersectParam
local linePointClosestParam = numo9_geometry.linePointClosestParam

local numo9_rom = require 'numo9.rom'
local matArrType = numo9_rom.matArrType

local UIWidget = require 'numo9.ui.widget'
local UITextField = require 'numo9.ui.textfield'
local UIButton = require 'numo9.ui.button'


local epsilon = 1e-7
local upchar = string.char(176)
local downchar = string.char(175)

local function drawPlus3D(app, x, y, z, sx, sy, sz, color)
	sx = sx or .5
	sy = sy or .5
	sz = sz or .5
	color = color or 12
	local thickness = 2
	app:drawSolidLine3D(
		x - sx, y, z,
		x + sx, y, z,
		color, thickness, app.paletteMenuTex)
	app:drawSolidLine3D(
		x, y - sy, z,
		x, y + sy, z,
		color, thickness, app.paletteMenuTex)
	app:drawSolidLine3D(
		x, y, z - sz,
		x, y, z + sz,
		color, thickness, app.paletteMenuTex)
end

local function readvec(v)
	if type(v) ~= 'table' then return 0,0,0 end
	return
		v.x or v[1] or 0,
		v.y or v[2] or 0,
		v.z or v[3] or 0
end

-- reducing allocations
local vec3zero = vec3d(0,0,0)
local fwd = vec3d()
local mousePos = vec3d()
local mouseDir = vec3d()
local objMousePos = vec3d()
local objMouseDir = vec3d()
local b = box3d()
local currentHoverPt = vec3d()
local mouseRayBestDepth = math.huge

local EditLevel = require 'numo9.ui':subclass()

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

	self:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = 'R',
		tooltip = 'reset view',
		events = {
			click = function()
				-- reset as ortho / directly looking down
				self:resetOrbit()
			end,
		},
	})
	x = x + 7

	x, y = 0, y + 8

	self:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = '<',
		tooltip = 'goto code',
		isset = function()
			return self.codeBlob
		end,
		events = {
			click = function(target, e)
				if not self.codeBlob then return end
				local codeBlobIndex = (app.blobs.code:findi(self.codeBlob) or 0) - 1
				app.editMode = 'code'
				app:setMenu(app.editCode)
				app.editCode.codeBlobIndex = codeBlobIndex
			end,
		},
	})
	x = x + 7

	self.codeTextField = UITextField{
		owner = self,
		pos = {x, y},
		width = 256,
		events = {
			change = function(target, e)
				local modname = target.value
				local fn = modname:gsub('%.', '/')
				local index = tonumber(target.value)
				self.codeBlob =
					-- first try path with /'s and .lua/.rua's
					app.codeBlobForFilename[modname]
					-- next try require-path with .'s
					or app.codeBlobForFilename[fn..'.lua']
					or app.codeBlobForFilename[fn..'.rua']
					-- or if it's just a number, then just use that blob #
					or (index and app.blobs.code[1+index])

				if self.codeBlob then
					target.tooltip = nil
					target.bgDesel = nil
				else
					target.tooltip = "couldn't find code blob"
					target.bgDesel = 2
				end
				self:readCodeBlob()
			end,
		},
	}
	self:addChild(self.codeTextField)

	x, y = 0, y + 8

	self.objectListPopup = UIWidget{
		owner = self,
		pos = {0, 16},
		size = {80, 240},
		-- FIXME
		--movable = true,
		--resizable = true,
		scrollableWithWheel = true,
		borderColorIndex = 12,
		visibility = 'visible',--'hidden',
		overflow = 'hidden',
		zIndex = 5,
		-- TODO scrollbars...
		events = {
			mouseup = function(target, e) e:stopPropagation() end,
			mousedown = function(target, e) e:stopPropagation() end,
			mousemove = function(target, e) e:stopPropagation() end,
			click = function(target, e) e:stopPropagation() end,
			wheel = function(target, e) e:stopPropagation() end,
			keyup = function(target, e) e:stopPropagation() end,
			keydown = function(target, e) e:stopPropagation() end,
			input = function(target, e) e:stopPropagation() end,
			change = function(target, e) e:stopPropagation() end,
		},
	}
	self:addChild(self.objectListPopup)

	self.propsList = UIWidget{
		owner = self,
		pos = {8, 24},
		size = {160, 240},
		-- FIXME
		--movable = true,
		--resizable = true,
		scrollableWithWheel = true,
		borderColorIndex = 12,
		visibility = 'hidden',
		overflow = 'hidden',
		-- TODO size to fit content ... on update, contentSize ... for now i'll put in this update
		zIndex = 6,
		-- TODO scrollbars...
		events = {
			mouseup = function(target, e) e:stopPropagation() end,
			mousedown = function(target, e) e:stopPropagation() end,
			mousemove = function(target, e) e:stopPropagation() end,
			click = function(target, e) e:stopPropagation() end,
			wheel = function(target, e) e:stopPropagation() end,
			-- [[ wait i want to block delete/backspace when an input handles it,
			-- but I don't want inputs to block ctrl+ whatever ... hmm
			keyup = function(target, e) e:stopPropagation() end,
			keydown = function(target, e) e:stopPropagation() end,
			input = function(target, e) e:stopPropagation() end,
			change = function(target, e) e:stopPropagation() end,
			--]]
		},
	}
	self:addChild(self.propsList)

	local function mapViewMouse(mapView, e)
		if not self.objectList then return end
		if e.type == 'mousemove' then
			local bestDepth = math.huge
			local bestObjIndex
			-- world space mouse pos and dir
			-- here, ray trace through the scene, test for any objects you hit
			for objIndex,o in ipairs(self.objectList) do
				if not self.hiddenIndexSet[objIndex] then
	--print('obj', objIndex)
					objMousePos:set(mousePos)
					objMouseDir:set(mouseDir)

					local ox,oy,oz = 0,0,0
					if o.pos then
						ox,oy,oz = readvec(o.pos)
	--print('pos', ox, oy, oz)
						--objMousePos:madToComp(-1, ox,oy,oz)
						objMousePos.x = objMousePos.x - ox
						objMousePos.y = objMousePos.y - oy
						objMousePos.z = objMousePos.z - oz
	--print('objMousePos', objMousePos, 'objMouseDir', objMouseDir)
					end

					-- inverse-transform mouse ray into object's local space
					local sx, sy, sz = 1, 1, 1
					if o.scale then
						sx, sy, sz = readvec(o.scale)
	--print('scale', sx, sy, sz)
						-- TODO if scale is < epsilon then I need to make more edge cases further down the line...
						local isx = (math.abs(sx) < epsilon and 1 or 1/sx)
						local isy = (math.abs(sy) < epsilon and 1 or 1/sy)
						local isz = (math.abs(sz) < epsilon and 1 or 1/sz)
						objMousePos:set(objMousePos.x * isx, objMousePos.y * isy, objMousePos.z * isz)
						objMouseDir:set(objMouseDir.x * isx, objMouseDir.y * isy, objMouseDir.z * isz)
						-- renormalize?
	--print('objMousePos', objMousePos, 'objMouseDir', objMouseDir)
					end

					-- parameter of line to intersection, in object-space
					local param

					if o.isTilemap
					and type(o.tileSize) == 'table'
					and #o.tileSize >= 2
					then
	--print('using o.isTilemap + o.tileSize')
						-- assume these are the tile-width / tile-height parameters...
						local tileSizeX, tileSizeY = readvec(o.tileSize)
	--print('tileSize', tileSizeX, tileSizeY)
						-- TODO this should be based on some 'drawAs16Or8' property
						local tileSizeBase = 16
						--[[
						param = axisAlignedPlaneLineIntersectParam(2, 0, 1, objMousePos, objMouseDir)
						--]]
						-- [[
						param = -objMousePos.z / objMouseDir.z
	--print('param', param)
						--]]

						-- intersect point in obj-space
						local tx = objMousePos.x + objMouseDir.x * param
						local ty = objMousePos.y + objMouseDir.y * param
	--print('mouse ray in object space', vec3d(tx, ty, 0))
						if not (tx >= 0 and tx < tileSizeX * tileSizeBase
							and ty >= 0 and ty < tileSizeY * tileSizeBase
						) then
							param = nil
						end
					elseif o.bbox then
						local min = o.bbox.min or o.bbox[1]
						local max = o.bbox.max or o.bbox[2]
						if type(min) == 'table' and #min == 3
						and type(max) == 'table' and #max == 3
						then
							b.min:set(readvec(min))
							b.max:set(readvec(max))
							param = lineBoxDist(b, objMousePos, objMouseDir)
						end
					elseif type(o.size) == 'table'
					and #o.size == 3
					then
	--print('using o.pos+o.size')
						b.min:set(0,0,0)
						b.max:set(readvec(o.size))
						param = lineBoxDist(b, objMousePos, objMouseDir)
					else
	--print('obj pos', ox, oy, oz)
	--print('mouseLine', mousePos, mouseDir)
						-- just go by ray distance
						param = linePointClosestParam(objMousePos, objMouseDir, vec3zero)
					end

					-- tileSize is xy
					if math.isfinite(param) and param >= 0 then
	--print('param', param)
						-- intersect point in obj-space
						local tx = objMousePos.x + objMouseDir.x * param
						local ty = objMousePos.y + objMouseDir.y * param
						local tz = objMousePos.z + objMouseDir.z * param	-- should always be zero...
	--print('mouse ray in object space', tx, ty, tz)
						-- have an intersection with the box
						-- now fwd-transform to find its world space coord (for distance testing, for best-dist, for best-obj)
						local mx = tx * sx + ox
						local my = ty * sy + oy
						local mz = tz * sz + oz
	--print('mouse ray intersect in world space', mx, my, mz)
						--local depth = mousePos:distSqComp(mx, my, mz)
						local depth = fwd:dotComp(mx - mousePos.x, my - mousePos.y, mz - mousePos.z)
	--print('obj', objIndex, 'pos', vec3d(ox,oy,oz), 'depth', depth)
	--print('depth', depth)
						if depth > 0 and depth < bestDepth then
	--print('...is best')
							bestDepth = depth
							bestObjIndex = objIndex
						end
					end
				end
			end

			if bestObjIndex then
				mouseRayBestDepth = bestDepth
				currentHoverPt:set(
					mousePos.x + mouseDir.x * mouseRayBestDepth,
					mousePos.y + mouseDir.y * mouseRayBestDepth,
					mousePos.z + mouseDir.z * mouseRayBestDepth
				)
				self.hoverObjIndex = bestObjIndex
			end
		end
		if e.type == 'mousedown' then
			local app = self.app
			local shift = app:key'lshift' or app:key'rshift'
			if not shift then
				self.selectedIndexSet:clear()
			end
			self.selectedIndexSet[self.hoverObjIndex] = not self.selectedIndexSet[self.hoverObjIndex] or nil
		end
	end
	self.mapView = UIWidget{
		owner = self,
		pos = {0, 16},
		size = {9999, 9999},
		events = {
			mousedown = mapViewMouse,
			mouseup = mapViewMouse,
			mousemove = mapViewMouse,
		},
	}
	self.mapView:addEventListener('mousemove', function(mapView, e)
		self.orbit:handleMouseMove()
		e:stopPropagation()
	end)
	function self.mapView.draw(mapView)
		-- TODO move editor update drawing into here
	end
	self:addChild(self.mapView)

	self.uiRoot:addEventListener('keydown', function(uiRoot, e)
		if e.sdl.key.key == sdl.SDLK_TAB then
			local propsList = self.propsList
			if propsList.visibility ~= 'hidden' then
				propsList.visibility = 'hidden'
			else
				self:openPropsList()
			end
		end
	end)

	local function onEditModeTextChange()
		local value = self.objectEditModeText
		local parts = string.split(value, ','):mapi(function(x)
			return tonumber(string.trim(x))
		end)

		if self.objectEditMode == 'translate' then
			local dx, dy, dz = self.totalTranslation:map(math.round):unpack()
			local usedx, usedy, usedz = self.axisFlags.x, self.axisFlags.y, self.axisFlags.z
			if next(self.axisFlags) == nil then usedx, usedy, usedz = true, true, true end
			if usedx then self.totalTranslation.x = parts[1] and parts:remove(1) or 0 end
			if usedy then self.totalTranslation.y = parts[1] and parts:remove(1) or 0 end
			if usedz then self.totalTranslation.z = parts[1] and parts:remove(1) or 0 end
			self:applyObjectEditMode()
		elseif self.objectEditMode == 'scale' then
			self.totalScale = parts[1] or 1
			self:applyObjectEditMode()
		elseif self.objectEditMode == 'rotate' then
			self.screenRotateAngle.w = parts[1] and parts:remove(1) or 0
			-- it should already by set to whatever fixed axis by axisFlags already, right?
			self.screenRotateAngle.x = parts[1] and parts:remove(1) or 0
			self.screenRotateAngle.y = parts[1] and parts:remove(1) or 0
			self.screenRotateAngle.z = parts[1] and parts:remove(1) or 1
			self:applyObjectEditMode()
		end
	end

	local function setObjectEditPos()
		if not self.objectList then return end
		self.posOrig = table.mapi(self.objectList, function(o)
			return vec3d(readvec(o.pos))
		end)
	end

	local function calcCOM()
		if not self.objectList then return end
		self.selCOM:set(0,0,0)
		local count = 0
		for i in pairs(self.selectedIndexSet) do
			if i >= 1 and i <= #self.objectList  then
				local x,y,z = readvec(self.objectList[i])
				self.selCOM.x = self.selCOM.x + x
				self.selCOM.y = self.selCOM.y + y
				self.selCOM.z = self.selCOM.z + z
				count = count + 1
			end
		end
		if count == 0 then
			self.objectEditMode = nil
		else
			local s = 1 / count
			self.selCOM.x = self.selCOM.x * s
			self.selCOM.y = self.selCOM.y * s
			self.selCOM.z = self.selCOM.z * s
		end
	end

	local function resetPosOrigs()
		if not self.objectList then return end
		if not self.posOrig then return end
		for i=1,#self.objectList do
			self.objectList[i].pos = {self.posOrig[i]:unpack()}
		end
	end

	-- TODO this is gonna interfere with the textfields so
	-- make it its own textfield and just give it focus when the ctrl hotkeys are pressed
	-- (or go back to handling it in :update separate of events...)
	self.uiRoot:addEventListener('keydown', function(uiRoot, e)
		local sdlkey = e.sdl.key.key
		local uikey = app:uikey()
		if self.objectEditMode then
			if uikey and (
				sdlkey == sdl.SDLK_G
				or sdlkey == sdl.SDLK_S
				or sdlkey == sdl.SDLK_R
			) then
				resetPosOrigs()
				self.objectEditMode = nil
			elseif sdlkey == sdl.SDLK_X then
				resetPosOrigs()
				self.axisFlags.x = not self.axisFlags.x or nil	-- 'or nil' so false's are nil's, so next(self.axisFlags) == nil means its empty
			elseif sdlkey == sdl.SDLK_Y then
				resetPosOrigs()
				self.axisFlags.y = not self.axisFlags.y or nil
			elseif sdlkey == sdl.SDLK_Z then
				resetPosOrigs()
				self.axisFlags.z = not self.axisFlags.z or nil
			elseif (sdlkey >= sdl.SDLK_0 and sdlkey <= sdl.SDLK_9)
			or sdlkey == sdl.SDLK_MINUS
			or sdlkey == sdl.SDLK_COMMA
			or sdlkey == sdl.SDLK_PERIOD
			then
				self.objectEditModeText = self.objectEditModeText .. string.char(sdlkey)
				onEditModeTextChange()
			elseif sdlkey == sdl.SDLK_BACKSPACE then
				self.objectEditModeText = self.objectEditModeText:sub(1, -2)
				onEditModeTextChange()
			elseif sdlkey == sdl.SDLK_RETURN then
				self.objectEditMode = nil
				self.axisFlags = {}
			end
		else
			--[[ this will interfere with backspace in inputs...
			if sdlkey == sdl.SDLK_BACKSPACE
			or sdlkey == sdl.SDLK_DELETE
			then
				-- TODO delete selected
				if self.objectList then
					for _,i in ipairs(self.selectedIndexSet:keys():sort():reverse()) do
						table.remove(self.objectList, i)
					end
					self.selectedIndexSet:clear()
					self:refreshObjectList()
				end
			elseif--]]if
			uikey and sdlkey == sdl.SDLK_A
			then
				if self.objectList then
					if next(self.selectedIndexSet) == nil then
						for i=1,#self.objectList do
							self.selectedIndexSet[i] = true
						end
					else
						self.selectedIndexSet:clear()
					end
				end
			elseif uikey and sdlkey == sdl.SDLK_G then
				self.objectEditMode = 'translate'
				self.objectEditModeText = ''
				setObjectEditPos()
				calcCOM()
				self.totalTranslation:set(0,0,0)
			elseif uikey and sdlkey == sdl.SDLK_S then
				self.objectEditMode = 'scale'
				self.objectEditModeText = ''
				setObjectEditPos()
				calcCOM()
				self.totalScreenTranslate:set(0,0)
			elseif uikey and sdlkey == sdl.SDLK_R then
				self.objectEditMode = 'rotate'
				self.objectEditModeText = ''
				setObjectEditPos()
				calcCOM()
				local mouseULX, mouseULY = app.ram.mousePos:unpack()
				local mouseX, mouseY = app:invTransform(mouseULX, mouseULY)
				self.rotateMouseScreenDownPos = (vec2d(mouseX, mouseY) - 128):normalize()
				self.rotateMouseScreenDownAngle = math.round(math.deg(self.rotateMouseScreenDownPos:angle()))
				self.screenRotateAngle = quatd(0,0,1,0)	-- angle-axis

				local drawViewInvMat = vec4x4fcol()
				drawViewInvMat:inv4x4(app.ram.viewMat)
				self.selRotFwdDir = vec3d(
					drawViewInvMat.ptr[8],
					drawViewInvMat.ptr[9],
					drawViewInvMat.ptr[10]
				):normalize()
			end
		end
	end, true)

	self:onCartLoad()
end

function EditLevel:onCartLoad()
	local app = self.app
	self.codeTextField.value = ''
	self.codeBlob = nil

	self.orbit = Orbit(self.app)
	self:resetOrbit()

	self.selectedIndexSet = table()
	self.hiddenIndexSet = table()
	self.hoverObjIndex = 1

	self.selCOM = vec3d()
	self.axisFlags = {}
	self.objectEditMode = ''
	self.objectEditModeText = ''
	self.totalTranslation = vec3d()			-- total translation since translate start, in world coordinates
	self.totalScreenTranslate = vec2d()		-- total translation since scale start, in screen coordinates.  TODO track in world coords and project to plane of vtxs
	self.totalScale = 1					-- total scale, calculated by self.totalScreenTranslate
	self.rotateMouseScreenDownPos = vec2d()	-- rotation mouse down screen coordinates relative to center

	self:readCodeBlob()

	-- either refresh it or just hide it
	self.propsList.visibility = 'hidden'
end

function EditLevel:resetOrbit()
	self.orbit.pos.z = 5
	self.orbit.angle:set(0,0,0,1)
	self.orbit.ortho = true
	self.orbit.orthoWidth = 16
end

function EditLevel:readCodeBlob()
	if not self.codeBlob then
		self.objectList = nil
		self.levelLoadErr = nil
	else
		xpcall(function()
			self.objectList = assert.type(
				assert(load(self.codeBlob:toBinStr()))(),
				'table'
			)
		end, function(err)
			self.levelLoadErr = 'for codeBlob #'
					..((self.app.blobs.code:findi(self.codeBlob) or 0)-1)
					..'\n'
				..'got error: '..err..'\n'
				..debug.traceback()
io.stderr:write(self.levelLoadErr, '\n')
		end)
	end

	self:refreshObjectList()
end

function EditLevel:refreshObjectList()
	for i=#self.objectListPopup.children,1,-1 do
		self.objectListPopup.children[i]:remove()
	end
	self.objectListPopup.scrollOffset:set(0,0)
	local x0 = 1
	local x, y = x0, 1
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
				if not self.objectList then return end
				table.insert(self.objectList, {})
				-- TODO just add new ui components for this object
				self:refreshObjectList()
				-- TODO scroll to make sure this is in view (and correct cart loader page on this behaivor as well)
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
				if self.objectList then
					for _,i in ipairs(self.selectedIndexSet:keys():sort():reverse()) do
						table.remove(self.objectList, i)
					end
					self:refreshObjectList()
					self.selectedIndexSet:clear()
				end
				-- TODO refresh only what ui changed
				-- TODO scroll to fit content
			end,
		},
	})
	x = x + 7
	self.objectListPopup:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = upchar,
		events = {
			click = function()
				-- TODO move *all* selected up, not just the first
				if not self.objectList then return end
				local selectedIndex = next(self.selectedIndexSet)
				if not selectedIndex or selectedIndex == 1 then return end
				if not self.objectList[selectedIndex] then return end
				-- TODO do this to all selected objects?
				local o = table.remove(self.objectList, selectedIndex)
				self.selectedIndexSet[selectedIndex] = nil
				selectedIndex = selectedIndex - 1
				self.selectedIndexSet:clear()
				self.selectedIndexSet[selectedIndex] = true
				table.insert(self.objectList, selectedIndex, o)
				self:refreshObjectList()
				-- TODO refresh only what ui changed
			end,
		},
	})
	x = x + 7
	self.objectListPopup:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = downchar,
		events = {
			click = function()
				-- TODO move *all* selected down, not just the first
				if not self.objectList then return end
				local selectedIndex = next(self.selectedIndexSet)
				if not selectedIndex or selectedIndex >= #self.objectList then return end
				if not self.objectList[selectedIndex] then return end
				local o = table.remove(self.objectList, selectedIndex)
				self.selectedIndexSet[selectedIndex] = nil
				selectedIndex = selectedIndex - 1
				self.selectedIndexSet:clear()
				self.selectedIndexSet[selectedIndex] = true
				table.insert(self.objectList, self.selectedIndex, o)
				self:refreshObjectList()
				-- TODO refresh only what ui changed
			end,
		},
	})
	x, y = x0, y + 8
	if self.objectList then
		for i,o in ipairs(self.objectList) do
			self.objectListPopup:addChild(UIButton{
				owner = self,
				pos = {x, y},
				text = 'O',
				isset = function() return not self.hiddenIndexSet[i] end,
				tooltip = 'hide',
				events = {
					click = function()
						self.hiddenIndexSet[i] = not self.hiddenIndexSet[i] or nil
					end,
				},
			})
			x = x + 7
			local function maxlen(s, n)
				return #s < n and s or s:sub(1, n)..'...'
			end
			self.objectListPopup:addChild(UIButton{
				owner = self,
				pos = {x, y},
				text = '#'..i..' = '..maxlen(tolua(o), 10),	-- hmm overdraw is still going slow
				isset = function()
					return self.selectedIndexSet[i]
				end,
				events = {
					mouseenter = function()
						self.hoverObjIndex = i
					end,
					click = function()
						local app = self.app
						local shift = app:key'lshift' or app:key'rshift'
						if not shift then
							self.selectedIndexSet:clear()
						end
						self.selectedIndexSet[i] = not self.selectedIndexSet[i] or nil
						self:openPropsList()
					end,
				},
			})
			x, y = x0, y + 8
		end
	end
end

function EditLevel:openPropsList()
	local propsList = self.propsList
	propsList.visibility = 'visible'
	for i=#propsList.children,1,-1 do
		propsList.children[i]:remove()
	end
	propsList.scrollOffset:set(0,0)
	local x0 = 1
	local x, y = x0, 1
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

	self.selectedKeyIndex = nil

	local selectedIndex = next(self.selectedIndexSet)
	if not selectedIndex then return end
	local o = self.objectList[selectedIndex]
	if not o then return end
	local okeys = table.keys(o):sort(function(a,b)
		local ta, tb = type(a), type(b)
		if ta ~= tb then return ta < tb end
		return a < b
	end)

	propsList:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = '+',
		events = {
			click = function()
				-- find unique key
				for i=1,math.huge do
					if not okeys:findi(i) then
						okeys:insert(i)
						-- TODO just add the one ui row
						-- until then, we need to store at least something in the value:
						o[i] = true
						self:openPropsList()
						return
					end
				end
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
				if not self.selectedKeyIndex then return end
				o[okeys[self.selectedKeyIndex]] = nil
				-- TODO just delete the one
				self:openPropsList()
			end,
		},
	})

	x, y = x0, y + 8

	for ki=1,#okeys do
		local kvdiv = UIWidget{
			owner = self,
			pos = {x, y},
			size = {160, 8},
			events = {
				focus = function()
					-- TODO change background color when selected?
					self.selectedKeyIndex = ki
					self.bgColorIndex = 2
				end,
				blur = function()
					self.bgColorIndex = nil -- default
				end,
			},
		}
		propsList:addChild(kvdiv)
		x = x + 6

		-- change key
		kvdiv:addChild(UITextField{
			owner = self,
			pos = {x, 0},
			width = 80,
			overflow = 'hidden',	-- TODO  all text fields hide their overflow?
			value = tolua(okeys[ki]),
			events = {
				change = function(target, e)
					local success, result = pcall(fromlua, target.value)
					if not success then
						target.bgDesel = 2
						-- TODO tooltip red background
						target.tooltip = result
					elseif not result then
						target.bgDesel = 2
						-- TODO tooltip red background
						target.tooltip = 'evaluated to nil'
					else
						target.tooltip = nil
						target.bgDesel = nil
						local oldvalue = o[okeys[ki]]
						o[okeys[ki]] = nil
						okeys[ki] = result
						o[okeys[ki]] = oldvalue
						self:writeCodeBlob()
					end
				end,
			},
		})
		x = x + 80 + 1

		-- change value
		kvdiv:addChild(UITextField{
			owner = self,
			pos = {x, 0},
			width = 512,
			overflow = 'hidden',
			value = tolua(o[okeys[ki]]),
			events = {
				change = function(target, e)
					local success, result = pcall(fromlua, target.value)
					if not success then
						target.tooltip = result
						target.bgDesel = 2
						-- TODO tooltip red background
					else
						target.tooltip = nil
						target.bgDesel = nil
						o[okeys[ki]] = result
						self:writeCodeBlob()
					end
				end,
			},
		})
		-- see if we need a hyperlink to the other resource's editor page
		local k = okeys[ki]
		if k == 'sprite' then
			x = 160 - 5	-- kvdiv width - button width
			kvdiv:addChild(UIButton{
				owner = self,
				pos = {x, 0},
				text = '>',
				tooltip = 'goto '..k,
				events = {
					click = function(target, e)
						local app = self.app
						-- TODO combine these into 'setEditMode' ?
						app.editMode = 'sheet'
						local editor = app[self.editFieldForMode[app.editMode]]
						app:setMenu(editor)

						-- TODO choose editor's selected-sprite based on o.sprite
						-- also choose its size based on o.size

						local sheetIndex = tonumber(o.sheet)
						if sheetIndex then
							editor.sheetBlobIndex = sheetIndex
						-- else zero? or keep it what it was?
						end
						local paletteIndex = tonumber(o.palette)
						if paletteIndex then
							editor.paletteBlobIndex = paletteIndex
						end
						local paletteOffset = tonumber(o.paletteOffset)
						if paletteOffset then
							editor.paletteOffset = paletteOffset
						end
					end,
				},
			})
		elseif k == 'sheet' then
			x = 160 - 5	-- kvdiv width - button width
			kvdiv:addChild(UIButton{
				owner = self,
				pos = {x, 0},
				text = '>',
				tooltip = 'goto '..k,
				events = {
					click = function(target, e)
						local app = self.app
						-- TODO combine these into 'setEditMode' ?
						app.editMode = 'sheet'
						local editor = app[self.editFieldForMode[app.editMode]]
						app:setMenu(editor)

						local sheetIndex = tonumber(o.sheet)
						if sheetIndex then
							editor.sheetBlobIndex = sheetIndex
						-- else zero? or keep it what it was?
						end
						local paletteIndex = tonumber(o.palette)
						if paletteIndex then
							editor.paletteBlobIndex = paletteIndex
						end
						local paletteOffset = tonumber(o.paletteOffset)
						if paletteOffset then
							editor.paletteOffset = paletteOffset
						end
					end,
				},
			})
		elseif k == 'palette' then
			x = 160 - 5	-- kvdiv width - button width
			kvdiv:addChild(UIButton{
				owner = self,
				pos = {x, 0},
				text = '>',
				tooltip = 'goto '..k,
				events = {
					click = function(target, e)
						local app = self.app
						-- there's no dedicated palette editor so just use the sheet?  or pick based on what other fielsd are there, i.e. voxelmap, voxcolormap, sprite, etc?

						-- TODO combine these into 'setEditMode' ?
						app.editMode = 'sheet'
						local editor = app[self.editFieldForMode[app.editMode]]
						app:setMenu(editor)

						local sheetIndex = tonumber(o.sheet)
						if sheetIndex then
							editor.sheetBlobIndex = sheetIndex
						-- else zero? or keep it what it was?
						end
						local paletteIndex = tonumber(o.palette)
						if paletteIndex then
							editor.paletteBlobIndex = paletteIndex
						end
						local paletteOffset = tonumber(o.paletteOffset)
						if paletteOffset then
							editor.paletteOffset = paletteOffset
						end
					end,
				},
			})
		elseif k == 'tilemap' then
			x = 160 - 5	-- kvdiv width - button width
			kvdiv:addChild(UIButton{
				owner = self,
				pos = {x, 0},
				text = '>',
				tooltip = 'goto '..k,
				events = {
					click = function(target, e)
						local app = self.app
						-- TODO combine these into 'setEditMode' ?
						app.editMode = 'tilemap'
						local editor = app[self.editFieldForMode[app.editMode]]
						app:setMenu(editor)

						-- TODO also use .tileBBox .... or .tilePos + .size or .tileSize or something
						-- also choose its size based on o.size

						local tilemapIndex = tonumber(o.tilemap)
						if tilemapIndex then
							editor.tilemapBlobIndex = tilemapIndex
						-- else zero? or keep it what it was?
						end
						local sheetIndex = tonumber(o.sheet)
						if sheetIndex then
							editor.sheetBlobIndex = sheetIndex
						-- else zero? or keep it what it was?
						end
						local paletteIndex = tonumber(o.palette)
						if paletteIndex then
							editor.paletteBlobIndex = paletteIndex
						end
						--[[ TODO support paletteOffset in the tilemap editor?
						-- or nah?  cuz it already has high 3 bits of palette offset
						local paletteOffset = tonumber(o.paletteOffset)
						if paletteOffset then
							editor.paletteOffset = paletteOffset
						end
						--]]
					end,
				},
			})

		-- TODO .brush
		-- TODO .mesh3d
		-- TODO .voxel ... really just .mesh3d right, but with orientation/scaling?
		elseif k == 'voxelmap' then
			x = 160 - 5	-- kvdiv width - button width
			kvdiv:addChild(UIButton{
				owner = self,
				pos = {x, 0},
				text = '>',
				tooltip = 'goto '..k,
				events = {
					click = function(target, e)
						local app = self.app
						-- TODO combine these into 'setEditMode' ?
						app.editMode = 'voxelmap'
						local editor = app[self.editFieldForMode[app.editMode]]
						app:setMenu(editor)

						local voxelmapIndex = tonumber(o.voxelmap)
						if voxelmapIndex then
							editor.voxelmapBlobIndex = voxelmapIndex
						-- else ... don't goto voxelmap editor?
						end
						local sheetIndex = tonumber(o.sheet)
						if sheetIndex then
							editor.sheetBlobIndex = sheetIndex
						-- else zero? or keep it what it was?
						end
						local paletteIndex = tonumber(o.palette)
						if paletteIndex then
							editor.paletteBlobIndex = paletteIndex
						end
						local paletteOffset = tonumber(o.paletteOffset)
						if paletteOffset then
							editor.paletteOffset = paletteOffset
						end
					end,
				},
			})
		elseif k == 'voxcolormap' then
			x = 160 - 5	-- kvdiv width - button width
			kvdiv:addChild(UIButton{
				owner = self,
				pos = {x, 0},
				text = '>',
				tooltip = 'goto '..k,
				events = {
					click = function(target, e)
						local app = self.app
						-- TODO combine these into 'setEditMode' ?
						app.editMode = 'voxcolormap'
						local editor = app[self.editFieldForMode[app.editMode]]
						app:setMenu(editor)

						local voxColorMapIndex = tonumber(o.voxcolormap)
						if voxColorMapIndex then
							editor.voxColorMapBlobIndex = voxColorMapIndex
						-- else ... don't goto voxcolormap editor?
						end
						local paletteIndex = tonumber(o.palette)
						if paletteIndex then
							editor.paletteBlobIndex = paletteIndex
						end
						local paletteOffset = tonumber(o.paletteOffset)
						if paletteOffset then
							editor.paletteOffset = paletteOffset
						end
					end,
				},
			})
		else
			x = x + 80 + 1
		end

		x, y = x0, y + 8
	end
end

function EditLevel:writeCodeBlob()
	if not self.codeBlob then return end
	local metainfo = self.codeBlob:getMetaInfo()
	metainfo.codeUnarchivedFormat = 'plain-text'
	metainfo.codeBlobFormat = 'plain-text'

	xpcall(function()
		local data = ''
		for _,k in ipairs(table.keys(metainfo):sort()) do
			data = data .. '-- '..k..' = '..tostring(metainfo[k])..'\n'
		end
		data = data .. '\n'
		data = data .. 'return '..assert(tolua((assert(self.objectList, "couldn't find objectList"))))..'\n'

		-- no zero term, right? because that adds a \0 to our data which is bad, right?
		--data = data .. '\0'

		local n = #data
		self.codeBlob.vec:resize(n)
		ffi.copy(self.codeBlob.vec.v, data, n)
		self:updateBlobChanges()
	end, function(err)
		io.stderr:write(err..'\n'..debug.traceback())
	end)
end

function EditLevel:applyObjectEditMode()
	if not self.objectList then return end

	local usedx = self.axisFlags.x
	local usedy = self.axisFlags.y
	local usedz = self.axisFlags.z
	-- none set == all set
	if next(self.axisFlags) == nil then
		usedx, usedy, usedz = true, true, true
	end

	for i in pairs(self.selectedIndexSet) do
		if i >= 1 and i <= #self.objectList then
			local o = self.objectList[i]
			local orig = self.posOrig[i]
			if self.objectEditMode == 'translate' then
				o.pos = {orig:unpack()}
				if usedx then o.pos[1] = o.pos[1] + self.totalTranslation.x end
				if usedy then o.pos[2] = o.pos[2] + self.totalTranslation.y end
				if usedz then o.pos[3] = o.pos[3] + self.totalTranslation.z end
			elseif self.objectEditMode == 'scale' then
				o.pos = {orig:unpack()}
				if usedx then o.pos[1] = (o.pos[1] - self.selCOM.x) * self.totalScale + self.selCOM.x end
				if usedy then o.pos[2] = (o.pos[2] - self.selCOM.y) * self.totalScale + self.selCOM.y end
				if usedz then o.pos[3] = (o.pos[3] - self.selCOM.z) * self.totalScale + self.selCOM.z end
			elseif self.objectEditMode == 'rotate' then
				local q = quatd():fromAngleAxis(
					self.screenRotateAngle.x,
					self.screenRotateAngle.y,
					self.screenRotateAngle.z,
					self.screenRotateAngle.w
				)
				local pos = orig - self.selCOM
				pos = q:rotate(pos)
				pos = pos + self.selCOM
				o.pos = {pos:unpack()}
			end
		end
	end
end



local objColor = 12
local selColor = 27


local modelMatPush = matArrType()
function EditLevel:update()
	local app = self.app
	local ram = app.ram
	local gameEnv = app.gameEnv

	-- already called?
	app:matMenuReset()

	local lastMouseULX = tonumber(app.ram.lastMousePos.x)
	local lastMouseULY = tonumber(app.ram.lastMousePos.y)
	local mouseULX = tonumber(app.ram.mousePos.x)
	local mouseULY = tonumber(app.ram.mousePos.y)
	local mouseX, mouseY = app:invTransform(mouseULX, mouseULY)

	local orbit = self.orbit
	local negfwdx, negfwdy, negfwdz = orbit.angle:zAxisUnpack()
	fwd:set(-negfwdx, -negfwdy, -negfwdz)
	local right = orbit.angle:xAxis()
	local up = orbit.angle:yAxis()
	local ar = app.width / app.height
	if orbit.ortho then
		mousePos = orbit.pos
			+ right * orbit.orthoWidth * ar * (mouseULX / app.width * 2 - 1)
			- up * orbit.orthoWidth * (mouseULY / app.height * 2 - 1)
		mouseDir:set(fwd:unpack())
	else
		mousePos:set(orbit.pos:unpack())
		local mouseCoeffX = (mouseX - 128 * app.width / app.height) / 128
		local mouseCoeffY = -(mouseY - 128) / 128
		mouseDir:set(fwd:unpack())
		mouseDir:madToComp(mouseCoeffX, right:unpack())
		mouseDir:madToComp(mouseCoeffY, up:unpack())
	end

	self.mapView.pos:set(0, 16)
	self.mapView.size:set(
		self.mapView.parent.size.x,
		self.mapView.parent.size.y - 16
	)

	self.propsList.size:set(self.propsList.contentBBox.max)

	-- accepts object
	local editorDrawObject = gameEnv and gameEnv.numo9_editorDrawObject
	if type(editorDrawObject) ~= 'function' then editorDrawObject = nil end

	EditLevel.super.update(self)

	if not self.codeBlob then
		app:drawMenuText("specify a code blob: number or require path", 4, 128)
	elseif not self.objectList then
		app:drawMenuText("didn't get a valid table back from requiring the level file", 4, 128)
	else
		orbit:beginDraw()

		drawPlus3D(app, currentHoverPt.x, currentHoverPt.y, currentHoverPt.z, 1,1,1, 3)

		for objIndex,o in ipairs(self.objectList) do
			if not self.hiddenIndexSet[objIndex] then
				ffi.copy(modelMatPush, ram.modelMat, ffi.sizeof(modelMatPush))

				local color = self.selectedIndexSet[objIndex] and selColor
					or objIndex == self.hoverObjIndex and 3
					or objColor

				-- draw object here
				if o.pos then
					app:mattrans(readvec(o.pos))
				end
				local isx,isy,isz = 1,1,1
				if o.scale then
					local sx,sy,sz = readvec(o.scale)
					app:matscale(sx,sy,sz)
					isx = math.abs(sx) < epsilon and 1 or 1/sx
					isy = math.abs(sy) < epsilon and 1 or 1/sy
					isz = math.abs(sz) < epsilon and 1 or 1/sz
				end

				-- TODO angle ...

				local size = o.size
				if size then
					b.min:set(0,0,0)
					b.max:set(readvec(size))
					drawBox(app, b, color)
				else
					drawPlus3D(app, 0,0,0, .5*isx, .5*isy, .5*isz, color)

					local bbox = o.bbox
					if bbox then
						local min = bbox.min or bbox[1]
						local max = bbox.max or bbox[2]
						if min and max then
							local mx, my, mz = readvec(min)
							local nx, ny, nz = readvec(max)
							b.min.x, b.min.y, b.min.z = mx, my, mz
							b.max.x, b.max.y, b.max.z = nx, ny, ny
							drawBox(app, b, color)
						end
					end
				end

				if editorDrawObject
				--or o.class
				then
					local success, result = xpcall(editorDrawObject, nil, o, self.objectList)
					if not success then
						-- TODO just display it somewhere ...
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

				end

				ffi.copy(ram.modelMat, modelMatPush, ffi.sizeof(modelMatPush))
				app:onModelMatChange()
			end
		end

		if (
			self.objectEditMode == 'translate'
			or self.objectEditMode == 'scale'
			or self.objectEditMode == 'rotate'
		)
		and (
			mouseULX ~= lastMouseULX
			or mouseULY ~= lastMouseULY
		)
		then
			-- inverse-transform screen-coordinates into world-coordinates
			-- translate/scale accordingly

			local sx, sy, sz
			for i in pairs(self.selectedIndexSet) do
				if i >= 1
				and i <= #self.objectList
				then
					local vx, vy, vz = readvec(self.objectList[i].pos)
					sx, sy, sz = app:transform(vx, vy, vz, 1)
					break
				end
			end

			local x1b, y1b, z1b, w1b = app:invTransform(lastMouseULX, lastMouseULY, sz or 0)
			local invw1b = 1 / w1b
			x1b = x1b * invw1b
			y1b = y1b * invw1b
			z1b = z1b * invw1b

			local x2b, y2b, z2b, w2b = app:invTransform(mouseULX, mouseULY, sz or 0)
			local invw2b = 1 / w2b
			x2b = x2b * invw2b
			y2b = y2b * invw2b
			z2b = z2b * invw2b

			local dx = x2b - x1b
			local dy = y2b - y1b
			local dz = z2b - z1b

			local usedx = self.axisFlags.x
			local usedy = self.axisFlags.y
			local usedz = self.axisFlags.z
			-- none set == all set
			if next(self.axisFlags) == nil then
				usedx, usedy, usedz = true, true, true
			end

			local rotAxis
			if self.objectEditMode == 'rotate' then
				if usedx and usedy and usedz then
					rotAxis = self.selRotFwdDir
				else
					rotAxis = self.selRotFwdDir:clone()
					-- if you press 'r' then 'x', you expect x-axis rotations, which means ... none of the other axii ...
					if usedx and not usedy and not usedz then
						rotAxis:set(1,0,0)
					elseif not usedx and usedy and not usedz then
						rotAxis:set(0,1,0)
					elseif not usedx and not usedy and usedz then
						rotAxis:set(0,0,1)
					-- push 'x' and 'y' means rotate the xy plane ...
					elseif usedx and usedy and not usedz then
						rotAxis.z = 0
					elseif usedx and not usedy and usedz then
						rotAxis.y = 0
					elseif not usedx and usedy and usedz then
						rotAxis.x = 0
					end
					rotAxis = rotAxis:normalize()
				end
			end

			if self.objectEditMode == 'translate' then
				if not self.editTexCoords then
					self.totalTranslation.x = self.totalTranslation.x + dx
					self.totalTranslation.y = self.totalTranslation.y + dy
					self.totalTranslation.z = self.totalTranslation.z + dz
				else
					self.totalTranslation.x = self.totalTranslation.x - tonumber(mouseULX - lastMouseULX) / 256
					self.totalTranslation.y = self.totalTranslation.y - tonumber(mouseULY - lastMouseULY) / 256
				end
			elseif self.objectEditMode == 'scale' then
				self.totalScreenTranslate.x = self.totalScreenTranslate.x + mouseULX - lastMouseULX
				self.totalScreenTranslate.y = self.totalScreenTranslate.y + mouseULY - lastMouseULY
				-- TODO instead, project dx,dy,dz onto the regression plane of all selected vtxs
				self.totalScale = 1 + .01 * self.totalScreenTranslate.x
			elseif self.objectEditMode == 'rotate' then
				local mouseCurrentAngle = math.round(math.deg((vec2d(mouseX, mouseY) - 128):angle()))
				-- negative because screen coordinates are a LHS system
				-- TODO TODO TODO make *everything* RHS and even screen-space origin in lower-left
				self.screenRotateAngle.x = rotAxis.x
				self.screenRotateAngle.y = rotAxis.y
				self.screenRotateAngle.z = rotAxis.z
				self.screenRotateAngle.w = -(mouseCurrentAngle - self.rotateMouseScreenDownAngle)
			end

			-- actually translate/rotate/scale based on the state vars
			-- for translate, this is self.totalTranslation
			-- for scale, this is self.totalScale
			-- for rotate, this is self.screenRotateAngle
			self:applyObjectEditMode()
		end

		orbit:endDraw()

--[[
app:drawMenuText(#self.objectList.." objects", 80, 16)
app:drawMenuText('best depth '..mouseRayBestDepth, 80, 24)
app:drawMenuText(('intersect {%.3f, %.3f, %.3f}'):format(currentHoverPt:unpack()), 80, 32)
app:drawMenuText(('mousePos {%.3f, %.3f, %.3f}'):format(mousePos:unpack()), 80, 40)
app:drawMenuText(('mouseDir {%.3f, %.3f, %.3f}'):format(mouseDir:unpack()), 80, 48)
--]]

		local x, y = 180, 16
		if self.objectEditMode == 'translate' then
			local dx, dy, dz = self.totalTranslation:map(math.round):unpack()
			local usedx, usedy, usedz = self.axisFlags.x, self.axisFlags.y, self.axisFlags.z
			if next(self.axisFlags) == nil then usedx, usedy, usedz = true, true, true end
			if not usedx then dx = 0 end
			if not usedy then dy = 0 end
			if not usedz then dz = 0 end
			if not self.editTexCoords then
				app:drawMenuText('xlate='..dx..', '..dy..', '..dz, x, y)
			else
				app:drawMenuText('xlate='..math.round(dx / 256)..', '..math.round(dy / 256), x, y)
			end
		elseif self.objectEditMode == 'scale' then
			app:drawMenuText('scale='..self.totalScale, x, y)
		elseif self.objectEditMode == 'rotate' then
			app:drawMenuText('rot='..self.screenRotateAngle.w..' @ '..vec3d(trunc3(self.screenRotateAngle:unpack())), x, y)
		end
		y = y + 8
	end


	if not self:newUI_update()
	and self.objectList
	then
		orbit:handleKeys(self)
	end
end

return EditLevel
