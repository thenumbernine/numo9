-- slowly turning the GUI into a proper scenegraph...
local class = require 'ext.class'
local math = require 'ext.math'
local assert = require 'ext.assert'
local table = require 'ext.table'
local vec2d = require 'vec-ffi.vec2d'
local box2d = require 'vec-ffi.box2d'
local sdl = require 'sdl'

local numo9_rom = require 'numo9.rom'
local matArrType = numo9_rom.matArrType
local clipMax = numo9_rom.clipMax

local UIEvent = require 'numo9.ui.event'


local UIWidget = class()


UIWidget.zIndex = 0
UIWidget.visibility = 'visible'
UIWidget.tag = 'widget'
UIWidget.bgColorIndex = 0xf
--UIWidget.borderColorIndex = 0xc

function UIWidget:init(args)
	args = args or {}

	-- this is the root-level numo9/ui.lua component
	-- which currently holds things like tabindex
	-- TODO turn it into the root UI component
	self.owner = assert.index(args, 'owner')

	-- common in lots of child clases, but not required
	self.text = args.text	-- for labels, buttons, etc
	self.value = args.value	-- for input values
	self.fgColorIndex = args.fgColorIndex
	self.bgColorIndex = args.bgColorIndex
	self.borderColorIndex = args.borderColorIndex
	self.tooltip = args.tooltip
	self.visibility = args.visibility
	self.overflow = args.overflow

	-- menu-space pos and size
	self.pos = args.pos and vec2d(args.pos) or vec2d()
	self.size = args.size and vec2d(args.size) or vec2d()
	self.zIndex = args.zIndex	-- just use pos.z ?
	-- screen-space pos and size
	self.ssbbox = box2d()
	-- bounds of all children's [pos,pos+size]
	self.contentBBox = box2d()

	-- clipping bounds copied from parent
	self.parentSSClipBox = box2d()

	-- clipping for text ... basically just pos & size , which is not contentBBox (which is pos&size of children, stretched to all children), and not ssbbox (which is pos&size but inv-transformed by matrices)
	self.textClipBBox = box2d()

	-- root has this to do just this
	-- textarea has .scroll also, i don't think it's for this
	-- but i'm going to introduce this in general as a post-clip translate
	self.scrollOffset = vec2d()
	-- and this is just becauase
	self.scale = vec2d(1,1)

	-- 'true' means click-and-drag inside to move
	self.movable = args.movable
	-- 'true' means click-and-drag on border to resize it ... and default border?
	self.resizable = args.resizable
	-- 'true' means wheel scrolls content
	self.scrollableWithWheel = args.scrollableWithWheel

	self.children = table()
	self.childrenInOrder = table()

	--[[
	events:
		click = callback for triggering this button with click
			or enter or space when tabstop-focused
		focus = when you click (or tab to) a focusable (key-enter-able) widget ... only triggers for that widget, no bubble
		blur = when you click off of (or tab away from) a widget " " "
		focusin = " " " but bubbles
		focusout = " " " but bubbles
		mouseenter = when you move mouse over a widget
		mouseleave = when you move mouse away from a widget
		mouseover = " " but bubbles
		mouseout = " " but bubbles
		mousedown
		mouseup
		mousemove
		click
		wheel
		input = textfield on any key change
		change = textfield on 'enter' or blur
		keyup, keydown = yup
	--]]
	self.eventListeners = {}
	if args.events then
		for k,v in pairs(args.events) do
			self:addEventListener(k, v)
		end
	end

	self.modelMatPush = matArrType()
end

function UIWidget:addEventListener(eventName, callback, bubbleIn)
	bubbleIn = not not bubbleIn
	self.eventListeners[eventName] = self.eventListeners[eventName] or {}
	self.eventListeners[eventName][bubbleIn] = self.eventListeners[eventName][bubbleIn] or table()
	self.eventListeners[eventName][bubbleIn]:insert(callback)
end

function UIWidget:remove()
	if self.parent then
		self.parent.children:removeObject(self)
	end
	self.parent = nil
end

-- DO NOT directly children:insert
-- instead use this
function UIWidget:addChild(...)
	for i=1,select('#', ...) do
		local ch = select(i, ...)
		ch:remove()
		ch.parent = self
		ch.root = self.root
		self.children:insertUnique(ch)
	end
end

function UIWidget:event(e) end

