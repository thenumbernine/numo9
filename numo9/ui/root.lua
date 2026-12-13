--[[
root-level, only should be one
--]]
local table = require 'ext.table'
local vec2d = require 'vec-ffi.vec2d'
local sdl = require 'sdl'
local gl = require 'gl'

local numo9_rom = require 'numo9.rom'
local clipMax = numo9_rom.clipMax

local UIWidget = require 'numo9.ui.widget'
local UIEvent = require 'numo9.ui.event'


local UIRoot = UIWidget:subclass()
UIRoot.tag = 'root'	-- or should I call it 'body' or something more dom-like?

function UIRoot:init(args)
	UIRoot.super.init(self, args)

	self.allWidgetsInOrder = table()

	-- who gets keyboard by default?
	-- javascript model, focused objects get keyboard
	-- or if nothing is in focus, then the root
	self:setFocusWidget(self)
end

function UIRoot:rootUpdateAndDraw()
	local owner = self.owner
	local app = owner.app

	app:matMenuReset()

	gl.glEnable(gl.GL_DEPTH_TEST)
	gl.glClear(gl.GL_DEPTH_BUFFER_BIT)

	for i,ch in ipairs(self.children) do
		self.childrenInOrder[i] = ch

-- TODO this is going to become invalid very quickly
-- i'm only using it for sorting
-- and I want it for sorting for preserving original order for when zIndexes equal...
ch.childIndexInParent = i

	end
	for i=#self.children+1,#self.childrenInOrder do
		self.childrenInOrder[i] = nil
	end
	self.childrenInOrder:sort(function(a,b)
		if a.zIndex == b.zIndex then
			return (a.childIndexInParent or 0) < (b.childIndexInParent or 0)
		end
		return a.zIndex < b.zIndex
	end)
	self.allWidgetsInOrder:cleari()
	self.allWidgetsInOrder:insert(self)

	-- ui draw:
	app:setClipRect(0, 0, clipMax, clipMax)

	self.parentSSClipBox.min:set(0,0)
	self.parentSSClipBox.max:set(app.width, app.height)
	self:calcScreenSpaceBBox()	-- this is the box for pos & size
	self.occluded = not self.parentSSClipBox:touches(self.ssbbox)

	self.modelMatPush:copy(app.ram.modelMat)
	app:mattrans(self.pos.x, self.pos.y, self.zIndex)
	app:mattrans(-self.scrollOffset.x, -self.scrollOffset.y)
	app:matscale(self.scale.x, self.scale.y)

if self.occluded then
	print('!!! WARNING !!! HOW DID ROOT GET CLIPPED?')
end

	self.root = self

	self.contentBBox:empty()
	for i,ch in ipairs(self.children) do
		self.contentBBox:stretchVec(ch.pos)
		self.contentBBox:stretchComp(ch.pos.x + ch.size.x, ch.pos.y + ch.size.y)
	end

	for _,ch in ipairs(self.childrenInOrder) do
		ch:drawRecurse(self)
	end

	app.ram.modelMat:copy(self.modelMatPush)
	app:onModelMatChange()

	app:setClipRect(0, 0, clipMax, clipMax)
	app:matMenuReset()


	--[[
	hmm...
	if we mouseover then we want tooltip to appear...
	if we tab to a widget then we want its tooltip to appear ...
	... at least until we move the mouse again,
		then we want the mouse to take precedence ...
	maybe I need a 'tooltipWidget' field for owner, that is assigned upon mouseover / focus ...
	but I would need to only set it if it has a valid tooltip property ...

	if we had hovered over this then clear it
	also if we had changed tooltipSrc via tabindex then we'd want to clear it
	but we won't want to clear tooltipSrc if we had just assigned it via mousemove this update ...
	... hmm ...
	maybe we should just clear it every frame? or nah?

	focusin will trigger on setfocus with bubble
	 (but not on mouseover)
	--]]
	owner.tooltipSrc = nil

	self:update()

	local tooltipSrc = owner.tooltipSrc
	if tooltipSrc then
		-- ram mousePos is relative to matMenuReset()'s matrices
		-- this will be the root-level modelMatPush
		-- so handle this outside of draw
		-- ... or pass mousePos down through draw and constantly inverse-apply matrix transforms to it it as you go ...
		local mousePixelX, mousePixelY = app.ram.mousePos:unpack()
		local mouseX, mouseY = app:invTransform(mousePixelX, mousePixelY)

		local tooltip
		if type(tooltipSrc.tooltip) == 'string' then
			tooltip = tooltipSrc.tooltip
		elseif type(tooltipSrc.tooltip) == 'function' then
			tooltip = tooltipSrc:tooltip()
		elseif tooltip ~= nil then
			error("idk how to handle tooltip")
		end

		if tooltip then
			owner:setTooltip(tooltip, mouseX + 12, mouseY - 12, 12, 6)
		end
	end

	gl.glDisable(gl.GL_DEPTH_TEST)
