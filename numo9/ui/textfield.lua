local assert = require 'ext.assert'
local math = require 'ext.math'
local getTime = require 'ext.timer'.getTime

local numo9_rom = require 'numo9.rom'
local spriteSize = numo9_rom.spriteSize
local menuFontWidth = numo9_rom.menuFontWidth

local numo9_keys = require 'numo9.keys'
local sdlSymToKeyCode = numo9_keys.sdlSymToKeyCode
local getAsciiForKeyCode = numo9_keys.getAsciiForKeyCode
local keyCodeForName = numo9_keys.keyCodeForName

local UIWidget = require 'numo9.ui.widget'
local UIEvent = require 'numo9.ui.event'


local UITextField = UIWidget:subclass()
UITextField.tag = 'textfield'
UITextField.tabStop = true

-- TODO standardize colors better
UITextField.fgDesel = 0xd
UITextField.bgDesel = 8
UITextField.fgSel = 0xd
UITextField.bgSel = 9
function UITextField:init(args)
	UITextField.super.init(self, args)

	-- captured in parent but optional
	self.value = self.value or ''

	-- start off on lhs for viewing's sake, switch to rhs on focus
	self.textFieldCursorLoc = 1

	-- max cols to display in text edit
	self.size.x = assert.index(args, 'width')
	self.size.y = spriteSize.y

	-- colors
	self.fgDesel = args.fgDesel
	self.bgDesel = args.bgDesel
	self.fgSel = args.fgSel
	self.bgSel = args.bgSel
end

function UITextField:onKeyDown(e)
	local sdlkey = e.sdl.key.key

	-- if prevent default then bail, right?
	-- or should I use return status? like I did elsewhere?
	-- hmm...
	UITextField.super.onKeyDown(self, e)

	local keycode = sdlSymToKeyCode[sdlkey]
	if not keycode then return end

	-- TODO lots in common with editcode ... hmmm ...
	local app = self.owner.app
	local shift = app:key'lshift' or app:key'rshift'

	local ch = getAsciiForKeyCode(keycode, shift)

	if keycode == keyCodeForName.backspace then
		self.value = self.value:sub(1, math.max(0, self.textFieldCursorLoc - 1))
			.. self.value:sub(math.max(0, self.textFieldCursorLoc+1))
		self.textFieldCursorLoc = math.max(0, self.textFieldCursorLoc - 1)

		self:triggerEvents('input', false, UIEvent{
			sdl = e.sdl,
		})

		-- i should stop reusing events
		-- but also, how to 1) allow parents keydown events to trigger
		-- while 2) tell a parent that this keydown was handled
		-- Google tells me javascript DOM has no way for a parent to tell if an input child has handled a key press -> character event
		-- ... besides monitoring the child's input value ...
		e.wasHandled = true
	elseif keycode == keyCodeForName['return'] then
		-- change is on 'commit', i.e. key 'enter' or blur
		self:triggerEvents('change', false, UIEvent{
			sdl = e.sdl,
		})

		-- TODO this is also calling change ...
		-- this will mess up 'e':
		-- wait should this set focus or should it already have focus?
		-- yeah it should call change on blur ... if it's changed
		-- making 'change' only call if the value changed since focus/last-change would fix both ...
		-- but also, enter shouldn't trigger focus.  click-to-select (or tab-to-select?) should...
		self.root:setFocusWidget(self.root, UIEvent{
			type = 'focus',
			sdl = e.sdl,	-- necessary?
		})
	elseif keycode == keyCodeForName.left then
		self.textFieldCursorLoc = math.clamp(self.textFieldCursorLoc - 1, 0, #self.value)
	elseif keycode == keyCodeForName.right then
		self.textFieldCursorLoc = math.clamp(self.textFieldCursorLoc + 1, 0, #self.value)
	elseif ch then
		self.value = self.value:sub(1, self.textFieldCursorLoc)
			.. string.char(ch)
			.. self.value:sub(self.textFieldCursorLoc+1)
		self.textFieldCursorLoc = math.clamp(self.textFieldCursorLoc + 1, 0, #self.value)

		self:triggerEvents('input', false, UIEvent{
			sdl = e.sdl,
		})
	end
end

function UITextField:onFocus(e)
	UITextField.super.onFocus(self, e)

	-- ok when you click a textbox ...
	-- when does it set the text cursor position?
	-- i'm doing it here so focus can change the contents before i determine .value length
	self.textFieldCursorLoc = #self.value
end

function UITextField:onBlur(e)
	UITextField.super.onBlur(self, e)
	self:triggerEvents('change', false, UIEvent{
		sdl = e.sdl,
	})
end

function UITextField:draw(...)
	local owner = self.owner
	local app = owner.app

	UITextField.super.draw(self, ...)

	local isActive = self.owner.uiRoot.activeElement == self

	local fg, bg
	if isActive
	or self.isMouseOver	-- different color for hover?
	then
		fg, bg = self.fgSel, self.bgSel
	else
		fg, bg = self.fgDesel, self.bgDesel
	end

	app:drawSolidRect(
		0, 0,
		self.size.x, self.size.y,
		bg,
		false,	-- borderOnly
		false,	-- round
		app.paletteMenuTex)

	--[[ also in UIButton
	local firstCharPos = math.max(0, self.textFieldCursorLoc - self.size.x/5)
	-- TODO cache this per textFieldCursorLoc or size change
	local visibleText = self.value:sub(firstCharPos+1, firstCharPos+1 + math.ceil(self.size.x/5))
--DEBUG:print('drawing ',#visibleText, 'of', #self.value, 'chars')
	app:drawMenuText(visibleText, -5*firstCharPos, 0, fg, bg)
	--]]
	-- [[ or rely on drawMenuText to do the clippping
	local firstCharPos = math.max(0, self.textFieldCursorLoc - self.size.x/5)
	app:drawMenuText(self.value, -5*firstCharPos, 0, fg, bg)
	--]]

	if isActive
	and getTime() % 1 < .5
	then
		app:drawSolidRect(
			self.textFieldCursorLoc * menuFontWidth,
			0,
			menuFontWidth,
			spriteSize.y,
			12,
			nil,
			nil,
			app.paletteMenuTex
		)
	end
end

return UITextField
