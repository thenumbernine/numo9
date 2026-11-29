local ffi = require 'ffi'
local assert = require 'ext.assert'
local table = require 'ext.table'
local math = require 'ext.math'
local timer = require 'ext.timer'
local vector = require 'stl.vector-lua'
local vec3d = require 'vec-ffi.vec3d'
local box3d = require 'vec-ffi.box3d'
local quatd = require 'vec-ffi.quatd'
local Image = require 'image'
local gl = require 'gl'

local clip = require 'numo9.clipboard'
local Undo = require 'numo9.ui.undo'
local Orbit = require 'numo9.ui.orbit'
local TileSelect = require 'numo9.ui.tilesel'

local UIWidget = require 'numo9.ui.widget'
local UIBlobSelect = require 'numo9.ui.blobselect'
local UIButton = require 'numo9.ui.button'
local UISpinner = require 'numo9.ui.spinner'
local UITextField = require 'numo9.ui.textfield'
local UICheckbox = require 'numo9.ui.checkbox'
local UIRadio = require 'numo9.ui.radio'

local numo9_rom = require 'numo9.rom'
local spriteSize = numo9_rom.spriteSize
local voxelmapSizeType = numo9_rom.voxelmapSizeType
local voxelMapEmptyValue = numo9_rom.voxelMapEmptyValue
local matArrType = numo9_rom.matArrType
local Voxel = numo9_rom.Voxel

local numo9_blobs = require 'numo9.blobs'
local blobClassForName = numo9_blobs.blobClassForName
local BlobVoxelMap = assert.index(blobClassForName, 'voxelmap')


local uint8_t = ffi.typeof'uint8_t'
local uint32_t = ffi.typeof'uint32_t'
local uint32_t_p = ffi.typeof'uint32_t*'


-- 1- based but key matches typical sideIndex which is 0-based
local dirsForSide = table{
	vec3d(1,0,0),
	vec3d(-1,0,0),
	vec3d(0,1,0),
	vec3d(0,-1,0),
	vec3d(0,0,1),
	vec3d(0,0,-1),
}

local EditVoxelMap = require 'numo9.ui':subclass()

