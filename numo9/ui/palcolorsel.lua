local assert = require 'ext.assert'
local class = require 'ext.class'
local math = require 'ext.math'

local UIWidget = require 'numo9.ui.widget'
local UIButton = require 'numo9.ui.button'
local UISpinner = require 'numo9.ui.spinner'
local UITextField = require 'numo9.ui.textfield'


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

	self.log2PalBits = 3	-- showing an 1<<3 == 8bpp image: 0-3

	local popup = UIWidget{
		owner = owner,
		pos = {0, 16},
		size = {128, 128 + 16},
		zIndex = 10,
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
		pos = {48, 0},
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
				(y<<3) * (16 / palBlocksHigh) + 16,
			},
			size = {
				8 * (16 / palBlocksWide),
				8 * (16 / palBlocksHigh),
			},
			tooltip = function(colorButton)
				return tostring((colorButton.colorIndex + self.getoffset()) & 0xff)
			end,
			events = {
				mousedown = function(colorButton, e)
					self.setcolor((colorButton.colorIndex + self.getoffset()) & 0xff)
					popup.palButtonDown = colorButton
				end,
				mousemove = function(colorButton, e)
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

			local paletteBlob = app.blobs.palette[owner.paletteBlobIndex+1]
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

return PalColorSel
