local range = require 'ext.range'

local pts = range(5):mapi(||{
	x=math.random(0,5),
	y=math.random(0,5),
	vx=math.random()*2-1,
	vy=math.random()*2-1,
})

local dt = 1
local m = 0
local modes = range(0,49):append{255}

update=||do
	--cls()
	--[[ wait what? why is pset/poke framebuffer-flipped?
	-- since when did I decide to have framebuffer coorinates lower-left origin instead of upper-left?
	-- but let's roll with that
	-- why is the default proj mat setup to be for upper-left origin?
	matident(0)
	matident(1)
	matident(2)
	local w, h = peekw(ramaddr'screenWidth'), peekw(ramaddr'screenHeight')
	matident(2)
	matortho(0, w, 0, h)
	--]]

	local x, y = mouse()
	local bl = key'mouse_left'
	if keyp'mouse_left' then
		m += 1
		m %= #modes
		mode(modes[m+1])
	elseif keyp'mouse_right' then
		m -= 1
		m %= #modes
		mode(modes[m+1])
	end
	text(string.char(159), x, y)
	text('mode '..modes[m+1], x - 8, y + 8)

	local minx, miny = math.huge, math.huge
	local maxx, maxy = -math.huge, -math.huge
	local w, h = peekw(ramaddr'screenWidth'), peekw(ramaddr'screenHeight')
	for _,p in ipairs(pts) do
		p.x += p.vx * dt
		p.y += p.vy * dt
		if p.x < 0 then
			p.x = 0
			p.vx = math.abs(p.vx)
			p.vy = math.random()*2-1
		elseif p.x >= w then
			p.x = w-1
			p.vx = -math.abs(p.vx)
			p.vy = math.random()*2-1
		end
		if p.y < 0 then
			p.y = 0
			p.vy = math.abs(p.vy)
			p.vx = math.random()*2-1
		elseif p.y >= h then
			p.y = h-1
			p.vy = -math.abs(p.vy)
			p.vx = math.random()*2-1
		end
		local ix = math.floor(p.x)
		local iy = math.floor(p.y)
		minx = math.min(minx, ix)
		miny = math.min(miny, iy)
		maxx = math.max(maxx, ix)
		maxy = math.max(maxy, iy)
	end
	-- rect y is flipped...
	--rectb(minx, miny, maxx-minx+1, maxy-miny+1, 13)
	for _,p in ipairs(pts) do
		local ix = math.floor(p.x)
		local iy = math.floor(p.y)

		-- wait did I alreayd flip my framebuffer?
		-- low coords are in the lower-left corner...
		-- lol yup
		--$ git show --oneline -s cdbb1db
		--cdbb1db oops, i flipped the framebuffer address space row order ... meh.
		pokew((ix + w * (peekw(ramaddr'screenWidth')-1 - iy)) << 1, 0x1f << 11)

		pset(ix, iy, 0x1f)	-- 565 I guess?

		-- and this by default is upper-left origin (unless you matortho(0,w,0,h))
		rect(ix, iy, 1, 1, 7)
	end
end
