local assert = require 'ext.assert'
local class = require 'ext.class'

local UIWidget = require 'numo9.ui.widget'
local UIButton = require 'numo9.ui.button'

local PalColorSel = class()

function PalColorSel:init(args)
	local owner = assert.index(args, 'owner')
	self.owner = owner

	self.popup = UIWidget{
		owner = owner,
		pos = {0, 16},
		size = {128, 128},
		zIndex = -10,
	}
	for i=1,255 do
		local x = i & 0xf
		local y = i >> 4
		local colorButton = UIWidget{
			owner = owner,
			pos = {x<<3, y<<3},
			size = {8,8},
			bgColorIndex = i,
			events = {
				click = function()
					owner.selColorIndex = i
				end,
			},
		}
		function colorButton:draw()
			local app = owner.app

			local paletteBlob = app.blobs.palette[owner.paletteBlobIndex+1]
			local paletteRAM = paletteBlob.ramgpu

			-- same as typical UIWidget.draw except custom palette blob
			app:drawSolidRect(
				0, 0,						-- x, y
				self.size.x, self.size.y,	-- w, h
				self.bgColorIndex,			-- colorIndex
				nil,						-- borderOnly
				true,						-- round
				paletteRAM.tex				-- palette
			)

			-- same as borderColorIndex...
			if self.bgColorIndex == owner.selColorIndex then
				app:drawSolidRect(
					0, 0,						-- x, y
					self.size.x, self.size.y,	-- w, h
					27,							-- colorIndex
					true,						-- borderOnly
					true,						-- round
					app.paletteMenuTex			-- palette
				)
			end
		end
		self.popup:addChild(colorButton)
	end
	self.popup.visibility = 'hidden'
	owner:addChild(self.popup)
end

function PalColorSel:onCartLoad()
	self.owner.selColorIndex = 1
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
