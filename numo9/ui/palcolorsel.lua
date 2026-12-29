local assert = require 'ext.assert'
local class = require 'ext.class'
local math = require 'ext.math'
local Quantize = require 'image.quantize_mediancut'

local UIWidget = require 'numo9.ui.widget'
local UIButton = require 'numo9.ui.button'
local UISpinner = require 'numo9.ui.spinner'
local UITextField = require 'numo9.ui.textfield'
local UICheckbox = require 'numo9.ui.checkbox'
local UILabel = require 'numo9.ui.label'

local numo9_rom = require 'numo9.rom'
local spriteSheetSize = numo9_rom.spriteSheetSize

-- what y in the palette popup do the color buttons start at?
local y0 = 48

local PalColorSel = class()

function PalColorSel:init(args)
	local owner = assert.index(args, 'owner')
	self.owner = owner

	-- can't decide if i want to store these vars here and have editors get/set them
	-- or store them in editors and have this get/set them
	self.getcolor = assert.index(args, 'getcolor')
	self.setcolor = assert.index(args, 'setcolor')
	self.getoffset = assert.index(args, 'getoffset')
	self.setoffset = assert.index(args, 'setoffset')
	self.getPaletteBlobIndex = assert.index(args, 'getPaletteBlobIndex')
	self.getSheetBlobIndex = args.getSheetBlobIndex	-- optional, not used by voxcolormap

	self.log2PalBits = 3	-- showing an 1<<3 == 8bpp image: 0-3

	local popup = UIWidget{
		owner = owner,
		pos = {0, 16},
		size = {128, 128 + y0},
		zIndex = 5,
		visibility = 'hidden',
	}
	self.popup = popup
	owner:addChild(popup)

	self:refreshPopupChildren()
end