function EditVoxelMap:init(args)
	EditVoxelMap.super.init(self, args)

	self.undo = Undo{
		get = function()
			return {
				data = self.app.blobs.voxelmap[self.voxelmapBlobIndex+1]:toBinStr(),
			}
		end,
		changed = function(entry)
			return entry.data ~= self.app.blobs.voxelmap[self.voxelmapBlobIndex+1]:toBinStr()
		end,
	}

	self.tileSel = TileSelect{
		edit = self,
		getMeshIndex = function(tilesel)
			return tilesel.edit.voxCurSel.mesh3DIndex
		end,
		onSetTile = function(tilesel)
			local edit = tilesel.edit
			-- update the voxCurSel tile XY
			edit.voxCurSel.tileXOffset = edit.tileSel.pos.x
			edit.voxCurSel.tileYOffset = edit.tileSel.pos.y
			edit:updateVoxCurSel()
		end,
	}

	self:newUI_setup()
	self:newUI_addEditTabs()

	local x, y = 48, 0

	self.voxelmapBlobSelect = UIBlobSelect{
		owner = self,
		pos = {x, y},
		width = 18,		-- forwarded to its textfield
		blobName = 'voxelmap',
		valueTable = self,
		valueKey = 'voxelmapBlobIndex',
		setValue = function(value)
			self.undo:clear()
		end,
	}
	self:addChild(self.voxelmapBlobSelect)
	x = x + 19

	self.sheetBlobSelect = UIBlobSelect{
		owner = self,
		pos = {x, y},
		width = 18,		-- forwarded to its textfield
		blobName = 'sheet',
		valueTable = self,
		valueKey = 'sheetBlobIndex',
		setValue = function(value)
			self.undo:clear()
		end,
	}
	self:addChild(self.sheetBlobSelect)
	x = x + 19

	self.paletteBlobSelect = UIBlobSelect{
		owner = self,
		pos = {x, y},
		width = 18,		-- forwarded to its textfield
		blobName = 'palette',
		valueTable = self,
		valueKey = 'paletteBlobIndex',
		setValue = function(value)
			self.undo:clear()
		end,
	}
	self:addChild(self.paletteBlobSelect)
	x = x + 19

	-- it's a checkbox but I want the events to fire in order...
	-- TODO text input also for just the mesh portion? or handle it in the voxel index?
	self:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = 'M',
		tooltip = function() return 'mesh='..self.voxCurSel.mesh3DIndex end,
		isset = function() return self.meshPickOpen end,
		events = {
			click = function()
				self.meshPickOpen = not self.meshPickOpen

				-- show orientation in mesh pick as you would in view
				-- allow rotations in mesh pick, but dont let rotations affect view
				self.meshPickOrbit.angle:set(self.orbit.angle:unpack())
			end,
		},
	})
	x = x + 6

	self:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = 'O',
		isset = function() return self.orientationPickOpen end,
		tooltip = function() return 'orientation='..self.voxCurSel.orientation end,
		events = {
			click = function()
				self.orientationPickOpen = not self.orientationPickOpen

				-- show orientation in mesh pick as you would in view
				-- allow rotations in mesh pick, but dont let rotations affect view
				if not self.meshPickOpen then
					self.meshPickOrbit.angle:set(self.orbit.angle:unpack())
				end
			end,
		},
	})
	x = x + 6

	self:addChild(self.tileSel:makeButton{
		owner = self,
		pos = {x, y},
	})
	x = x + 6

	do	-- if voxelmap then ... should I hide/show with valid voxelmap blob or nah?
		--[[
		self:addChild(UISpinner{
			owner = self,
			pos = {x, y},
			tooltip = function()
				local voxelmap = self.app.blobs.voxelmap[self.voxelmapBlobIndex+1]
				if not voxelmap then return '(you need to create a voxelmap blob first...)' end
				local mapsize = vec3d(
						voxelmap:getWidth(),
						voxelmap:getHeight(),
						voxelmap:getDepth())
				return 'width='..mapsize.x
			end,
			setValue = function(dx)
				local voxelmap = self.app.blobs.voxelmap[self.voxelmapBlobIndex+1]
				if not voxelmap then return end
				local mapsize = vec3d(
						voxelmap:getWidth(),
						voxelmap:getHeight(),
						voxelmap:getDepth())
				self:resizeVoxelmap(
					math.max(1, mapsize.x + dx),
					mapsize.y,
					mapsize.z
				)
			end,
		})
		x = x + 11

		self:addChild(UISpinner{
			owner = self,
			pos = {x, y},
			tooltip = function()
				local voxelmap = self.app.blobs.voxelmap[self.voxelmapBlobIndex+1]
				if not voxelmap then return '(you need to create a voxelmap blob first...)' end
				local mapsize = vec3d(
						voxelmap:getWidth(),
						voxelmap:getHeight(),
						voxelmap:getDepth())
				return 'height='..mapsize.y
			end,
			setValue = function(dx)
				local voxelmap = self.app.blobs.voxelmap[self.voxelmapBlobIndex+1]
				if not voxelmap then return end
				local mapsize = vec3d(
						voxelmap:getWidth(),
						voxelmap:getHeight(),
						voxelmap:getDepth())
				self:resizeVoxelmap(
					mapsize.x,
					math.max(1, mapsize.y + dx),
					mapsize.z
				)
			end,
		})
		x = x + 11

		self:addChild(UISpinner{
			owner = self,
			pos = {x, y},
			tooltip = function()
				local voxelmap = self.app.blobs.voxelmap[self.voxelmapBlobIndex+1]
				if not voxelmap then return '(you need to create a voxelmap blob first...)' end
				local mapsize = vec3d(
						voxelmap:getWidth(),
						voxelmap:getHeight(),
						voxelmap:getDepth())
				return 'depth='..mapsize.z
			end,
			setValue = function(dx)
				local voxelmap = self.app.blobs.voxelmap[self.voxelmapBlobIndex+1]
				if not voxelmap then return end
				local mapsize = vec3d(
						voxelmap:getWidth(),
						voxelmap:getHeight(),
						voxelmap:getDepth())
				self:resizeVoxelmap(
					mapsize.x,
					mapsize.y,
					math.max(1, mapsize.z + dx)
				)
			end,
		})
		x = x + 11
		--]]
		-- [[
		self.resizePopup = UIWidget{
			owner = self,
			pos = {64,64},	-- TODO center
			size = {100,40},
			zIndex = -10,
			-- TODO size autogen from children...
			events = {
				click = function(target, e)
					e:preventDefault()
				end,
			},
		}
		self.resizePopup.visibility = 'hidden'
		self:addChild(self.resizePopup)
		do
			local UILabel = require 'numo9.ui.label'
			local padding = 4
			for row,name in ipairs{
				'width',
				'height',
				'depth',
			} do
				local y = padding + (row-1) * 8
				local x = padding
				self.resizePopup:addChild(UILabel{
					owner = self,
					pos = {x,y},
					text = name..':',
				})
				x=x+6*7
				local sizeText, spinner, ofsText
				spinner = UISpinner{
					owner = self,
					pos = {x,y},
					setValue = function(dx)
						local x = tonumber(sizeText.value) or 0
						x = math.max(1, x + dx)
						sizeText.value = tostring(x)
					end,
				}
				self.resizePopup:addChild(spinner)
				self.resizePopup[name..'Spinner'] = spinner
				x=x+13
				sizeText = UITextField{
					owner = self,
					pos = {x,y},
					width = 12,
				}
				self.resizePopup:addChild(sizeText)
				self.resizePopup[name..'Text'] = sizeText
				x=x+20

				ofsText = UITextField{
					owner = self,
					pos = {x,y},
					width = 12,
				}
				self.resizePopup:addChild(ofsText)
				self.resizePopup[name..'OfsText'] = ofsText
				x=x+20
			end
			self.resizePopup:addChild(UIButton{
				owner = self,
				pos = {10, 4*8},
				text = 'ok',
				events = {
					click = function(target, e)
						e:stopPropagation()	-- don't fall thru to click on the screen

						self.resizePopup.visibility = 'hidden'
						--
						local voxelmap = self.app.blobs.voxelmap[self.voxelmapBlobIndex+1]
						assert(voxelmap, "wait how did you open this with no voxelmap selected?")
						self:resizeVoxelmap(
							math.max(1, tonumber(self.resizePopup.widthText.value) or 0),
							math.max(1, tonumber(self.resizePopup.heightText.value) or 0),
							math.max(1, tonumber(self.resizePopup.depthText.value) or 0),
							tonumber(self.resizePopup.widthOfsText.value) or 0,
							tonumber(self.resizePopup.heightOfsText.value) or 0,
							tonumber(self.resizePopup.depthOfsText.value) or 0
						)
					end,
				},
			})
			self.resizePopup:addChild(UIButton{
				owner = self,
				pos = {30, 4*8},
				text = 'cancel',
				events = {
					click = function()
						self.resizePopup.visibility = 'hidden'
					end,
				},
			})
		end

		self:addChild(UIButton{
			owner = self,
			pos = {x, y},
			text = 'R',
			tooltip = 'resize...',
			events = {
				click = function()
					local voxelmap = self.app.blobs.voxelmap[self.voxelmapBlobIndex+1]
					if not voxelmap then return end
					self.resizePopup.widthText.value = tostring(voxelmap:getWidth())
					self.resizePopup.heightText.value = tostring(voxelmap:getHeight())
					self.resizePopup.depthText.value = tostring(voxelmap:getDepth())
					self.resizePopup.widthOfsText.value = '0'
					self.resizePopup.heightOfsText.value = '0'
					self.resizePopup.depthOfsText.value = '0'
					self.resizePopup.visibility = 'visible'
				end,
			},
		})
		x = x + 6
		--]]

		self.voxCurSelTextField = UITextField{
			owner = self,
			pos = {189, 0},
			width = 40,
			--value = ('%08X'):format(self.voxCurSel.intval),
			events = {
				focus = function(target, e)
					target.value = ('%08X'):format(self.voxCurSel.intval)
				end,
				change = function(target, e)
					local result = target.value
					result = tonumber(result, 16)
					if result then
						self.voxCurSel.intval = result
						self:updateVoxCurSel()
						self.tileSel.pos.x = self.voxCurSel.tileXOffset
						self.tileSel.pos.y = self.voxCurSel.tileYOffset
					end
				end,
			},
		}
		self:addChild(self.voxCurSelTextField)
	end

	self:addChild(UICheckbox{
		owner = self,
		pos = {x, y},
		text = 'W',
		tooltip = 'wireframe',
		valueTable = self,
		valueKey = 'wireframe',
	})
	x = x + 6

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
	x = x + 6

	self:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = 'L',
		tooltip = function() return 'light='..tostring(self.menuUseLighting) end,
		events = {
			click = function()
				self.menuUseLighting = not self.menuUseLighting
			end,
		},
	})
	x = x + 6

	self:addChild(UIButton{
		owner = self,
		pos = {x, y},
		text = 'C',
		tooltip = function() return 'cull='..tostring(self.menuUseCullFace) end,
		events = {
			click = function()
				self.menuUseCullFace = (self.menuUseCullFace + 1) % 3
			end,
		},
	})
	x = x + 6

	do --if voxelmap then
		local x = 0
		local y = 8

		-- tools ... maybe I should put these somewhere else
		self:addChild(UIRadio{
			owner = self,
			pos = {x, y},
			options = {
				-- minecraft-place-block style.
				-- single-click to plop voxels off of the surface.
				'draw',

				-- plop voxels perpendicular to the click plane.
				-- lets you click-and-drag, but since penSize is only orthogonal,
				--  it doesnt immedaitely stack voxels to the view position.
				'orthodraw',

				-- only changes non-empty voxels on-surface
				-- click-and-drag
				-- penSize = paint region.
				'paint',

				-- rectangle, left click = fill, right click = erase.
				'rect',

				-- 3D floodfill.
				'fill',

				-- 2D floodfill.
				'surfacefill',

				-- cut/copy/paste
				'select',
			},
			getSelected = function()
				return self.drawMode
			end,
			setSelected = function(result)
				self.drawMode = result
			end,
		})
		x = x + 6*7

		self:addChild(UISpinner{
			owner = self,
			pos = {x, y},
			tooltip = function()
				return 'pensize='..self.penSize
			end,
			setValue = function(dx)
				self.penSize = math.max(1, self.penSize + dx)
			end,
		})
		x = x + 11 + 3

		-- rotate orientation? or selection? orientation for now ...
		for axis=0,2 do
			for pm=-1,1,2 do
				self:addChild(UIButton{
					owner = self,
					pos = {x, y},
					text = assert.index({[-1]='<', [1]='>'}, pm),
					tooltip = 'rotate '
						..string.char(('x'):byte()+axis)
						..assert.index({[-1]='-', [1]='+'}, pm),
					events = {
						click = function()
							self.voxCurSel.orientation = BlobVoxelMap.orientationRotations[self.voxCurSel.orientation+1][axis+1][pm & 3]
						end,
					},
				})
				x = x + 6
			end
		end
		for axis=0,2 do
			self:addChild(UIButton{
				owner = self,
				pos = {x, y},
				text = string.char(('x'):byte()+axis),
				tooltip = 'scale '..string.char(('x'):byte()+axis),
				events = {
					click = function()
						self.voxCurSel.orientation = BlobVoxelMap.orientationRotations[self.voxCurSel.orientation+1][axis+4][1]
					end,
				},
			})
			x = x + 6
		end
	end

	require 'numo9.ui.addgetset'(self, {
		voxelmapBlobIndex = {
			set = function(private, self, k, v)
				private[k] = v
				self.voxelmapBlobSelect.textfield.value = tostring(v)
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
		voxCurSel = {
			set = function(private, self, k, v)
				private[k] = v
				self:updateVoxCurSel()
			end,
		},
	})

	self:onCartLoad()
end

-- call this if voxCurSel or its values change
function EditVoxelMap:updateVoxCurSel()
	self.voxCurSelTextField.value = ('%08X'):format(self.voxCurSel.intval)
end

function EditVoxelMap:onCartLoad()
	self.menuUseLighting = false
	self.menuUseCullFace = 0	-- 0 = no, 1 = back, 2 = front
	self.voxelmapBlobIndex = 0
	self.sheetBlobIndex = 0
	self.paletteBlobIndex = 0

	self.moveSpeed = .3

	self.drawMode = 'draw'
	self.rectDown = nil
	self.rectUp = nil
	self.wireframe = false
	self.penSize = 1

	self.voxCurSel = Voxel()
	self.voxCurSel.intval = 2
	self:updateVoxCurSel()

	self.mousePickLastClickTime = timer.getTime()

	self.meshPickOpen = false
	self.orientationPickOpen = false
	self.meshPickOrbit = Orbit(self.app)
	self.meshPickVoxel= Voxel()

	self.orbit = Orbit(self.app)
	-- TODO init to max size of whatever blob is first loaded?
	-- and refresh on blob change?
	self.orbit.pos.z = 5

	self.undo:clear()
end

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
	-- same as in mesh3d and voxelmap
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
function EditVoxelMap:drawBox(box, color)
	local app = self.app
	local thickness = math.max(1, app.width / 256)
	local epsilon = 1/32
	for i=0,7 do
		for b=0,2 do
			local j = i ~ (1 << b)
			if j > i then
				-- why did I say bit set = min?
				-- looks like mesh lib uses :corner so dont change it
				local ax, ay, az = box:corner(i):unpack()
				if i & 1 == 0 then ax = ax + epsilon else ax = ax - epsilon end
				if i & 2 == 0 then ay = ay + epsilon else ay = ay - epsilon end
				if i & 4 == 0 then az = az + epsilon else az = az - epsilon end
				local bx, by, bz = box:corner(j):unpack()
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

function EditVoxelMap:update()
	local app = self.app

	self:newUI_realignChildren()

	local orbit = self.orbit

	-- this is going to draw the menu
	local handled = EditVoxelMap.super.update(self)

	app:matMenuReset()
	self:guiSetClipRect(-1000, 16, 3000, 240)

	local mouseX, mouseY = app:invTransform(app.ram.mousePos:unpack())

	local shift = app:key'lshift' or app:key'rshift'

	local voxelmap = app.blobs.voxelmap[self.voxelmapBlobIndex+1]
	local mapsize = voxelmap
		and vec3d(
			voxelmap:getWidth(),
			voxelmap:getHeight(),
			voxelmap:getDepth())
	local mapbox = mapsize and box3d(vec3d(0,0,0), mapsize)
	local mapboxIE = mapsize and box3d(vec3d(0,0,0), mapsize-1)	-- mapbox, [incl,excl), for integer testing

	if self.tileSel:doPopup() then
		-- handled in doPopup()
	elseif self.meshPickOpen
	or self.orientationPickOpen
	then
		-- use menu coords which are odd and determined by matMenuReset
		-- height is 256, width is aspect ratio proportional
		-- TODO is it this or size / min(something)?
		local ar = app.width / app.height
		local menuCoordH = 256
		local menuCoordW = math.floor(menuCoordH * ar)

		local winW = menuCoordW - 4 * spriteSize.x
		local winH = menuCoordH - 4 * spriteSize.y

		local winX = 2 * spriteSize.x - (menuCoordW - 256) * .5
		local winY = 2 * spriteSize.y

		handled = self.meshPickOrbit:handleInput() or handled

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

		app:clearScreen(nil, nil, true)
		gl.glEnable(gl.GL_DEPTH_TEST)

		--[[
		local meshPreviewW = 64
		local meshPreviewH = 64
		--]]
		--[[
		local meshPreviewW = 256
		local meshPreviewH = 256
		--]]

		-- meh I'll just use the viewport
		--[[
		local maxcols = 10
		local maxrows = math.floor(maxcols / ar)
		local meshPreviewH = math.floor(256 / maxrows)
		local meshPreviewW = meshPreviewH
		--]]
		-- [[
		local maxrows = 6
		local maxcols = math.floor(maxrows * winW / winH)
		local meshPreviewW = math.ceil(winW / maxcols)
		local meshPreviewH = meshPreviewW
		--]]
		for row=0,maxrows-1 do
			for col=0,maxcols-1 do

				self.meshPickVoxel.intval = self.voxCurSel.intval

				local issel
				local index = col + maxcols * row
				local indexOOB = false	-- cuz i can't test orientation oob cuz it is only 6 bits and it wraps....
				if self.orientationPickOpen then
					issel = self.meshPickVoxel.orientation == index
					self.meshPickVoxel.orientation = index
					indexOOB = index >= 64
				else	-- meshPickOpen
					issel = self.meshPickVoxel.mesh3DIndex == index
					self.meshPickVoxel.mesh3DIndex = index
					indexOOB = self.meshPickVoxel.mesh3DIndex >= #app.blobs.mesh3d
				end


				if not indexOOB then
					app:triBuf_flush()

					app:setClipRect(-1000, -1000, 3000, 3000)
					--self:guiSetClipRect(-1000, -1000, 3000, 3000)

					gl.glViewport(
						-- winX but without the left offset
						app.width * ((2 * spriteSize.x + col * meshPreviewW) / menuCoordW),
						-- winH
						app.height * (1 - (2 * spriteSize.y + (row+1) * meshPreviewH) / menuCoordH),
						app.width * meshPreviewW / menuCoordW,
						app.height * meshPreviewH / menuCoordH)


			--		self:guiSetClipRect(winX, winY, meshPreviewW, meshPreviewH) --winW, winH)

					-- now draw 3D views of models here
					app:matident(0)
					app:matident(1)
					app:matident(2)	-- 2 = projection

					-- how to do pick matrix / how to offset frustum in screenspace....

			--[[
					app:mattrans(
						-- win coords without left offset
						(1 - 2 * spriteSize.x) / meshPreviewW,
						(1 - 2 * spriteSize.y) / meshPreviewH,
						0,
						2)	-- 2 = projection
			--]]
			--[[
					app:matscale(
						1 / meshPreviewW,
						1 / meshPreviewH,
						1,
						2)	-- 2 = projectoin
			--]]
					if issel then
						local epsilon = 1e-2
						app:drawBorderRect(-1 + epsilon, -1 + epsilon, 2 - 2 * epsilon, 2 -2 * epsilon, 10, nil, app.paletteMenuTex)
					end

					--[[
					local zn, zf = .1, 1000
					app:matfrustum(
						-zn, zn,
						-zn, zn,
						zn, zf)
					--]]
					-- [[
					app:matortho(-1, 1, -1, 1, -100, 100)
					--]]

					app:mattrans(0, 0, -1, 1)	-- 1 = view transform

					-- TODO why does my quat lib use degrees? smh
					local x,y,z,th = self.meshPickOrbit.angle:toAngleAxis():unpack()
					app:matrot(-math.rad(th), x, y, z, 1)	-- 1 = view transform

					app:mattrans(-.5, -.5, -.5)	-- undo app:drawVoxel recentering to [0,1]^3

					-- and try to draw our object
					local pushPalBlobIndex = app.ram.paletteBlobIndex
					app.ram.paletteBlobIndex = self.paletteBlobIndex

					app:drawVoxel(
						self.meshPickVoxel.intval,
						self.sheetBlobIndex
					)
					app.ram.paletteBlobIndex = pushPalBlobIndex

					if mouseX >= winX + col * meshPreviewW
					and mouseX < winX + (col+1) * meshPreviewW
					and mouseY >= winY + row * meshPreviewH
					and mouseY < winY + (row+1) * meshPreviewH
					then

						if not self.tooltip then
							self:setTooltip(tostring(index), mouseX-8, mouseY-8, 0xfc, 0)
						end

						if not handled then

							-- TODO I'm getting double-clicks always
							-- is it because keyp doesn't get refreshed as often as menu updates do?
							local doubleClick
							if app:keyp'mouse_left' then
								local thisTime = timer.getTime()
								local doubleClickThreshold = 1	-- seconds
								if thisTime - self.mousePickLastClickTime < doubleClickThreshold then
									doubleClick = true
								end
								self.mousePickLastClickTime = thisTime
							end

							--if doubleClick then-- TODO fix double click
							if app:keyp'mouse_right' then
								self.meshPickOpen = false
								self.orientationPickOpen = false

								app.editMode = 'mesh3d'
								app:setMenu(app.editMesh3D)
								-- why this doens't work? proly cuz before i had this outside the mouse region test block....
								--app.editMesh3D.mesh3DBlobIndex = self.meshPickVoxel.mesh3DIndex
								app.editMesh3D.mesh3DBlobIndex = self.voxCurSel.mesh3DIndex
								handled = true
								return
							end

							-- on release so we dont mess with paint mode
							if app:keyr'mouse_left' then
								self.voxCurSel.intval = self.meshPickVoxel.intval
								self:updateVoxCurSel()
								if self.orientationPickOpen then
									self.orientationPickOpen = false	-- close orientation on click
								else
									self.meshPickOpen = false	-- close mesh-pick on click too?  or?
								end

								handled = true
							end
						end
					end
				end
			end
		end

		app:triBuf_flush()
		gl.glViewport(0, 0, app.width, app.height)
		gl.glDisable(gl.GL_DEPTH_TEST)

		app:matMenuReset()
		self:guiSetClipRect(-1000, 16, 3000, 240)

	elseif voxelmap then

		-- init lighting before beginDraw() so that we get the clear depth call that will clear the lighting as well
		local pushHD2DFlags = app.ram.HD2DFlags
		app.ram.HD2DFlags = self.menuUseLighting and 0xff or 0
		if app.ram.HD2DFlags ~= pushHD2DFlags then
			app:onHD2DFlagsChange()
		end

		local pushCullFace = app.ram.cullFace
		app.ram.cullFace = self.menuUseCullFace
		if app.ram.cullFace ~= pushCullFace then
			app:onCullFaceChange()
		end


		handled = orbit:beginDraw() or handled


		-- view or not view?
		-- as a view mat means that the lighting covers it all
		app:mattrans(-.5*mapsize.x, -.5*mapsize.y, -.5*mapsize.z, 1)


		-- TODO push and pop lighting vars?

		-- also clear this to force the next view to be the one that the lighting uses
		-- which is the editor's orbit view
		--- And do it here *AFTER* oribt:beginDraw and not *BEFORE*
		-- because orbit does a pre pass for the XYZ widget which is an ortho display,
		-- and if you set this before ortho:beginDraw then that'll get caputred by the lighting instead of the scene's view mat
		--self.haveCapturedDrawMatsForLightingThisFrame = false
		-- nope that doesnt even work
		-- meh just force it here.
		app.haveCapturedDrawMatsForLightingThisFrame = true
		ffi.copy(app.drawViewMatForLighting.ptr, app.ram.viewMat, ffi.sizeof(matArrType))
		ffi.copy(app.drawProjMatForLighting.ptr, app.ram.projMat, ffi.sizeof(matArrType))

		-- force capture draw view and proj for lighting
		-- (same as just ffi.copy?)
		app:triBuf_prepAddTri(
			app.lastPaletteTex,
			app.lastSheetTex,
			app.lastTilemapTex,
			app.lastAnimSheetTex)


		self:drawBox(mapbox, 0x31)

		-- set the current selected palette via RAM registry to self.paletteBlobIndex
		local pushPalBlobIndex = app.ram.paletteBlobIndex
		app.ram.paletteBlobIndex = self.paletteBlobIndex
		app:drawVoxelMap(
			self.voxelmapBlobIndex,
			self.sheetBlobIndex
		)
		app.ram.paletteBlobIndex = pushPalBlobIndex

		-- TODO this goes way too slow
		if self.wireframe then
			local v = voxelmap:getVoxelDataRAMPtr()
			for k=0,mapsize.z-1 do
				for j=0,mapsize.y-1 do
					for i=0,mapsize.x-1 do
						if v.intval ~= voxelMapEmptyValue then
							self:drawBox(box3d(vec3d(i,j,k), vec3d(i,j,k)+1), 0xa)
						end
						v = v + 1
					end
				end
			end
		end

		if not handled
		and mouseY >= 16
		then
			-- mouse line, intersect only with far bounding planes of the voxelmap
			-- or intersect with march through the voxelmap
			-- how to get mouse line?
			-- transform mouse coords by view matrix
			local mousePos = orbit.pos + mapsize * .5
			-- assume fov is 90°
			local mouseDir =
				- orbit.angle:zAxis()
				+ orbit.angle:xAxis() * (mouseX - 128) / 128
				- orbit.angle:yAxis() * (mouseY - 128) / 128

			-- step along dir a small bit so all ray origins aren't in the same spot (which gets us into a bad place when deciding which way to go when raytracing)
			mousePos = mousePos + .1 * mouseDir

			local sideIndex
			-- or alternatively use the inverse of the modelview matrix... but meh ...
			if not mapbox:contains(mousePos) then
				-- now line intersect with the camera-facing planes of the bbox

				local d
				d, sideIndex = lineBoxDist(
					mapbox,
					mousePos,
					mouseDir
				)
				-- [[
				if sideIndex then
					-- because it's not inside the cube, flip the sideIndex +-
					-- ... or should I do this within lineBoxDist when 'inside' is false?
					sideIndex = 1 ~ sideIndex
				end
				--]]

				mousePos = mousePos + mouseDir * (d + 1e-5)
				-- this could still be OOB if the user isn't mouse'd over the box ...
			end
			if mapbox:contains(mousePos) then
				local npti = mousePos:map(math.floor)
				local pti = npti:clone()
				-- then march through the voxelmap
				while true do
					local vaddr = voxelmap:getVoxelAddr(npti:unpack())
					if vaddr and app:peekl(vaddr) ~= voxelMapEmptyValue then
						break
					end

					pti = npti

					-- intersect with cube [pti, pti+1]
					local d
					d, sideIndex = lineBoxDist(
						box3d(pti, pti+1),
						mousePos,
						mouseDir,
						true	-- true = inside the cube intersecting with outside
					)
					mousePos = mousePos + mouseDir * (d + 1e-5)
					npti = mousePos:map(math.floor)
					-- stop at the last empty voxel
					-- if we're oob then we're done with 'pti' as our final point inside the box
					if not mapboxIE:contains(npti) then
						npti = pti:clone()
						break
					end
				end

				-- show selection
				self:drawBox(box3d(npti, npti+1), 0x1b)

				if not handled then
					-- only on click?
					-- or how about mousedown as well?
					-- but only when the voxel changes?
					-- tough to make it not just keep stacking towards the view ...

					local function drawVoxelBrush(vox, cx, cy, cz)
						local b = self.penSize-1
						for z=math.max(cz-b,0),math.min(cz+b,mapsize.z-1) do
							for y=math.max(cy-b,0),math.min(cy+b,mapsize.y-1) do
								for x=math.max(cx-b,0),math.min(cx+b,mapsize.x-1) do
									local addr = voxelmap:getVoxelAddr(x,y,z)
									if addr then
										-- timer based so it shouldnt push multiple per drawVoxelBrush(), right?
										self.undo:pushContinuous()
										-- TODO make this a callback for optional autotiling
										self:edit_pokel(addr, vox)
									end
								end
							end
						end
					end

					-- draw = place blocks per click
					if self.drawMode == 'draw' then
						if shift then
							if app:key'mouse_left' then
								self:dropper(voxelmap, npti:unpack())
							end
						else
							-- right click to destroy single tile
							if app:keyp'mouse_right' then
								drawVoxelBrush(voxelMapEmptyValue, npti:unpack())
							end

							if app:keyp'mouse_left' then
								drawVoxelBrush(self.voxCurSel.intval, pti:unpack())
							end
						end

					-- like paint but changes empty voxels as well, and only does penSize extents perpendicular to click side.
					elseif self.drawMode == 'orthodraw' then

						if shift then
							if app:key'mouse_left' then
								self:dropper(voxelmap, npti:unpack())
							end
						else
							-- right click to destroy single tile ... ? or not?
							if app:keyp'mouse_right' then
								drawVoxelBrush(voxelMapEmptyValue, npti:unpack())
							end

							-- left press = paint on tile
							-- like paint but also does non-empty
							-- but only goes over extent in dir orthogonal to click face.
							if app:key'mouse_left' then
								local axis = sideIndex >> 1
								local cx, cy, cz = npti:unpack()
								local b = self.penSize - 1
								local bx = axis == 0 and 0 or b
								local by = axis == 1 and 0 or b
								local bz = axis == 2 and 0 or b
								for z=math.max(cz-bz,0),math.min(cz+bz,mapsize.z-1) do
									for y=math.max(cy-by,0),math.min(cy+by,mapsize.y-1) do
										for x=math.max(cx-bx,0),math.min(cx+bx,mapsize.x-1) do
											local addr = voxelmap:getVoxelAddr(x,y,z)
											if addr then
												-- timer based so it shouldnt push multiple per drawVoxelBrush(), right?
												self.undo:pushContinuous()
												-- TODO make this a callback for optional autotiling
												self:edit_pokel(addr, self.voxCurSel.intval)
											end
										end
									end
								end
							end
						end

					-- paint = draw on surface per mousedown
					elseif self.drawMode == 'paint' then
						if shift then
							if app:key'mouse_left' then
								self:dropper(voxelmap, npti:unpack())
							end
						else
							-- right click to destroy single tile ... ? or not?
							if app:keyp'mouse_right' then
								drawVoxelBrush(voxelMapEmptyValue, npti:unpack())
							end

							-- left press = paint on tile, but only if its present
							-- for penSize==1 this is just writing 'npti' .. except at borders where 'npti' isnt within a solid.
							-- but for any bigger I should verify tile is not empty before painting
							if app:key'mouse_left' then
								local cx, cy, cz = npti:unpack()
								local b = self.penSize-1
								for z=math.max(cz-b,0),math.min(cz+b,mapsize.z-1) do
									for y=math.max(cy-b,0),math.min(cy+b,mapsize.y-1) do
										for x=math.max(cx-b,0),math.min(cx+b,mapsize.x-1) do
											local addr = voxelmap:getVoxelAddr(x,y,z)
											if addr
											and app:peekl(addr) ~= voxelMapEmptyValue
											then
												-- timer based so it shouldnt push multiple per drawVoxelBrush(), right?
												self.undo:pushContinuous()
												-- TODO make this a callback for optional autotiling
												self:edit_pokel(addr, self.voxCurSel.intval)
											end
										end
									end
								end
							end
						end
					elseif self.drawMode == 'rect' then

						if shift then
							if app:key'mouse_left' then
								self:dropper(voxelmap, npti:unpack())
							end
						else
							-- right click to destroy rectangular region
							-- don't push left and right at the same time ....
							if app:keyp'mouse_right' then
								-- use npti to dig one tile into the voxel
								self.rectDown = npti:clone()
								self.rectUp = npti:clone()
							elseif app:keyr'mouse_right' then
								self.undo:push()
								if self.rectDown then
									for k=math.min(self.rectDown.z,pti.z),math.max(self.rectDown.z,pti.z) do
										for j=math.min(self.rectDown.y,pti.y),math.max(self.rectDown.y,pti.y) do
											for i=math.min(self.rectDown.x,pti.x),math.max(self.rectDown.x,pti.x) do
												local addr = voxelmap:getVoxelAddr(i,j,k)
												if addr then	 -- TODO clamp bounds
													self:edit_pokel(addr, voxelMapEmptyValue)
												end
											end
										end
									end
								end
								self.rectDown = nil
								self.rectUp = nil
							elseif app:key'mouse_right' then
								self.rectUp = pti:clone()
							end

							if app:keyp'mouse_left' then
								-- use pti to build on the surface
								self.rectDown = pti:clone()
								self.rectUp = pti:clone()
							elseif app:keyr'mouse_left' then
								self.undo:push()
								if self.rectDown then
									for k=math.min(self.rectDown.z,pti.z),math.max(self.rectDown.z,pti.z) do
										for j=math.min(self.rectDown.y,pti.y),math.max(self.rectDown.y,pti.y) do
											for i=math.min(self.rectDown.x,pti.x),math.max(self.rectDown.x,pti.x) do
												local addr = voxelmap:getVoxelAddr(i,j,k)
												if addr then	 -- TODO clamp bounds
													self:edit_pokel(addr, self.voxCurSel.intval)
												end
											end
										end
									end
								end
								self.rectDown = nil
								self.rectUp = nil
							elseif app:key'mouse_left' then
								self.rectUp = pti:clone()
							end
						end
					elseif self.drawMode == 'select' then

						-- show where paste would go if we have copied ... ?
						-- only in select mode
						-- TODO instead of saving 'lastCopySize' upon copy/cut
						--  ... do a SDL on-copy event handler.
						if self.lastCopySize then
							local halfSize = (.5 * self.lastCopySize):map(math.floor)
							self:drawBox(
								box3d(
									npti - halfSize,
									npti - halfSize + self.lastCopySize
								),
								0x1d)
						end


						-- right-click to paste on surface at pti / outside
						if app:keyp'mouse_right' then
							self:pasteAtCenter(voxelmap, pti, sideIndex)
						end

						-- npti / inside is intuitive for selection
						-- but for pasting it is more intuitive to use pti / outside
						if app:keyp'mouse_left' then
							self.rectDown = npti:clone()
							self.rectUp = npti:clone()
						elseif app:keyr'mouse_left' then
						elseif app:key'mouse_left' then
							if shift then
								-- hold shift while moving to only grow rect area
								local min = vec3d(
									math.min(self.rectUp.x, self.rectDown.x, npti.x),
									math.min(self.rectUp.y, self.rectDown.y, npti.y),
									math.min(self.rectUp.z, self.rectDown.z, npti.z))
								local max = vec3d(
									math.max(self.rectUp.x, self.rectDown.x, npti.x),
									math.max(self.rectUp.y, self.rectDown.y, npti.y),
									math.max(self.rectUp.z, self.rectDown.z, npti.z))
								-- hmm todo when you release shift, which one should have down and which should have up ...
								-- TODO up should be closest to npti
								self.rectDown:set(min:unpack())
								self.rectUp:set(max:unpack())
							else
								self.rectUp = npti:clone()
							end
						end
					elseif self.drawMode == 'fill' then

						if shift then
							if app:key'mouse_left' then
								self:dropper(voxelmap, npti:unpack())
							end
						else
							-- right click to destroy single tile
							if app:keyp'mouse_right'
							and mapboxIE:contains(npti)
							then
								local addr = voxelmap:getVoxelAddr(npti:unpack())
								if addr then
									self.undo:pushContinuous()
									self:edit_pokel(addr, voxelMapEmptyValue)
								end
							end

							if app:keyp'mouse_left' then
								local addr = voxelmap:getVoxelAddr(npti:unpack())
								if addr then
									local srcColor = app:peekl(addr)
									if srcColor ~= voxelMapEmptyValue
									and srcColor ~= self.voxCurSel.intval
									then
										self.undo:push()

										local fillstack = table()

										self:edit_pokel(addr, self.voxCurSel.intval)

										fillstack:insert(npti:clone())
										while #fillstack > 0 do
											local pt = fillstack:remove()
											for _,dir in ipairs(dirsForSide) do
												local pt2 = pt + dir
												local addr = voxelmap:getVoxelAddr(pt2:unpack())
												if addr	-- addr won't exist if it's oob
												and app:peekl(addr) == srcColor
												then
													self:edit_pokel(addr, self.voxCurSel.intval)
													fillstack:insert(pt2)
												end
											end
										end
									end
								end
							end
						end
					elseif self.drawMode == 'surfacefill' then
						if shift then
							if app:key'mouse_left' then
								self:dropper(voxelmap, npti:unpack())
							end
						else
							-- right click to destroy single tile
							if app:keyp'mouse_right'
							and mapboxIE:contains(npti)
							then
								local addr = voxelmap:getVoxelAddr(npti:unpack())
								if addr then
									self.undo:pushContinuous()
									self:edit_pokel(addr, voxelMapEmptyValue)
								end
							end

							if app:keyp'mouse_left' then
								-- figure out what side of the cube we're on ...
								-- try to get the surface normal pointing back at the player, i.e. prev cube minus next cube pos
								-- needs to know what side you clicked on
								-- these dirs match sideIndex in mesh3d and voxelmap except that sideIndex is 0-based
								local dirs = table(dirsForSide)
								if sideIndex == 0 or sideIndex == 1 then
									dirs:remove(1)
									dirs:remove(1)
								elseif sideIndex == 2 or sideIndex == 3  then
									dirs:remove(3)
									dirs:remove(3)
								elseif sideIndex == 4 or sideIndex == 5 then
									dirs:remove(5)
									dirs:remove(5)
								end
								if #dirs ~= 4 then
									print("somehow removed too many dirs, must have a weird sideIndex: "..sideIndex)
								else
									local addr = voxelmap:getVoxelAddr(npti:unpack())
									if addr then
										local srcColor = app:peekl(addr)
										if srcColor ~= voxelMapEmptyValue
										and srcColor ~= self.voxCurSel.intval
										then
											self.undo:push()

											local fillstack = table()

											self:edit_pokel(addr, self.voxCurSel.intval)

											fillstack:insert(npti:clone())
											while #fillstack > 0 do
												local pt = fillstack:remove()
												for _,dir in ipairs(dirs) do
													local pt2 = pt + dir

													local nbhdAddr = voxelmap:getVoxelAddr((pt2 + dirsForSide[1+sideIndex]):unpack())
													if not nbhdAddr	-- oob means no addr means empty, so crawl along this surface
													or app:peekl(nbhdAddr) == voxelMapEmptyValue -- is really empty value
													then
														local addr = voxelmap:getVoxelAddr(pt2:unpack())
														if addr	-- addr won't exist if it's oob
														and app:peekl(addr) == srcColor
														then
															self:edit_pokel(addr, self.voxCurSel.intval)
															fillstack:insert(pt2)
														end
													end
												end
											end
										end
									end
								end
							end
						end
					end
				end

				if self.rectDown and self.rectUp then
					self:drawBox(box3d(
						vec3d(
							math.min(self.rectDown.x, self.rectUp.x),
							math.min(self.rectDown.y, self.rectUp.y),
							math.min(self.rectDown.z, self.rectUp.z)),
						vec3d(
							math.max(self.rectDown.x, self.rectUp.x)+1,
							math.max(self.rectDown.y, self.rectUp.y)+1,
							math.max(self.rectDown.z, self.rectUp.z)+1)
					), 0x1c)
				end

				if not self.tooltip then
					self:setTooltip(npti.x..','..npti.y..','..npti.z, mouseX-8, mouseY-8, 0xfc, 0)
				end
			end
		end


		if app.ram.cullFace ~= pushCullFace then
			app.ram.cullFace = pushCullFace
			app:onCullFaceChange()
		end
		if self.menuUseLighting then
			app:flushToFinalRGB(true)
			if app.ram.HD2DFlags ~= pushHD2DFlags then
				app.ram.HD2DFlags = pushHD2DFlags
				app:onHD2DFlagsChange()
			end
		end

		orbit:endDraw()

		-- TODO should this go here or in the caller:
		app:matMenuReset()

		local x, y = 0, 16
		app:drawMenuText(mapsize.x..'x'..mapsize.y..'x'..mapsize.z, x, y)
		y = y + 8
	end


	self:guiSetClipRect(0, 0, 256, 256)
	--self:guiSetClipRect(-1000, 0, 3000, 256)


	---------------- KEYBOARD ----------------

	if voxelmap then
		-- wasd should have been esdf ...
		-- home row!
		if app:key'w' then
			orbit.pos = orbit.pos - orbit.angle:zAxis() * self.moveSpeed
			orbit.orbit = orbit.orbit - orbit.angle:zAxis() * self.moveSpeed
		end
		if app:key's' then
			orbit.pos = orbit.pos + orbit.angle:zAxis() * self.moveSpeed
			orbit.orbit = orbit.orbit + orbit.angle:zAxis() * self.moveSpeed
		end
		if app:key'a' then
			orbit.pos = orbit.pos - orbit.angle:xAxis() * self.moveSpeed
			orbit.orbit = orbit.orbit - orbit.angle:xAxis() * self.moveSpeed
		end
		if app:key'd' then
			orbit.pos = orbit.pos + orbit.angle:xAxis() * self.moveSpeed
			orbit.orbit = orbit.orbit + orbit.angle:xAxis() * self.moveSpeed
		end
		if app:key'q' then
			orbit.pos = orbit.pos + orbit.angle:yAxis() * self.moveSpeed
			orbit.orbit = orbit.orbit + orbit.angle:yAxis() * self.moveSpeed
		end
		if app:key'e' then
			orbit.pos = orbit.pos - orbit.angle:yAxis() * self.moveSpeed
			orbit.orbit = orbit.orbit - orbit.angle:yAxis() * self.moveSpeed
		end

		local turnSpeed = 3
		if app:key'i' then
			orbit.angle = orbit.angle * quatd():fromAngleAxis(1, 0, 0, turnSpeed)
			orbit.orbit = orbit.pos - orbit.angle:zAxis() * (orbit.pos - orbit.orbit):length()
		end
		if app:key'k' then
			orbit.angle = orbit.angle * quatd():fromAngleAxis(-1, 0, 0, turnSpeed)
			orbit.orbit = orbit.pos - orbit.angle:zAxis() * (orbit.pos - orbit.orbit):length()
		end
		if app:key'j' then
			orbit.angle = orbit.angle * quatd():fromAngleAxis(0, 1, 0, turnSpeed)
			orbit.orbit = orbit.pos - orbit.angle:zAxis() * (orbit.pos - orbit.orbit):length()
		end
		if app:key'l' then
			orbit.angle = orbit.angle * quatd():fromAngleAxis(0, -1, 0, turnSpeed)
			orbit.orbit = orbit.pos - orbit.angle:zAxis() * (orbit.pos - orbit.orbit):length()
		end
		if app:key'u' then
			orbit.angle = orbit.angle * quatd():fromAngleAxis(0, 0, 1, turnSpeed)
			orbit.orbit = orbit.pos - orbit.angle:zAxis() * (orbit.pos - orbit.orbit):length()
		end
		if app:key'o' then
			orbit.angle = orbit.angle * quatd():fromAngleAxis(0, 0, -1, turnSpeed)
			orbit.orbit = orbit.pos - orbit.angle:zAxis() * (orbit.pos - orbit.orbit):length()
		end

		for ch = 1,10 do
			if app:keyp( string.char(('0'):byte() + (ch % 10)) ) then
				self.moveSpeed = 10 ^ ((ch - 5) / 4)
			end
		end

		local uikey
		if ffi.os == 'OSX' then
			uikey = app:key'lgui' or app:key'rgui'
		else
			uikey = app:key'lctrl' or app:key'rctrl'
		end
		if uikey then
			if app:keyp'a' then
				-- select-all
				self.rectUp = vec3d(0,0,0)
				self.rectDown = vec3d(mapboxIE.max:unpack())
			elseif app:keyp'x'
			or app:keyp'c'
			then
				if self.rectDown and self.rectUp then
					local min = vec3d(
						math.min(self.rectUp.x, self.rectDown.x),
						math.min(self.rectUp.y, self.rectDown.y),
						math.min(self.rectUp.z, self.rectDown.z))
					local max = vec3d(
						math.max(self.rectUp.x, self.rectDown.x),
						math.max(self.rectUp.y, self.rectDown.y),
						math.max(self.rectUp.z, self.rectDown.z))
					local size = max - min + 1
					self.lastCopySize = size:clone()
					local o = vector(uint32_t)
					o:emplace_back()[0] = size.x
					o:emplace_back()[0] = size.y
					o:emplace_back()[0] = size.z
					for z=0,size.z-1 do
						for y=0,size.y-1 do
							for x=0,size.x-1 do
								local v = voxelmap:getVoxelBlobPtr(x + min.x, y + min.y, z + min.z)
								o:emplace_back()[0] = v and v.intval or voxelMapEmptyValue
							end
						end
					end
					-- now encode it in an image ...
					local w = math.ceil(math.sqrt(#o))
					local h = math.ceil(#o / w)
					local img = Image(w, h, 4, uint8_t)
					ffi.fill(img.buffer, img:getBufferSize())
					ffi.copy(img.buffer, o.v, #o * ffi.sizeof(uint32_t))
					clip.image(img)
					if app:keyp'x' then
						self.undo:push()
						for z=0,size.z-1 do
							for y=0,size.y-1 do
								for x=0,size.x-1 do
									local addr = voxelmap:getVoxelAddr(x + min.x, y + min.y, z + min.z)
									if addr then	 -- TODO clamp bounds
										self:edit_pokel(addr, voxelMapEmptyValue)
									end
								end
							end
						end
					end
				end
			elseif app:keyp'v' then
				self:pasteAtCenter(voxelmap, vec3d(
					(self.rectUp.x + self.rectDown.x) >> 1,
					(self.rectUp.y + self.rectDown.y) >> 1,
					(self.rectUp.z + self.rectDown.z) >> 1))
			elseif app:keyp'z' then
				self:popUndo(shift)
			end
		end
	end

	---------------- TOOLTIP ----------------

	self:guiSetClipRect(-1000, 0, 3000, 256)
	self:newUI_update()
end

function EditVoxelMap:dropper(voxelmap, x,y,z)
	local app = self.app
	local sx = voxelmap:getWidth()
	local sy = voxelmap:getHeight()
	local sz = voxelmap:getDepth()

	if x < 0 or x >= sx
	or y < 0 or y >= sy
	or z < 0 or z >= sz
	then return end

	local addr = voxelmap:getVoxelAddr(x, y, z)
	if not addr then return end

	local voxval = app:peekl(addr)
	-- how about shift+click on an empty tile works
	-- that way you can shift+click on the map border to quickly grab empty tile
	-- sometimes you want it, i.e. when you're flood-filling empty tiles
	--if voxval ~= voxelMapEmptyValue then
	self.voxCurSel.intval = voxval
	self:updateVoxCurSel()
	self.tileSel.pos.x = self.voxCurSel.tileXOffset
	self.tileSel.pos.y = self.voxCurSel.tileYOffset
	--end
end

-- if 'sideIndex' is defined (i.e. right-click select mode)
-- then make sure the size is all on one side of 'sideIndex'
function EditVoxelMap:pasteAtCenter(voxelmap, centerpos, sideIndex)
	local image = clip.image()
	if not image then return end
	if image.channels ~= 4 then
		print('paste got an image with invalid channels', image.channels)
		return
	end
	if image:getBufferSize() < 3 * ffi.sizeof(uint32_t) then	-- make sure the header is at least there
		print('paste got an image with not enough buffer size', image:getBufferSize())
		return
	end
	local p = ffi.cast(uint32_t_p, image.buffer)
	local sx, sy, sz = p[0], p[1], p[2]
	if ffi.sizeof(uint32_t) * (3 + sx * sy * sz) > image:getBufferSize() then
		print('paste got a bad sized image: '..sx..', '..sy..', '..sz..' versus its buffer size '..image:getBufferSize())
		return
	end
	self.undo:push()
	local ofsx = centerpos.x - (sx >> 1)
	local ofsy = centerpos.y - (sy >> 1)
	local ofsz = centerpos.z - (sz >> 1)
	if sideIndex == 0 then
		ofsx = centerpos.x
	elseif sideIndex == 1 then
		ofsx = centerpos.x - (sx - 1)
	elseif sideIndex == 2 then
		ofsy = centerpos.y
	elseif sideIndex == 3 then
		ofsy = centerpos.y - (sy - 1)
	elseif sideIndex == 4 then
		ofsz = centerpos.z
	elseif sideIndex == 5 then
		ofsz = centerpos.z - (sz - 1)
	end
	for z=0,sz-1 do
		for y=0,sy-1 do
			for x=0,sx-1 do
				local addr = voxelmap:getVoxelAddr(x + ofsx, y + ofsy, z + ofsz)
				if addr then	 -- TODO clamp bounds
					self:edit_pokel(addr, p[3 + x + sx * (y + sy * z)])
				end
			end
		end
	end
end

function EditVoxelMap:resizeVoxelmap(nx, ny, nz, dx, dy, dz)
	dx = dx or 0
	dy = dy or 0
	dz = dz or 0

	local app = self.app
	local voxelmap = app.blobs.voxelmap[self.voxelmapBlobIndex+1]
	if not voxelmap then return end

	self.undo:push()

	assert.eq(ffi.sizeof(voxelmapSizeType), ffi.sizeof(Voxel))	-- just put everything in uint32_t

	local o = vector(voxelmapSizeType)
	o:emplace_back()[0] = nx
	o:emplace_back()[0] = ny
	o:emplace_back()[0] = nz
	for k=0,nz-1 do
		for j=0,ny-1 do
			for i=0,nx-1 do
				local srci = i - dx
				local srcj = j - dy
				local srck = k - dz
				if srci >= 0 and srci < voxelmap:getWidth()
				and srcj >= 0 and srcj < voxelmap:getHeight()
				and srck >= 0 and srck < voxelmap:getDepth()
				then
					-- TODO or ffi.copy per-row to speed things up
					o:emplace_back()[0] = voxelmap:getVoxelDataBlobPtr()[
						srci + voxelmap:getWidth() * (
							srcj + voxelmap:getHeight() * srck
						)
					].intval
				else
					o:emplace_back()[0] = voxelMapEmptyValue		-- default type ... of 0, right?
				end
			end
		end
	end

	self.app.blobs.voxelmap[self.voxelmapBlobIndex+1] = BlobVoxelMap(o:dataToStr())

	self:updateBlobChanges()
end

function EditVoxelMap:popUndo(redo)
	local app = self.app
	local entry = self.undo:pop(redo)
	if not entry then return end
	app.blobs.voxelmap[self.voxelmapBlobIndex+1] = BlobVoxelMap(entry.data)
	self:updateBlobChanges()
end

return EditVoxelMap
