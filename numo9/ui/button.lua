local assert = require 'ext.assert'

local numo9_rom = require 'numo9.rom'
local spriteSize = numo9_rom.spriteSize

local UIWidget = require 'numo9.ui.widget'


local UIButton = UIWidget:subclass()
UIButton.tag = 'button'
UIButton.tabStop = true

function UIButton:init(args)
	UIButton.super.init(self, args)

	assert(self.text, "UIButton expected .text")
	assert.type(self.text, 'string')

	-- function for determining whether to highlight or not
	-- makes this into a checkbox ...
	self.isset = args.isset
end

-- draws, and calculates menuTabIndex
-- TODO separate one from the other? :update() vs :draw() ?
function UIButton:draw()
	local owner = self.owner
	local app = owner.app

	UIButton.super.draw(self)

	local isset
	if self.isset then isset = self:isset() end

	local fg, bg
	if isset and (self.isMouseOver or self.selfOrChildHasFocus) then
		fg, bg = 0xc, 9
	elseif isset then
		fg, bg = 0xc, 8
	elseif (self.isMouseOver or self.selfOrChildHasFocus) then
		fg, bg = 0xd, 9
	else
		fg, bg = 0xd, 8
	end

	--[[ same as in UITextField
	local visibleText = self.text:sub(1, 1 + math.ceil(self.size.x/5))
--DEBUG:print('drawing ',#visibleText, 'of', #self.text, 'chars')
	local textWidth = app:drawMenuText(visibleText, 0, 0, fg, bg)
	--]]
	-- [[ just draw it all
	local textWidth = app:drawMenuText(self.text, 0, 0, fg, bg)
	--]]

	self.size.x = textWidth
	self.size.y = spriteSize.y
end

return UIButton
