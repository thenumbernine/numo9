local assert = require 'ext.assert'
local class = require 'ext.class'

local UIWidget = require 'numo9.ui.widget'
local UIButton = require 'numo9.ui.button'
local UISpinner = require 'numo9.ui.spinner'


local PalColorSel = class()

function PalColorSel:init(args)
	local owner = assert.index(args, 'owner')
	self.owner = owner

	local popup = UIWidget{
		owner = owner,
		pos = {0, 16},
		size = {128, 128 + 16},
		zIndex = 10,
		visibility = 'hidden',
	}
	self.popup = popup

	-- adjust palette offset
	-- TODO textfield also?
	popup:addChild(UISpinner{
		owner = owner,
		pos = {8, 0},
		tooltip = function()
			return 'pal ofs='..owner.paletteOffset
		end,
		setValue = function(dx)
			owner.paletteOffset = 0xff & (owner.paletteOffset + dx)
		end,
		events = {
			mouseup = function()
				popup.palButtonDown = nil
			end,
		},
	})

	for colorIndex=0,255 do
		local x = colorIndex & 0xf
		local y = colorIndex >> 4
		local colorButton = UIWidget{
			owner = owner,
			pos = {x<<3, (y<<3) + 16},
			size = {8,8},
			events = {
				mousedown = function(colorButton, e)
					owner.selColorIndex = (colorButton.colorIndex + owner.paletteOffset) & 0xff
					popup.palButtonDown = colorButton
				end,
				mousemove = function(colorButton, e)
					if not popup.palButtonDown then return end
					local move = colorButton.colorIndex - popup.palButtonDown.colorIndex
					owner.paletteOffset = 0xff & (owner.paletteOffset - move)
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
				(self.colorIndex + owner.paletteOffset) & 0xff,	-- colorIndex
				nil,						-- borderOnly
				true,						-- round
				paletteRAM.tex				-- palette
			)

			-- same as borderColorIndex...
			if (self.colorIndex + owner.paletteOffset) & 0xff == owner.selColorIndex then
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
	owner:addChild(popup)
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