function PalColorSel:refreshPopupChildren()
	local palColorSel = self
	local popup = self.popup
	local owner = self.owner

	for i=#popup.children,1,-1 do
		popup.children[i]:remove()
	end


	popup:addChild(UICheckbox{
		owner = owner,
		text = 'X',
		pos = {0, 0},
		tooltip = 'pal swap',
		valueTable = self,
		valueKey = 'isPaletteSwapping',
	})

	-- adjust palette offset
	-- TODO textfield also?
	popup:addChild(UISpinner{
		owner = owner,
		pos = {8, 0},
		tooltip = function()
			return 'pal ofs='..self.getoffset()
		end,
		setValue = function(dx)
			self.setoffset(0xff & (self.getoffset() + dx))
		end,
		events = {
			mouseup = function()
				popup.palButtonDown = nil
			end,
		},
	})

	self.selColorIndexTextField = UITextField{
		owner = owner,
		pos = {28, 0},
		width = 15,
		value = tostring(self.getcolor()),
		tooltip = function()
			return 'sel color='..self.getcolor()
		end,
		events = {
			change = function(target, e)
				self.setcolor(tonumber(target.value) or 0)
			end,
		},
	}
	popup:addChild(self.selColorIndexTextField)

	-- adjust palette size
	popup:addChild(UISpinner{
		owner = owner,
		pos = {0, 8},
		tooltip = function()
			return 'bpp='..(1 << self.log2PalBits)
		end,
		setValue = function(dx)
			local newLog2PalBits = math.clamp(self.log2PalBits + dx, 0, 3)
			if self.log2PalBits ~= newLog2PalBits then
				self.log2PalBits = newLog2PalBits
				self:refreshPopupChildren()
			end
		end,
	})



	-- edit palette entries
	popup:addChild(UILabel{
		owner = owner,
		text = 'C=',
		pos = {64, 0},
		fgColorIndex = 13,
		bgColorIndex = -1,
	})

	-- update its value on self.getcolor() change
	-- or on that palette index's value's change
	self.selColorValueTextField = UITextField{
		owner = owner,
		pos = {64+10, 0},
		width = 20,
		events = {
			change = function(target, e)
				local result = target.value
				result = tonumber(result, 16)
				if not result then return end

				owner.undo:pushContinuous()

				self:setPaletteSelIndexColor(result)
			end,
		},
	}
	popup:addChild(self.selColorValueTextField)

	for _,info in ipairs{
		{
			letter = 'R',
			y = 8,
			textfield = 'selColorRedValueTextField',
			shift = 0,
		},
		{
			letter = 'G',
			y = 16,
			textfield = 'selColorGreenValueTextField',
			shift = 5,
		},
		{
			letter = 'B',
			y = 24,
			textfield = 'selColorBlueValueTextField',
			shift = 10,
		},
	} do
		popup:addChild(UILabel{
			owner = owner,
			text = info.letter..'=',
			pos = {64, info.y},
			fgColorIndex = 13,
			bgColorIndex = -1,
		})
		self[info.textfield] = UITextField{
			owner = owner,
			pos = {64+10, info.y},
			width = 20,
			events = {
				change = function(target, e)
					local result = target.value
					result = tonumber(result, 16)
					if not result then return end

					owner.undo:pushContinuous()

					local selColorValue = self:getPaletteSelIndexColor()
					if not selColorValue then return end
					local mask = 0x1f << info.shift
					selColorValue = ((result << info.shift) & mask) | (selColorValue & ~mask)
					self:setPaletteSelIndexColor(selColorValue)
				end,
			},
		}
		popup:addChild(self[info.textfield])
		popup:addChild(UISpinner{
			owner = owner,
			pos = {16+32, info.y},
			setValue = function(dx)
				owner.undo:pushContinuous()
				local selColorValue = self:getPaletteSelIndexColor()
				if not selColorValue then return end
				local mask = 0x1f << info.shift
				selColorValue = ((selColorValue + (dx << info.shift)) & mask) | (selColorValue & ~mask)
				self:setPaletteSelIndexColor(selColorValue)
			end,
		})
	end

	popup:addChild(UIButton{
		owner = owner,
		pos = {64, 32},
		text = 'A',
		isset = function()
			local selColorValue = self:getPaletteSelIndexColor()
			if not selColorValue then return end
			local alpha = 0 ~= selColorValue & 0x8000
			return alpha
		end,
		events = {
			click = function()
				local selColorValue = self:getPaletteSelIndexColor()
				if not selColorValue then return end
				local alpha = 0 ~= selColorValue & 0x8000
				owner.undo:pushContinuous()
				if alpha then	-- if it was set then clear it
					selColorValue = selColorValue & 0x7fff
				else	-- otherwise set it
					selColorValue = selColorValue | 0x8000
				end
				self:setPaletteSelIndexColor(selColorValue)
			end,
		},
	})

	self.alphaLabel = UILabel{
		owner = owner,
		pos = {64+16, 32},
		fgColorIndex = 13,
		bgColorIndex = -1,
	}
	popup:addChild(self.alphaLabel)



	-- log2PalBits == 3 <=> palBits == 8 <=> showing 1<<8 = 256 colors <=> showing 16 x 16 colors
	-- log2PalBits == 2 <=> palBits == 4 <=> showing 1<<4 = 16 colors <=> showing 4 x 4 colors
	-- log2PalBits == 1 <=> palBits == 2 <=> showing 1<<2 = 4 colors <=> showing 2 x 2 colors
	-- log2PalBits == 0 <=> palBits == 1 <=> showing 1<<1 = 2 colors <=> showing 2 x 1 colors
	-- means showing 1 << 8 = 256 palettes, means showing 1 << 4 = 16 per width and height
	local palCount = 1 << (1 << self.log2PalBits)
	local palBlocksHigh = math.sqrt(palCount)
	local palBlocksWide = math.ceil(palCount / palBlocksHigh)

	for colorIndex=0,palCount-1 do
		local x = colorIndex % palBlocksWide
		local y = math.floor(colorIndex / palBlocksWide)
		local colorButton = UIWidget{
			owner = owner,
			pos = {
				(x<<3) * (16 / palBlocksWide),
				(y<<3) * (16 / palBlocksHigh) + y0,
			},
			size = {
				8 * (16 / palBlocksWide),
				8 * (16 / palBlocksHigh),
			},
			tooltip = function(colorButton)
				local app = owner.app
				local colorIndex = (colorButton.colorIndex + self.getoffset()) & 0xff
				local s = '#'..tostring(colorIndex)

				local paletteBlob = app.blobs.palette[self.getPaletteBlobIndex()+1]
				if paletteBlob then
					local paletteRAM = paletteBlob.ramgpu
					local addr = paletteRAM.addr + (colorIndex << 1)
					local colorValue = app:peekw(addr)
					s = s ..(': %02X,%02X,%02X:%X'):format(
						colorValue & 0x1f,
						(colorValue >> 5) & 0x1f,
						(colorValue >> 10) & 0x1f,
						(colorValue >> 15) & 1
					)
				end

				-- histogram info ... TODO when to recalculate it ...
				if not self.hist
				and self.getSheetBlobIndex
				then
					local sheetRAM = app.blobs.sheet[self.getSheetBlobIndex()+1].ramgpu
					self.hist = Quantize.buildHistogram(sheetRAM.image)
				end
				if self.hist then
					s = s ..' x'..(self.hist[string.char(colorIndex)] or 0)
				end

				return s
			end,
			events = {
				mousedown = function(colorButton, e)
					local colorIndex = (colorButton.colorIndex + self.getoffset()) & 0xff
					if self.isPaletteSwapping then
						-- asserts that the owner has an undo and it is pushing the palette state ...
						owner.undo:pushContinuous()
						-- TODO button for only swap in this screen
						local app = owner.app
						app:colorSwap(
							self.getcolor(), 		-- from
							colorIndex, 			-- to
							0, 0, 					-- x, y
							spriteSheetSize.x,		-- w
							spriteSheetSize.y-8,	-- h ... cheap trick to avoid the font row
							self.getPaletteBlobIndex(),
							self.getSheetBlobIndex()
						)
						self.isPaletteSwapping = false
					else
						self.setcolor(colorIndex)
						popup.palButtonDown = colorButton
					end
				end,
				mousemove = function(colorButton, e)
					if self.isPaletteSwapping then return end

					if not popup.palButtonDown then return end
					local move = colorButton.colorIndex - popup.palButtonDown.colorIndex
					self.setoffset(0xff & (self.getoffset() - move))
					popup.palButtonDown = colorButton
				end,
				-- why isn't parent getting hit?
				mouseup = function()
					popup.palButtonDown = nil
				end,
			},
		}
		colorButton.colorIndex = colorIndex
		function colorButton:draw()
			local app = owner.app
			local paletteBlob = app.blobs.palette[palColorSel.getPaletteBlobIndex()+1]
			if not paletteBlob then return end

			local paletteRAM = paletteBlob.ramgpu

			-- same as typical UIWidget.draw except custom palette blob
			app:drawSolidRect(
				0, 0,						-- x, y
				self.size.x, self.size.y,	-- w, h
				(self.colorIndex + palColorSel.getoffset()) & 0xff,	-- colorIndex
				nil,						-- borderOnly
				true,						-- round
				paletteRAM.tex				-- palette
			)

			-- same as borderColorIndex...
			if (self.colorIndex + palColorSel.getoffset()) & 0xff == palColorSel.getcolor() then
				app:drawSolidRect(
					0, 0,						-- x, y
					self.size.x, self.size.y,	-- w, h
					27,							-- colorIndex ... TODO checker black and white?
					true,						-- borderOnly
					true,						-- round
					app.paletteMenuTex			-- palette
				)
			end
		end
		popup:addChild(colorButton)
	end

	-- refresh ui....
	-- bleh too much just to get the ui values to init properly
	local oldcolor = self.getcolor() or -1
	self.setcolor(oldcolor-1)
	self.setcolor(oldcolor)