end


--[[
this will call all hierarchy with a member functions
	args are (self, bubbleIn=true/bubbleOut=false, event-wrapping-sdlEvent, ...)
--]]
function UIRoot:bubbleCallback(o, fieldBubbleIn, fieldBubbleOut, e, ...)
	local ancestry = table()
	--ancestry:cleari()

	while o do
		ancestry:insert(1, o)
		o = o.parent
	end

	-- bubble-in
	if fieldBubbleIn then
		for i,o in ipairs(ancestry) do
			local f = o[fieldBubbleIn]
			if f then
				f(o, e, ...)
				if e and e.stopPropagationValue then return end
			end
		end
	end

	-- bubble-out
	if fieldBubbleOut then
		for i=#ancestry,1,-1 do
			local o = ancestry[i]
			local f = o[fieldBubbleOut]
			if f then
				f(o, e, ...)
				if e and e.stopPropagationValue then return end
			end
		end
	end
end

-- hmm should I move all this into UI:event()?
function UIRoot:rootEvent(sdlEvent, handleUIEvent)
	local owner = self.owner
	local app = owner.app
	local event = UIEvent{
		sdl = sdlEvent,
	}

	app:matMenuReset()	-- so mouse coord transforms work

	if sdlEvent.type == sdl.SDL_EVENT_MOUSE_MOTION then
		if self.widgetUnderMouse then
			event.type = 'mousemove'
			self:bubbleCallback(self.widgetUnderMouse, 'onMouseMove_bubbleIn', 'onMouseMove', event)
		end

		local newWidgetUnderMouse
		local mx, my = sdlEvent.motion.x, sdlEvent.motion.y
		local mousepos = vec2d(mx, my)
		for i=#self.allWidgetsInOrder,1,-1 do
			local ch = self.allWidgetsInOrder[i]
			if ch.visibility ~= 'hidden'	-- hidden prevents mouseover events?
			and not ch.occluded
			and ch.ssbbox:contains(mousepos)
			then
				newWidgetUnderMouse = ch
				break
			end
		end

		-- mouseenter and mouseleave do not bubble
		if newWidgetUnderMouse ~= self.widgetUnderMouse then
			if self.widgetUnderMouse then
				-- i'm doing this separately so that stopPropagation doesn't stop it...
				self:bubbleCallback(self.widgetUnderMouse, 'onMouseOut_bubbleIn_clearMouseOver')

				event.type = 'mouseout'
				self:bubbleCallback(self.widgetUnderMouse, 'onMouseOut_bubbleIn', 'onMouseOut', event)

				-- put this in onMouseLeave?
				self.widgetUnderMouse.isHovered = nil

				-- when to reuse and when not to...
				event.type = 'mouseleave'
				self.widgetUnderMouse:onMouseLeave(event)
			end
			self.widgetUnderMouse = newWidgetUnderMouse
			if self.widgetUnderMouse then
				-- i'm doing this separately so that stopPropagation doesn't stop it...
				self:bubbleCallback(self.widgetUnderMouse, 'onMouseOver_bubbleIn_setMouseOver')

				event.type = 'mouseover'
				self:bubbleCallback(self.widgetUnderMouse, 'onMouseOver_bubbleIn', 'onMouseOver', event)

				self.widgetUnderMouse.isHovered = true
				event.type = 'mouseenter'
				self.widgetUnderMouse:onMouseEnter(event)

				-- extra movement into the new event
				event.type = 'mousemove'
				self:bubbleCallback(self.widgetUnderMouse, 'onMouseMove_bubbleIn', 'onMouseMove', event)
			end
		end
	elseif sdlEvent.type == sdl.SDL_EVENT_MOUSE_BUTTON_DOWN then
		event.type = 'mousedown'
		self:bubbleCallback(self.widgetUnderMouse, 'onMouseDown_bubbleIn', 'onMouseDown', event)
	elseif sdlEvent.type == sdl.SDL_EVENT_MOUSE_BUTTON_UP then

		if self.widgetUnderMouse
		and self.widgetUnderMouse.mouseDownOnThis
		then
			event.type = 'click'
			self:bubbleCallback(self.widgetUnderMouse, 'onClick_bubbleIn', 'onClick', event)

			-- focus doesn't bubble
			self:setFocusWidget(self.widgetUnderMouse, event)
		end

		-- clears .mouseDownOnThis
		event.type = 'mouseup'
		self:bubbleCallback(self.widgetUnderMouse, 'onMouseUp_bubbleIn', 'onMouseUp', event)
	elseif sdlEvent.type == sdl.SDL_EVENT_MOUSE_WHEEL then
		event.type = 'wheel'
		self:bubbleCallback(self.widgetUnderMouse, 'onWheel_bubbleIn', 'onWheel', event)
	end

	if self.activeElement then
		if sdlEvent.type == sdl.SDL_EVENT_KEY_DOWN then
			event.type = 'keydown'
			self:bubbleCallback(self.activeElement, 'onKeyDown_bubbleIn', 'onKeyDown', event)
		elseif sdlEvent.type == sdl.SDL_EVENT_KEY_UP  then
			event.type = 'keyup'
			self:bubbleCallback(self.activeElement, 'onKeyUp_bubbleIn', 'onKeyUp', event)
		end
	end

	--[[
	preventDefault() prevents default behavior, i.e.
	- stops tabbing
	it doesn't prevent propagation of bubbling of events
	so there is a line drawn between "default behavior" and "default events"
	--]]
	if not event.preventDefaultValue then

		--[[ is it just my controllers that register dpad as axis motion?
		-- or do they all?
		if (sdlEvent.type == sdl.SDL_EVENT_GAMEPAD_BUTTON_DOWN
			and sdlEvent.gbutton.button == sdl.SDL_GAMEPAD_BUTTON_DPAD_UP)
		--]]
		-- [[
		if (sdlEvent.type == sdl.SDL_EVENT_GAMEPAD_AXIS_MOTION
			and sdlEvent.gaxis.axis == 1
			and sdlEvent.gaxis.value < -10000)
		--]]
		or (sdlEvent.type == sdl.SDL_EVENT_KEY_DOWN
		and sdlEvent.key.key == sdl.SDLK_UP)
		--or app:btnp'up'	-- should I use the user-configured up/down here too? meh?
		then
			owner.menuTabIndex = owner.menuTabIndex - 1
			if owner.menuTabCounter and owner.menuTabCounter > 0 then
				owner.menuTabIndex = owner.menuTabIndex % owner.menuTabCounter
			else
				owner.menuTabIndex = 0
			end
			local w = owner.widgetForTabIndex[owner.menuTabIndex]
			if w then owner.uiRoot:setFocusWidget(w, event) end
			return true
		end

		--[[
		if (sdlEvent.type == sdl.SDL_EVENT_GAMEPAD_BUTTON_DOWN
			and sdlEvent.gbutton.button == sdl.SDL_GAMEPAD_BUTTON_DPAD_DOWN)
		--]]
		-- [[
		if (sdlEvent.type == sdl.SDL_EVENT_GAMEPAD_AXIS_MOTION
			and sdlEvent.gaxis.axis == 1
			and sdlEvent.gaxis.value > 10000)
		--]]
		or (sdlEvent.type == sdl.SDL_EVENT_KEY_DOWN
		and sdlEvent.key.key == sdl.SDLK_DOWN)
		then
			owner.menuTabIndex = owner.menuTabIndex + 1
			if owner.menuTabCounter and owner.menuTabCounter > 0 then
				owner.menuTabIndex = owner.menuTabIndex % owner.menuTabCounter
			else
				owner.menuTabIndex = 0
			end
			local w = owner.widgetForTabIndex[owner.menuTabIndex]
			if w then owner.uiRoot:setFocusWidget(w, event) end
			return true
		end

		-- I'm switching to a gui scenegraph
		-- so now tabbing is broken
		-- so convert everything to the gui scenegraph to fix it.
		-- [[
		-- TODO this is blocking 'return's in the text editors in the menu ...
		-- tempting to switch all ui controls over to :event()'s
		-- tempting to just use a tree based ui ... and give them event-capturing and bubble in and out and everything
		if (sdlEvent.type == sdl.SDL_EVENT_GAMEPAD_BUTTON_DOWN and sdlEvent.gbutton.button == sdl.SDL_GAMEPAD_BUTTON_SOUTH)
		or (sdlEvent.type == sdl.SDL_EVENT_KEY_DOWN and sdlEvent.key.key == sdl.SDLK_RETURN)
		-- TODO or the sdl event matches with the input controller's "ok" button (a or b)
		then
			local w = owner.widgetForTabIndex[owner.menuTabIndex]
			-- TODO some day this will need to be an event object like in UIRoot:rootEvent
			if w then w:onClick(UIEvent{
				type = 'click',
			}) end
			return true
		end
		--]]

	end

	-- TODO check this more often?
	-- TODO TODO stopPropagation proly only cancels bubbling right?
	if event.stopPropagationValue then return end

	-- ui events:
	return self:event(sdlEvent)