function UIWidget:draw()
	local owner = self.owner
	local app = owner.app

	-- draw background
	if self.bgColorIndex then
		app:drawSolidRect(0, 0, self.size.x, self.size.y, self.bgColorIndex, nil, nil, app.paletteMenuTex)
	end

	-- draw border
	if self.borderColorIndex then
		app:drawBorderRect(0, 0, self.size.x-1, self.size.y-1, self.borderColorIndex, nil, app.paletteMenuTex)
	end
end

-- assumes we are already translated to our transform
-- returns 'true' if we're oob
function UIWidget:calcScreenSpaceBBox()
	local owner = self.owner
	local app = owner.app

	-- hmm maybe rename this one
	local textClipBBox = self.textClipBBox
	textClipBBox.min.x, textClipBBox.min.y = self.pos.x, self.pos.y
	textClipBBox.max.x = self.pos.x + self.size.x
	textClipBBox.max.y = self.pos.y + self.size.y

	-- store screen-space pixel positions based on current matrix transforms
	local ssbbox = self.ssbbox
	ssbbox.min.x, ssbbox.min.y = app:transform(textClipBBox.min.x, textClipBBox.min.y, self.zIndex, 1)
	ssbbox.max.x, ssbbox.max.y = app:transform(textClipBBox.max.x, textClipBBox.max.y, self.zIndex, 1)
end

function UIWidget:drawRecurse(root)
	-- store for later (onClick etc)
	self.root = assert(root)

	if self.visibility == 'hidden' then return end

	local owner = self.owner
	local app = owner.app

	self:calcScreenSpaceBBox()
	self.parentSSClipBox:set(self.parent.parentSSClipBox)
	self.occluded = not self.parentSSClipBox:touches(self.ssbbox)

	self.ssbbox:clamp(self.parentSSClipBox)

	if self.occluded then return end

	local parentClipBoxChanged = self.parentSSClipBox:clampChanged(self.ssbbox)

	-- track widgets in drawn order
	-- used for mouseenter/mouseleave detection
	root.allWidgetsInOrder:insert(self)

	local cx, cy, cw, ch = app:getClipRect()

	self.modelMatPush:copy(app.ram.modelMat)
	app:mattrans(self.pos.x, self.pos.y, self.zIndex)

	-- if our overflow is hidden then
	if self.overflow == 'hidden' then
		-- then reduce size of clip-testing for children
		if parentClipBoxChanged then
			-- and reset the clip bbox
			app:setClipRect(
				self.parentSSClipBox.min.x,
				app.height - self.parentSSClipBox.max.y,
				self.parentSSClipBox.max.x - self.parentSSClipBox.min.x,
				self.parentSSClipBox.max.y - self.parentSSClipBox.min.y)
		end
	end

	app:mattrans(-self.scrollOffset.x, -self.scrollOffset.y)
	app:matscale(self.scale.x, self.scale.y)

	self:draw()

	self.contentBBox:empty()
	for i,ch in ipairs(self.children) do
		self.contentBBox:stretchVec(ch.pos)
		self.contentBBox:stretchComp(ch.pos.x + ch.size.x, ch.pos.y + ch.size.y)
	end

	-- [[
	for i,ch in ipairs(self.children) do
		self.childrenInOrder[i] = ch
	end
	for i=#self.children+1,#self.childrenInOrder do
		self.childrenInOrder[i] = nil
	end
	--]]
	--[[ is this not working?
	self.childrenInOrder:cleari()
	for i,ch in ipairs(self.children) do
		self.childrenInOrder[i] = ch
	end
	--]]
	self.childrenInOrder:sort(function(a,b)
		if a.zIndex == b.zIndex then
			return (a.childIndexInParent or 0) < (b.childIndexInParent or 0)
		end
		return a.zIndex < b.zIndex
	end)

	-- TODO how to get widgets with higher zIndex to draw over other widgets
	for i,ch in ipairs(self.childrenInOrder) do
		ch:drawRecurse(root)
	end

	app.ram.modelMat:copy(self.modelMatPush)
	app:onModelMatChange()

	app:setClipRect(cx, cy, cw, ch)
end

