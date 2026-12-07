x,y=0,0
tx,ty=0,0
tw,th=1,1
update=||do
	cls()
	text(table{tx,ty,tw,th}:concat',')
	tilemap(tx,ty,tw,th,x,y,0,true)
	if btn'up' then y-=1 end
	if btn'down' then y+=1 end
	if btn'left' then x-=1 end
	if btn'right' then x+=1 end
	local d = (btn'l' or btn'r') and -1 or 1
	if btnp'a' then tx+=d end
	if btnp'b' then ty+=d end
	if btnp'x' then tw+=d end
	if btnp'y' then th+=d end
end