end

function PalColorSel:makeButton(args)
	return UIButton{
		owner = self.owner,
		pos = args.buttonPos,
		text = 'P',
		tooltip = 'palette...',
		events = {
			click = function()
				if self.popup.visibility == 'visible' then
					self.popup.visibility = 'hidden'
				else
					self.popup.visibility = 'visible'
				end
			end,
		},
	}
end

function PalColorSel:setPaletteSelIndexColor(selColorValue)
	local owner = self.owner
	local app = owner.app
	local paletteBlob = app.blobs.palette[self.getPaletteBlobIndex()+1]
	if not paletteBlob then return end
	local paletteRAM = paletteBlob.ramgpu
	local selPaletteAddr = paletteRAM.addr + (self.getcolor() << 1)
	owner:edit_pokew(selPaletteAddr, selColorValue)

	-- change all C R G B A fields:
	self:updateSelColorIndex()
end

function PalColorSel:getPaletteSelIndexColor()
	local app = self.owner.app
	local paletteBlob = app.blobs.palette[self.getPaletteBlobIndex()+1]
	if not paletteBlob then return end
	local paletteRAM = paletteBlob.ramgpu
	local selPaletteAddr = paletteRAM.addr + (self.getcolor() << 1)
	local selColorValue = app:peekw(selPaletteAddr)
	return selColorValue
end

-- on changing C, R, G, B, A, call this to update all fields
function PalColorSel:updateSelColorIndex()
	local selColorValue = self:getPaletteSelIndexColor()
	if not selColorValue then
		self.selColorValueTextField.value = ''
		self.selColorRedValueTextField.value = ''
		self.selColorGreenValueTextField.value = ''
		self.selColorBlueValueTextField.value = ''
		self.alphaLabel.text =''
	else
		self.selColorValueTextField.value = ('%04X'):format(selColorValue)
		self.selColorRedValueTextField.value = ('%02X'):format(selColorValue & 0x1f)
		self.selColorGreenValueTextField.value = ('%02X'):format((selColorValue >> 5) & 0x1f)
		self.selColorBlueValueTextField.value = ('%02X'):format((selColorValue >> 10) & 0x1f)

		local alpha = selColorValue & 0x8000 ~= 0
		self.alphaLabel.text = 'opaque' or 'clear'
	end
end


return PalColorSel