-- a lot like draw except without the successive matrix transformations
function UIWidget:update()
	local owner = self.owner

	-- keep track of which tab index this component is
	if self.tabStop then
		self.menuTabIndex = owner.menuTabCounter
		owner.widgetForTabIndex[self.menuTabIndex] = self
		owner.menuTabCounter = owner.menuTabCounter + 1
	end

	-- set child-most last
	if self.isMouseOver
	and self.tooltip
	then
		self.owner.tooltipSrc = self
	end

	for _,ch in ipairs(self.childrenInOrder) do
		if ch.visibility ~= 'hidden' then
			ch:update()
		end
	end
end

function UIWidget:triggerEvents(eventName, bubbleIn, e, ...)
	local listenersForEvent = self.eventListeners[eventName]
	if not listenersForEvent then return end

	bubbleIn = not not bubbleIn
	local listenersForBubblePhaseForEvent = listenersForEvent[bubbleIn]
	if not listenersForBubblePhaseForEvent then return end

	e = e or UIEvent()
	e.type = eventName
	for _,l in ipairs(listenersForBubblePhaseForEvent) do
		l(self, e, ...)
		if e.stopPropagationValue then return end
	end
end


-- why don't I just implement these as events themselves?
-- atm because browsers don't let you removeEventHandler the default , only on additional callbacks
-- but this owuldn't be the first bad DOM design,
-- so TODO maybe I'll just replace all these with events directly...

-- doesn't bubble, is called directly by root
function UIWidget:onMouseEnter(...)
	self:triggerEvents('mouseenter', false, ...)
end

-- doesn't bubble
function UIWidget:onMouseLeave(...)
	self:triggerEvents('mouseleave', false, ...)
end

function UIWidget:onMouseOver_bubbleIn_setMouseOver(...)
	self.isMouseOver = true
end

function UIWidget:onMouseOver_bubbleIn(...)
	self:triggerEvents('mouseover', true, ...)
end

function UIWidget:onMouseOver(...)
	self:triggerEvents('mouseover', false, ...)
end

function UIWidget:onMouseOut_bubbleIn_clearMouseOver(...)
	self.isMouseOver = false
end

function UIWidget:onMouseOut_bubbleIn(...)
	self:triggerEvents('mouseout', true, ...)
end

function UIWidget:onMouseOut(...)
	self:triggerEvents('mouseout', false, ...)
end

function UIWidget:onMouseDown_bubbleIn(e, ...)
	if self.isMouseOver then
		self.mouseDownOnThis = true
	end

	local ram = self.owner.app.ram
	local x = ram.mousePos.x
	local y = ram.mousePos.y

	if x == math.floor(self.ssbbox.min.x)
	and y == math.floor(self.ssbbox.min.y)
	and self.resizable
	then
		self.isResizing = 'lu'
		e:stopPropagation()	-- or prevent default?
	elseif x == math.floor(self.ssbbox.max.x)
	and y == math.floor(self.ssbbox.min.y)
	and self.resizable
	then
		self.isResizing = 'ru'
		e:stopPropagation()	-- or prevent default?
	elseif x == math.floor(self.ssbbox.min.x)
	and y == math.floor(self.ssbbox.max.y)
	and self.resizable
	then
		self.isResizing = 'ld'
		e:stopPropagation()	-- or prevent default?
	elseif x == math.floor(self.ssbbox.max.x)
	and y == math.floor(self.ssbbox.max.y)
	and self.resizable
	then
		self.isResizing = 'rd'
		e:stopPropagation()	-- or prevent default?

	elseif x == math.floor(self.ssbbox.min.x)
	and self.resizable
	then
		self.isResizing = 'l'
		e:stopPropagation()	-- or prevent default?
	elseif x == math.floor(self.ssbbox.max.x)
	and self.resizable
	then
		self.isResizing = 'r'
		e:stopPropagation()	-- or prevent default?
	elseif y == math.floor(self.ssbbox.min.y)
	and self.resizable
	then
		self.isResizing = 'u'
		e:stopPropagation()	-- or prevent default?
	elseif y == math.floor(self.ssbbox.max.y)
	and self.resizable
	then
		self.isResizing = 'd'
		e:stopPropagation()	-- or prevent default?

	elseif self.movable then
		self.isMoving = true
		e:stopPropagation()	-- or prevent default?
	end

	self:triggerEvents('mousedown', true, e, ...)
end

function UIWidget:onMouseDown(...)
	self:triggerEvents('mousedown', false, ...)
end

function UIWidget:onMouseUp_bubbleIn(...)
	self:triggerEvents('mouseup', true, ...)
end