end

-- works with the new UI scenegraph:
-- should go in whatever root-level for the final ui design
function UIRoot:setFocusWidget(widget, event, ...)
	-- can you re-focus the same widget?
	if self.activeElement == widget then return end

	event = event or UIEvent()
	if self.activeElement then
		event.type = 'focusout'
		self:bubbleCallback(self.activeElement, 'onFocusOut_bubbleIn', 'onFocusOut', event, ...)

		event.type = 'blur'
		self.activeElement:onBlur(event, ...)
	end

	self.activeElement = widget

	if self.activeElement then
		-- see if widget's screen-space is out of bounds
		-- if so, scroll parent so it is in bounds
		-- TODO consider scale?
		if self.overflow == 'scroll' then
			local viewPadding = 10
			local app = self.owner.app
			-- which to use ...
			local container = self	-- has .scrollOffset
			--local container = widget.parent
			if widget.ssbbox.min.x < 0 then
				container.scrollOffset.x = container.scrollOffset.x - (widget.ssbbox.min.x + viewPadding)
			end
			if widget.ssbbox.min.y < 0 then
				container.scrollOffset.y = container.scrollOffset.y - (widget.ssbbox.min.y + viewPadding)
			end
			if widget.ssbbox.max.x >= app.width then
				container.scrollOffset.x = container.scrollOffset.x - (widget.ssbbox.max.x - app.width + viewPadding)
			end
			if widget.ssbbox.max.y >= app.height then
				container.scrollOffset.y = container.scrollOffset.y - (widget.ssbbox.max.y - app.height + viewPadding)
			end
		end

		event.type = 'focusin'
		self:bubbleCallback(self.activeElement, 'onFocusIn_bubbleIn', 'onFocusIn', event, ...)

		event.type = 'focus'
		self.activeElement:onFocus(event, ...)
	end
end

return UIRoot
