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
local assert = require 'ext.assert'
local table = require 'ext.table'
local tolua = require 'ext.tolua'
local fromlua = require 'ext.fromlua'
local xpcall = require 'ext.xpcall'{xpcall=xpcall}	-- don't let the env default to _G...
local vec2d = require 'vec-ffi.vec2d'
local vec3d = require 'vec-ffi.vec3d'
local box3d = require 'vec-ffi.box3d'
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


local function readvec(v)
	if type(v) ~= 'table' then return 0,0,0 end
	return
		v.x or v[1] or 0,
		v.y or v[2] or 0,
		v.z or v[3] or 0
end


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
				local codeBlobIndex = app.blobs.code:findi(self.codeBlob)
				app.editMode = 'code'
				app:setMenu(app.editCode)
				app.editCode:setBlobIndex(codeBlobIndex-1)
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
		borderColorIndex = 12,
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
				e:stopPropagation()
				target.scrollOffset.x = target.scrollOffset.x - 8 * e.sdl.wheel.x
				target.scrollOffset.y = target.scrollOffset.y - 8 * e.sdl.wheel.y
			end,
		},
	}
	self:addChild(self.objectListPopup)

	self.propsList = UIWidget{
		owner = self,
		pos = {8, 24},
		size = {160, 240},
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
			wheel = function(target, e)
				e:stopPropagation()
				target.scrollOffset.x = target.scrollOffset.x - 8 * e.sdl.wheel.x
				target.scrollOffset.y = target.scrollOffset.y - 8 * e.sdl.wheel.y
			end,
		},
	}
	self:addChild(self.propsList)

	--[[ not same as in edit.voxelmap and edit.voxcolormap
	-- those step the origin fwd a small bit
	local function getMouseRay()
		local mousePos = self.orbit.pos:clone()
		local mouseX, mouseY = app.ram.mousePos:unpack()
		local mouseCoeff = vec2d(
			2 * (mouseX - .5 * app.width) / app.height,
			-2 * (mouseY - .5 * app.height) / app.height)
		local mouseDir =
			- self.orbit.angle:zAxis()
			+ self.orbit.angle:xAxis() * mouseCoeff.x
			+ self.orbit.angle:yAxis() * mouseCoeff.y

		return mousePos, mouseDir
	end
	--]]

	local function mapViewMouse(mapView, e)
		if not self.objectList then return end
		local bestDistSq = math.huge
		local bestObjIndex
		if e.type == 'mousemove' then
			-- world space mouse pos and dir
			--local mousePos, mouseDir = getMouseRay() -- I don't trust this
			local mousePos = self.mousePos
			local mouseDir = self.mouseDir
			-- here, ray trace through the scene, test for any objects you hit
			for objIndex,o in ipairs(self.objectList) do
--print('obj', objIndex)
--print('mousePos', mousePos, 'mouseDir', mouseDir)
				local objMousePos = self.mousePos:clone()
				local objMouseDir = self.mouseDir:clone()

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

				local param
				if o.isTilemap
				and type(o.tileSize) == 'table'
				and #o.tileSize >= 2
				then
--print('using o.isTilemap + o.tileSize')
					local tileSizeX, tileSizeY = readvec(o.tileSize)
--print('tileSize', tileSizeX, tileSizeY)
					param = axisAlignedPlaneLineIntersectParam(2, 0, 1, objMousePos, objMouseDir)

					-- intersect point in obj-space
					local tx = objMousePos.x + objMouseDir.x * param
					local ty = objMousePos.y + objMouseDir.y * param
--print('mouse ray in object space', tx, ty, tz)
					if not (tx >= 0 and tx < tileSizeX
						and ty >= 0 and ty < tileSizeY
					) then
						param = nil
					end

				elseif o.bbox then
					local min = o.bbox.min or o.bbox[1]
					local max = o.bbox.max or o.bbox[2]
					if type(min) == 'table' and #min == 3
					and type(max) == 'table' and #max == 3
					then
						local box = box3d()
						box.min:set(readvec(min))
						box.max:set(readvec(max))
						param = lineBoxDist(box, objMousePos, objMouseDir)
					end
				elseif type(o.size) == 'table'
				and #o.size == 3
				then
--print('using o.pos+o.size')
					local box = box3d()
					box.max:set(readvec(o.size))
					param = lineBoxDist(box, objMousePos, objMouseDir)
				else
--print('obj pos', ox, oy, oz)
--print('mouseLine', mousePos, mouseDir)
					-- just go by ray distance
					param = linePointClosestParam(objMousePos, objMouseDir, vec3d(0,0,0))
				end

				-- tileSize is xy
				if param and param >= 0 then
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
					--local distSq = mousePos:distSqComp(mx, my, mz)
					local distSq = (mousePos.x - mx)^2 + (mousePos.y - my)^2 + (mousePos.z - mz)^2
--print('distSq', distSq)
					if distSq <= bestDistSq then
--print('...is best')
						bestDistSq = distSq
						bestObjIndex = objIndex
					end
				end

				if bestObjIndex then
					self.hoverObjIndex = bestObjIndex
				end
			end
		end
		if e.type == 'mousedown' then
			self.selectedIndex = self.hoverObjIndex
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

	self:onCartLoad()
end