function UIWidget:onMouseUp(...)
	self.isResizing = nil
	self.isMoving = nil
	self:triggerEvents('mouseup', false, ...)
	-- TODO what if propagation gets stopped?
	-- I should clear the ancestry every time widgetUnderMouse changes...
	self.mouseDownOnThis = nil
end

function UIWidget:onClick_bubbleIn(...)
	self:triggerEvents('click', true, ...)
end

function UIWidget:onClick(...)
	self:triggerEvents('click', false, ...)
end

function UIWidget:onMouseMove_bubbleIn(...)
	if self.isResizing then
		local ram = self.owner.app.ram
		local dx = ram.mousePos.x - ram.lastMousePos.x
		local dy = ram.mousePos.y - ram.lastMousePos.y
		local newSizeX = math.max(1, self.size.x + dx)
		local newSizeY = math.max(1, self.size.y + dy)
		local deltaSizeX = newSizeX - self.size.x
		local deltaSizeY = newSizeY - self.size.y
		if self.isResizing:find'l' then
			self.pos.x = self.pos.x - deltaSizeX
		end
		if self.isResizing:find'u' then
			self.pos.y = self.pos.y - deltaSizeY
		end
	elseif self.isMoving then
		local ram = self.owner.app.ram
		if self.ssbbox:containsPtComp(ram.mousePos.x, ram.mousePos.y)
		and self.ssbbox:containsPtComp(ram.lastMousePos.x, ram.lastMousePos.y)
		then
			local dx = ram.mousePos.x - ram.lastMousePos.x
			local dy = ram.mousePos.y - ram.lastMousePos.y
			self.pos.x = self.pos.x + dx
			self.pos.y = self.pos.y + dy
		end
		-- TODO then constrain it to be under the mouse
	end
	self:triggerEvents('mousemove', true, ...)
end
function UIWidget:onMouseMove(...)
	self:triggerEvents('mousemove', false, ...)
end

function UIWidget:onWheel_bubbleIn(e, ...)
	if self.scrollableWithWheel then
		-- TODO generic 'scrollable', and bound to max of size & contentSize
		e:stopPropagation()
		self.scrollOffset.x = self.scrollOffset.x + 8 * e.sdl.wheel.x
		self.scrollOffset.y = self.scrollOffset.y - 8 * e.sdl.wheel.y
		self.scrollOffset.x = math.clamp(self.scrollOffset.x, 0, self.contentBBox.max.x - self.size.x)
		self.scrollOffset.y = math.clamp(self.scrollOffset.y, 0, self.contentBBox.max.y - self.size.y)
	end

	self:triggerEvents('wheel', true, e, ...)
end
function UIWidget:onWheel(...)
	self:triggerEvents('wheel', false, ...)
end

-- doesn't bubble
function UIWidget:onFocus(e)
	-- if you mouse over an event then switch to its tab index...
	-- ... TODO only do this when you click?
	self.owner.menuTabIndex = self.menuTabIndex or self.owner.menuTabIndex

	self:triggerEvents('focus', false, e)
end

-- doesn't bubble
function UIWidget:onBlur(e)
	self:triggerEvents('blur', false, e)
end

-- like focus/blur but does bubble
function UIWidget:onFocusIn_bubbleIn(...)
	self.selfOrChildHasFocus = true
	self:triggerEvents('focusin', true, ...)
end
function UIWidget:onFocusIn(...)
	self:triggerEvents('focusin', false, ...)
end

function UIWidget:onFocusOut_bubbleIn(...)
	self.selfOrChildHasFocus = false
	self:triggerEvents('focusout', true, ...)
end
function UIWidget:onFocusOut(...)
	self:triggerEvents('focusout', false, ...)
end

function UIWidget:onKeyDown_bubbleIn(...)
	self:triggerEvents('keydown', true, ...)
end
function UIWidget:onKeyDown(...)
	self:triggerEvents('keydown', false, ...)
end

function UIWidget:onKeyUp_bubbleIn(...)
	self:triggerEvents('keyup', true, ...)
end
function UIWidget:onKeyUp(...)
	self:triggerEvents('keyup', false, ...)
end

-- returns true if captured an event
function UIWidget:event(sdlEvent)
	-- ui events:
	for _,ch in ipairs(self.childrenInOrder) do
		if ch.visibility ~= 'hidden' then
			if ch:event(sdlEvent) then return true end
		end
	end
end

return UIWidget