function EditLevel:onCartLoad()
	local app = self.app
	self.codeTextField.value = ''
	self.codeBlob = nil

	self.orbit = Orbit(self.app)
	self.orbit.pos.z = 5
	self.orbit.angle:set(0,0,0,1)
	self.orbit.ortho = true
	self.orbit.orthoWidth = 16

	self.selectedIndex = 1
	self.hoverObjIndex = 1

	self:readCodeBlob()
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
			self.levelLoadErr = err..'\n'..debug.traceback()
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
				if not self.objectList then return end
				if not self.selectedIndex then return end
				table.remove(self.objectList, self.selectedIndex)
				self:refreshObjectList()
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
				if not self.objectList then return end
				if not self.selectedIndex or self.selectedIndex == 1 then return end
				if not self.objectList[self.selectedIndex] then return end
				local o = table.remove(self.objectList, self.selectedIndex)
				table.insert(self.objectList, self.selectedIndex-1, o)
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
				if not self.objectList then return end
				if not self.selectedIndex or self.selectedIndex >= #self.objectList then return end
				if not self.objectList[self.selectedIndex] then return end
				local o = table.remove(self.objectList, self.selectedIndex)
				table.insert(self.objectList, self.selectedIndex+1, o)
				self:refreshObjectList()
				-- TODO refresh only what ui changed
			end,
		},
	})
	x, y = x0, y + 8
	if self.objectList then
		for i,o in ipairs(self.objectList) do
			local button = UIButton{
				owner = self,
				pos = {x, y},
				text = '#'..i..' = '..tolua(o),
				isset = function()
					return i == self.selectedIndex
				end,
				events = {
					mouseenter = function()
						self.selectedIndex = i
					end,
					click = function()
						self.selectedIndex = i
						self:openPropsList()
					end,
				},
			}
			self.objectListPopup:addChild(button)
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

	local o = self.objectList[self.selectedIndex]
	if not o then return end
	local okeys = table.keys(o):sort()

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
			data = data .. k..' = '..tostring(metainfo[k])..'\n'
		end
		data = data .. '\n'
		data = data .. 'return '..assert(tolua((assert(self.objectList, "couldn't find objectList"))))..'\n'

		local n = #data+1
		self.codeBlob.vec:resize(n)
		ffi.copy(self.codeBlob.vec.v, data, n)
		self:updateBlobChanges()
	end, function(err)
		io.stderr:write(err..'\n'..debug.traceback())
	end)
end

local objColor = 12
local selColor = 27

local b = box3d()
local modelMatPush = matArrType()
function EditLevel:update()
	local app = self.app
	local ram = app.ram
	local gameEnv = app.gameEnv

	local mouseULX = tonumber(app.ram.mousePos.x)
	local mouseULY = tonumber(app.ram.mousePos.y)

	app:matMenuReset()

	local mouseX, mouseY = app:invTransform(mouseULX, mouseULY)
	local mousePos = self.orbit.pos:clone()
	local mouseCoeff = vec2d(
		(mouseX - 128) / 128,
		-(mouseY - 128) / 128)
	local fwd = -self.orbit.angle:zAxis()
	local mouseDir = fwd
		+ self.orbit.angle:xAxis() * mouseCoeff.x
		+ self.orbit.angle:yAxis() * mouseCoeff.y
	self.mouseCoeff = mouseCoeff
	self.mousePos = mousePos
	self.mouseDir = mouseDir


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
		self.orbit:beginDraw()

		local fwd = -self.orbit.angle:zAxis()
		app:drawSolidLine3D(
			self.mousePos.x + fwd.x * 10,
			self.mousePos.y + fwd.y * 10,
			self.mousePos.z + fwd.z * 10,
			self.mousePos.x + self.mouseDir.x * 10,
			self.mousePos.y + self.mouseDir.y * 10,
			self.mousePos.z + self.mouseDir.z * 10,
			2)

		for objIndex,o in ipairs(self.objectList) do
			ffi.copy(modelMatPush, ram.modelMat, ffi.sizeof(modelMatPush))
			local color = objIndex == self.selectedIndex and selColor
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
				local sx, sy, sz = readvec(size)
				b.min.x, b.min.y, b.min.z = 0,0,0
				b.max.x, b.max.y, b.max.z = sx,sy,sz
				drawBox(app, b, color)
			else
				app:drawSolidLine3D(
					-.5*isx, 0, 0,
					 .5*isx, 0, 0,
					color, 1, app.paletteMenuTex)
				app:drawSolidLine3D(
					0, -.5*isy, 0,
					0,  .5*isy, 0,
					color, 1, app.paletteMenuTex)
				app:drawSolidLine3D(
					0, 0, -.5*isz,
					0, 0,  .5*isz,
					color, 1, app.paletteMenuTex)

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

		self.orbit:endDraw()
		app:drawMenuText(#self.objectList.." objects", 4, 16)


		app:drawMenuText(tostring(self.mousePos), 0, 24)
		app:drawMenuText(tostring(self.mouseDir), 0, 32)
		app:drawMenuText(tostring(self.mouseCoeff), 0, 40)
	end

	if not self:newUI_update()
	and self.objectList
	then
		self.orbit:handleKeys(self)
	end
end

return EditLevel
