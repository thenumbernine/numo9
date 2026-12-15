#!/usr/bin/env luajit
--[[
n9a - achive/unarchive n9 files

n9a x file.n9 = extract archive file.n9 to file/
n9a a file.n9 = pack directory file/ to file.n9
n9a r file.n9 = pack and run
--]]
local ffi = require 'ffi'
local math = require 'ext.math'
local table = require 'ext.table'
local range = require 'ext.range'
local path = require 'ext.path'
local os = require 'ext.os'
local tolua = require 'ext.tolua'
local fromlua = require 'ext.fromlua'
local timer = require 'ext.timer'
local op = require 'ext.op'
local string = require 'ext.string'
local assert = require 'ext.assert'
local vector = require 'stl.vector-lua'
local LuaFixedParser = require 'langfix.parser'
local LuaFixedEnv = require 'langfix.env'
local Image = require 'image'
local AudioWAV = require 'audio.io.wav'

-- record working dir
local rundir = assert(path:cwd())

-- chdir to the script location (or do that before requiring everything to prevent local dir overrides...)
-- so that we can require the numo9.* correctly
assert(path(arg[0]):getdir():cd())

local numo9_video = require 'numo9.video'
local rgba5551_to_rgba8888_4ch = numo9_video.rgba5551_to_rgba8888_4ch
local rgba8888_4ch_to_5551 = numo9_video.rgba8888_4ch_to_5551
local resetPalette = numo9_video.resetPalette
local resetFont = numo9_video.resetFont

local numo9_archive = require 'numo9.archive'
local blobStrWithSigToCartImage = numo9_archive.blobStrWithSigToCartImage
local cartImageToBlobStrWithSig = numo9_archive.cartImageToBlobStrWithSig
local cartImageToBlobs = numo9_archive.cartImageToBlobs
local blobsToCartImage = numo9_archive.blobsToCartImage

local numo9_rom = require 'numo9.rom'
local deltaCompress = numo9_rom.deltaCompress
local spriteSheetSize = numo9_rom.spriteSheetSize
local tilemapSize = numo9_rom.tilemapSize
local audioOutChannels = numo9_rom.audioOutChannels
local audioMixChannels = numo9_rom.audioMixChannels -- TODO names ... channels for mixing vs output channels L R for stereo
local audioSampleType = numo9_rom.audioSampleType
local audioSampleRate = numo9_rom.audioSampleRate
local audioAllMixChannelsInBytes = numo9_rom.audioAllMixChannelsInBytes

local numo9_blobs = require 'numo9.blobs'
local blobClassForName = numo9_blobs.blobClassForName
local BlobSet = numo9_blobs.BlobSet
local BlobCode = blobClassForName.code
local BlobPalette = blobClassForName.palette
local BlobFont = blobClassForName.font
local BlobSFX = blobClassForName.sfx

-- special hack for n9a, tell the blob classes to skip GPU resource allocation
-- why?  no problem in Linux or OSX, but in Windows it will poop itself if you try to touch OpenGL before GL context initialization
require 'numo9.blob.voxelmap'.skipGPU = true
require 'numo9.blob.voxcolormap'.skipGPU = true



local int8_t = ffi.typeof'int8_t'
local uint8_t = ffi.typeof'uint8_t'
local uint8_t_p = ffi.typeof'uint8_t*'
local int16_t = ffi.typeof'int16_t'
local uint16_t_1 = ffi.typeof'uint16_t[1]'
local uint16_t_p = ffi.typeof'uint16_t*'
local audioSampleArrType = ffi.typeof('$[?]', audioSampleType)
local audioSamplePtrType = ffi.typeof('$*', audioSampleType)
local Numo9Channel = ffi.typeof'Numo9Channel'
local Numo9Channel_arr = ffi.typeof'Numo9Channel[?]'


-- freq is pitch=0 <=> C0, pitch=63 <=> D#5 ... lots of inaudible low notes, not many high ones ...
-- A4=440hz, so A[-1]=13.75hz, so C0 is 3 half-steps higher than A[-1] = 2^(3/12) * 13.75 = 16.351597831287 hz ...
local chromastep = 2^(1/12)

--local C0freq = 13.75 * chromastep^3
-- https://en.wikipedia.org/wiki/Scientific_pitch_notation
-- says C0 used to be 16 but is now 16.35160...
-- but wait
-- by ear it sounds like what Pico8 says is C0 is really C2
-- so octave goes up 2 ...
-- fwiw tic80's octaves sound one off to me ...
local C0freq = 13.75 * chromastep^3 * 4	-- x 2^2 for two octaves dif between pico8's octave indexes and standard pitch notation's octave-indexes

-- generate one note worth of each wavefunction
-- each will be an array of sampleType sized sampleFramesPerNoteBase	- so it's single-channeled
-- make the freq such that a single wave fits in a single note
--local waveformFreq = 1 / (sampleFrameInSeconds * sampleFramesPerNoteBase) -- = 1/sampleFramesPerNoteBase ~ 120.49180327869
-- would it be good to pick a frequency high enough that pitch-adjuster could slow down lower to any freq ?
--local waveformFreq = 22050 / 183 * 8	-- any higher and it sounds bad
local waveformFreq = 220 * chromastep^3 * 4	-- C4 , middle C ... or C6, raise the pitch a bit due to my pitch-freq-scale being a uint16_t and 0x1000 being 1:1

local function getbasepath(fn)
	local n9path = path(fn)
	local basepath, ext = n9path:getext()
	if ext == 'n9' then return basepath end
	if ext ~= 'png' then error("got an unknown ext for "..tostring(fn)) end
	-- .png?  try again ...
	basepath, ext = basepath:getext()
	if ext == 'n9' then return basepath end
	error("got an unknown ext for "..tostring(fn))
end

-- assumes 'palette' is a Lua table -- the kind that are used in Image's .palette fields
local function savePal(palette, outfn)
	Image(16, 16, 4, uint8_t, range(0,16*16*4-1):mapi(function(i)
		return palette[(i >> 2)+1][(i & 3)+1]
	end)):save(tostring(outfn))
end

local cmd, fn = ...
assert(cmd and fn, "expected: `n9a.lua cmd filename`")

-- should probably use the same lib as numo9 uses for its compression/saving ...
if cmd == 'l' then		-- list cart blobs
	local n9path = rundir/fn
	local blobs = cartImageToBlobs((assert(n9path:read())))
	for _,blobClassName in ipairs(table.keys(blobs):sort()) do
		local blobsForType = blobs[blobClassName]
		for blobIndexPlusOne,blob in ipairs(blobsForType) do
			local blobIndex = blobIndexPlusOne-1
			local dstfn = blob:getFileName(blobIndex)
			io.write(tostring(dstfn))
			-- TODO get console width, and \t vs \n accordingly
			-- in fact TODO determine column widths
			io.write'\t'
		end
	end
	print()

elseif cmd == 'xf' then	-- extract-single
	local blobfn, destfn = select(3, ...)
	assert(blobfn, "expected n9a.lua xf cart.n9 blob")

	local basename, ext = path(blobfn):getext()
	basename = assert.index(basename, 'path')
	local blobClassName, blobIndex = basename:match'^(.-)(%d+)$'
	assert(blobClassName, "got a request for a resource that I couldn't match: "..tostring(blobfn))
	if blobIndex == '' then
		blobIndex = 0
	else
		blobIndex = assert(tonumber(blobIndex), "got bad blobIndex "..blobIndex)
	end

	local n9path = rundir/fn
	local blobs = cartImageToBlobs((assert(n9path:read())))
	local blobsForType = assert.index(blobs, blobClassName)
	local blob = assert.index(blobsForType, blobIndex+1)

	-- allow metainfo to say what sheet gets what palette
	local mainCodeBlob = blobs.code[1]
	local metainfo = mainCodeBlob and mainCodeBlob:getMetaInfo()
	local paletteForSheet = metainfo and metainfo['archive.paletteForSheet']
	if paletteForSheet then
		paletteForSheet = op.land(pcall(fromlua, paletteForSheet))
		if type(paletteForSheet) ~= 'table' then
			paletteForSheet = nil
		end
	end

	-- metainfo what sheet gets what palette
	local paletteIndex = 0
	if blobClassName == 'sheet'
	and paletteForSheet
	then
		paletteIndex = paletteForSheet[blobIndexPlusOne] or 0
	end

	-- if not destfn then fill out default
	if destfn then
		destfn = path(destfn)
	else
		destfn = getbasepath(n9path)/blob:getFileName(blobIndex)
	end

	blob:saveFile(
		destfn,
		blobIndex,
		blobs,
		-- 4th arg is only used by sheet blobs for palette index:
		paletteIndex
	)

elseif cmd == 'x' then	-- extract-all

	local n9path = rundir/fn
	local basepath = getbasepath(n9path)

	assert(n9path:exists(), tostring(fn).." doesn't exist")
	basepath:mkdir()
	assert(basepath:isdir())

	print'loading cart...'
	local blobs = cartImageToBlobs((assert(n9path:read())))
	assert.type(blobs, 'table')

	-- allow metainfo to say what sheet gets what palette
	local mainCodeBlob = blobs.code[1]
	local metainfo = mainCodeBlob and mainCodeBlob:getMetaInfo()
	local paletteForSheet = metainfo and metainfo['archive.paletteForSheet']
	if paletteForSheet then
		paletteForSheet = op.land(pcall(fromlua, paletteForSheet))
		if type(paletteForSheet) ~= 'table' then
			paletteForSheet = nil
		end
	end

	for _,blobClassName in ipairs(table.keys(blobs):sort()) do
		local blobsForType = blobs[blobClassName]
		for blobIndexPlusOne,blob in ipairs(blobsForType) do
			local blobIndex = blobIndexPlusOne-1

			-- metainfo what sheet gets what palette
			local paletteIndex = 0
			if blobClassName == 'sheet'
			and paletteForSheet
			then
				paletteIndex = paletteForSheet[blobIndexPlusOne] or 0
			end

			blob:saveFile(
				basepath(blob:getFileName(blobIndex)),
				blobIndex,
				blobs,
				-- 4th arg is only used by sheet blobs for palette index:
				paletteIndex
			)
		end
	end

	-- now if any blobs had a filename, move their file into the filename location
	for iPlus1,codeBlob in ipairs(blobs.code) do
		local metainfo = codeBlob:getMetaInfo()
		if metainfo.filename then
			local i = iPlus1-1
			local srcpath = basepath/('code'..(i==0 and '' or i)..'.lua')
			local dstpath = basepath/'src'/metainfo.filename
			dstpath:getdir():mkdir(true)
			srcpath:move(dstpath)
		end
	end

elseif cmd == 'a' or cmd == 'r' then

	local n9path = rundir/fn
	local basepath = getbasepath(n9path)

	assert(basepath:isdir(), "couldn't find resource directory "..basepath)

	local blobs = BlobSet()
	for _,blobClassName in ipairs(table.keys(blobClassForName):sort()) do
		local blobClass = blobClassForName[blobClassName]
		for blobIndex=0,math.huge do
			local filepath = basepath/blobClass:getFileName(blobIndex)
			if not filepath:exists() then break end
--DEBUG:print('loading blob #'..blobIndex..' type='..blobClassName..' from file="'..filepath..'"')
			assert(xpcall(function()
				blobs[blobClassName]:insert(blobClass:loadFile(filepath, basepath, blobIndex))
			end, function(err)
				return filepath..':\n'..err..'\n'..debug.traceback()
			end))
		end
	end

	-- also add src/*.lua files
	local srcdir = basepath/'src'
	if srcdir:exists() then
		local srcdirwithslash = srcdir.path..'/'
		for fn in srcdir:rdir() do
			-- TODO that a:rel(b) path function...
			assert.eq(fn.path:sub(1,#srcdirwithslash), srcdirwithslash)
			local relfn = path((fn.path:sub(#srcdirwithslash+1)))

			local basefn, ext = relfn:getext()
			if ext == 'lua' or ext == 'rua' then	-- I'm switching to .rua since it's technically not .lua language ...
				local code = assert(fn:read())
				code = '-- filename = '..relfn..'\n'..code
				local codeBlob = BlobCode(code)
--DEBUG:print('adding src/ file', fn, 'rel', relfn)
				blobs.code:insert(codeBlob)
			end
		end
	end

	-- now search for require()'s with literal strings, verify that the require doesn't pull from the cart dir, and check if it pulls from numo9/include/* instead ...
	do
		local requireSet = {}
		-- cache meta-info per-blob
		-- hmm TODO this always?
		for _,codeBlob in ipairs(blobs.code) do
			-- refresh the .metainfo
			-- build a lookup of codeBlob.metainfo.filename -> codeBlob for the require() function
			local metainfo = codeBlob:getMetaInfo()
			if metainfo.filename then
				requireSet[metainfo.filename] = codeBlob
			end
		end

		-- loosely based on dist/build-distinfo.rua
		local cpath = table.concat({
			-- search cart dir first
			(basepath/'src/?.lua').path,
			(basepath/'src/?.rua').path,
			-- search include next
			'include/?.lua',
			'include/?.rua',
		}, ';')

		-- recursive search parse tree for require()'s
		local function search(x)
			for k,v in pairs(x) do
				if type(v) == 'table'
				and k ~= 'parent'	-- TODO need a list of child keys
				and k ~= 'parser'
				then
					if v.type == 'call'
					and v.func.type == 'var'
					and v.func.name == 'require'
					and v.args[1].type == 'string'
					then
						-- TODO maybe if the require is inside a `pcall(require, somewhere)` then mark it as optional...
						local req = v.args[1].value
						do -- if not builtinReqs[req] then
--DEBUG:print('searching for require', req)
							-- search require
							-- see if it's in the cart archive path or the include path
							local fn = package.searchpath(req, cpath)
							if not fn then
								error("found require "..req.." but didn't find the file it went with")
							end
							local include = 'include/'
							if fn:sub(1,#include) == include then
								local relfn = fn:sub(#include+1)
								if not requireSet[relfn] then
--DEBUG:print('adding required', req, 'full fn', fn, 'relfn', relfn)
									-- if it's an include file then now we have to package this include file extra
									requireSet[relfn] = true

									local code = path(fn):read() or error("adding code blob for require'd "..req.." include/ file "..fn.." and I failed to read it")
									code = '-- filename = '..relfn..'\n'..code
									blobs.code:insert(BlobCode(code))
								end
							end
						end
					end
					search(v)
				end
			end
		end

		local parser = LuaFixedParser()

		local i = 1
		while i <= #blobs.code do
			local codeBlob = blobs.code[i]
			local code = codeBlob:toBinStr()
			local success, msg = parser:setData(code)
			if not success then
				io.stderr:write('WARNING - failed to parse '..tostring(codeBlob:getMetaInfo().filename)..': '..msg..'\n')
			else
				local tree = parser.tree
				search(tree, true)
			end

			i = i + 1
		end
	end

	if #blobs.palette == 0 then
		-- TODO resetGFX flag for n9a to do this anyways
		-- if palette.png doens't exist then load the default at least
		local blob = BlobPalette()
		resetPalette(blob:getPtr())
		blobs.palette:insert(blob)
	end
	if #blobs.font == 0 then
		local blob = BlobFont()
		resetFont(blob:getPtr())
		blobs.font:insert(blob)
	end

	-- load sfx into audio memory
	-- if there's no audio waveforms then add the defaults
	-- i'm tempted to do this always for the first 10 waveforms, but there's always the scenario where someone has just 1 waveform and a bunch of music data and fills the ARAM, and then adding the other 9 waveforms overflows ARAM ...
	do
		local amplMax, amplZero = 32767, 0
		local function sinewave(t)
			return math.sin(t * 2 * math.pi)
		end
		local function trianglewave(t)
			--t = t + .5		-- why the buzzing noise ...
			--t = t + .25
			--return -(math.abs(t - math.floor(t + .5)) * 4 - 1)
			return math.abs(math.floor(t + .5) - t) * 4 - 1
		end
		local function sawwave(t)
			return (t % 1) * 2 - 1
		end
		local function tiltedsawwave(t)
			t = t % 1
			return math.min(
				t  / (3 / 4),	-- 3:4 is our ratio of tilt lhs to rhs
				(1 - t) * 4
			) * 2 - 1
		end
		local function squarewave(t)
			t = t % 1
			return t > .5 and 1 or -1
			--return (2 * math.floor(t) - math.floor(2 * t)) * 2 + 1
		end
		local function pulsewave(t)
			t = t % 1
			return t > .75 and 1 or -1

		end
		local function organwave(t)
			return (sinewave(t) + sinewave(2*t) + sinewave(.5*t))/3
		end
		local function noisewave(t)
			-- too random <-> too high-pitched?  needs to be spectral noise at a certain frequency?
			--return math.random() * 2 - 1
			return sinewave(t)
		end
		local function phaserwave(t)
			return sinewave(t) * .75 + sinewave(3*t) * .25
		end
		--]]
		local wavefuncs = table{
			trianglewave,
			sawwave,
			tiltedsawwave,
			squarewave,
			pulsewave,
			organwave,
			noisewave,
			phaserwave,
		}

		for i,f in ipairs(wavefuncs) do
			if not blobs.sfx[i] then
--DEBUG:print('creating default sfx '..i..' blob')
				local len = math.ceil(audioSampleRate / waveformFreq * 2)
				local data = audioSampleArrType(len)
				local p = ffi.cast(audioSamplePtrType, data)
				local tf = 0	-- time x frequency
				for j=0,len-1 do
					p[0] = math.round(f(tf) * amplMax * .5) + amplZero
					tf = tf + waveformFreq / audioSampleRate
					p = p + 1
				end
				assert.eq(p, data + len)
				-- build a AudioWAV here
				local datastr = ffi.string(data, ffi.sizeof(audioSampleType) * len)
				blobs.sfx[i] = BlobSFX:loadWav{
					ctype = audioSampleType,
					channels = 1,
					data = datastr,
					size = #datastr,
					freq = audioSampleRate,
				}
			end
		end
	end

	for i=3,select('#', ...) do
		local extra = select(i, ...)
		if extra == 'resetFont' then
			print'resetting font...'
			resetFont(blobs.font[1]:getPtr())
		end
		if extra == 'resetPal' then
			--print'!!! creating default palette blob !!!'
			--resetPalette(bank)
		end
	end

	timer('compiling/transpiling code', function()
		-- ok I am getting tired of my transpile load time
		-- so I came up with a fix
		-- optional save transpiled code or save bytecode
		-- maybe I shouldn't let the normies save bytecode, or they will do it to try to "protect their intellectual property"
		local mainCodeBlob = blobs.code[1]
		if mainCodeBlob then
			local masterMetaInfo = mainCodeBlob:getMetaInfo()

			-- TODO this is duplicated in numo9/app.lua:
			for blobIndexPlus1,codeBlob in ipairs(blobs.code) do
				local blobMetaInfo = codeBlob:getMetaInfo()
				local codeBlobFormat = blobMetaInfo.codeBlobFormat or masterMetaInfo.codeBlobFormat or 'langfix-lua'
				local codeUnarchivedFormat = blobMetaInfo.codeUnarchivedFormat or masterMetaInfo.codeUnarchivedFormat or 'langfix-lua'

--DEBUG:print('codeBlob', blobIndexPlus1-1, blobMetaInfo.filename, codeUnarchivedFormat, '->', codeBlobFormat)

				if codeBlobFormat == 'langfix-lua' then
					-- nothing
				elseif codeBlobFormat == 'plain-lua'
				or codeBlobFormat == 'binary-lua'
				then
					local code = codeBlob:toBinStr()

					if codeUnarchivedFormat ~= 'plain-lua' then
						local loadenv = setmetatable({
							package = {
								searchpath = package.searchpath,
								searchers = table(package.searchers or package.loaders):setmetatable(nil),
								path = package.path,
								cpath = package.cpath,
								loaded = {},
							},
							--require = require,
						}, {
							__index = _G,
						})
						local langfixState = LuaFixedEnv(loadenv)
						local langfix = loadenv.langfix
						code, msg = langfix.luaToFixed(code)
						if not code then
							local parts = table()
							parts:insert('code blob #'..(blobIndexPlus1-1))
							if blobMetaInfo.filename then
								parts:insert(('file %q'):format(blobMetaInfo.filename))
							end
							parts:insert(msg)
							error(parts:concat', ')
						end
					end

					if codeBlobFormat == 'binary-lua' then
						code = string.dump((assert(load(code))))
					end

					-- re-append the meta-info for the next read:
					local metakv = table()
					for k,v in pairs(blobMetaInfo) do
						metakv:insert('-- '..k..' = '..v)
					end
					code = metakv:concat'\n'..'\n\n'..code

					codeBlob.vec:resize(#code)
					ffi.copy(codeBlob.vec.v, code, #code)
				else
					error("I got codeBlobFormat but it was an unknown value: "..tolua(codeBlobFormat))
				end
			end
		end
	end)

	local labelImage
	pcall(function()
		labelImage = Image(basepath'label.png'.path)
	end)

	print'saving cart...'
	assert((rundir/fn):write(blobsToCartImage(blobs, labelImage)))
	print'...done saving cart'

	if cmd == 'r' then
		print('running from', path:cwd())
		print('running file', n9path)
		assert(os.execute('luajit run.lua -nosplash "'..fn..'"'))
	end

elseif cmd == 'n9tobin' then

	local n9path = rundir/fn
	local basepath = getbasepath(n9path)
	local binpath = n9path:setext'bin'

	local blobsAsStrWithSig = assert(cartImageToBlobStrWithSig(
		(assert(n9path:read()))
	))
	assert(binpath:write(blobsAsStrWithSig))

elseif cmd == 'binton9' then

	local n9path = rundir/fn
	local basepath = getbasepath(n9path)
	local binpath = n9path:setext'bin'

	local blobsAsStrWithSig = assert(binpath:read())

	assert(n9path:write(
		(assert(blobStrWithSigToCartImage(blobsAsStrWithSig)))
	))

-- TODO make this auto-detect 'x' and 'r' based on extension
elseif cmd == 'p8' or cmd == 'p8run' then

	--[[
	pico8 conversion needs ...
	- memcpy and reload rely on two copies of the ROM being addressable:
		one as RW and one as RO mem.  I haven't got this just yet, I only have the one copy in RAM accessible at a time apart from my load() function.
	- players > 1
	- menu system
	- text stuff
	- proper pico8-lua language parser
	--]]

	local p8path = rundir/fn
	-- TODO this above to make sure 'basepath' is always local?
	-- or TODO here as well always put basepath in the input folder
	local baseNameAndDir, ext = p8path:getext()
	assert.eq(ext, 'p8')
	local basepath = select(2, baseNameAndDir:getdir())
	local origname = basepath.path
	basepath.path = basepath.path..'_p8'
	basepath:mkdir()
	assert(basepath:isdir())

	local data = assert(p8path:read())
	local lines = string.split(data,'\n')
	assert(lines:remove(1):match('^'..string.patescape'pico-8 cartridge'))
	assert(lines:remove(1):match'^version')

	-- sections...
	local sectionLine = {}
	--[[ search for preselected section labels
	for _,name in ipairs{'lua', 'gfx','label','gff','map','sfx','music'} do
		sectionLine[name] = lines:find('__'..name..'__')
	end
	--]]
	-- [[ assume any __xxx__ line is a section label
	for i,line in ipairs(lines) do
		local name = line:match'^__(.*)__$'
		if name then
			sectionLine[name] = i
		end
	end
	--]]
	-- in-order array of section names
	local sortedKeys = table.keys(sectionLine):sort(function(a,b)
		return sectionLine[a] < sectionLine[b]
	end)
	-- in-order array of section line numbers
	local sortedLines = sortedKeys:mapi(function(key) return sectionLine[key] end)
	local sections = {} -- holds the lines per section

	assert(sortedLines[1] == 1)	-- make sure we start on line 1...
	for i,key in ipairs(sortedKeys) do
		local startLine = sortedLines[i]+1
		local endLine = sortedLines[i+1] or #lines+1	-- exclusive
		local sublines = lines:sub(startLine, endLine-1)
		assert.eq(#sublines, endLine-startLine)
		print('section '..key..' lines '..startLine..' - '..endLine..' = '..(endLine-startLine)..' lines')
		sections[key] = sublines
	end
	local function move(t, k)
		local v = t[k]
		t[k] = nil
		return v
	end

	basepath'persist.bin':write(('\0'):rep(0x100))

	local code = move(sections, 'lua'):concat'\n'..'\n'
	assert(basepath'origcode.lua':write(code))

	-- pico8 converts its 127-255 chars to unicode ...
	-- ... convert them back here
	-- TODO this will frustrate the text editors
	-- maybe it's best to handle all code as utf8 and leave pico8-exported code as is
	-- ... and TODO just get a utf8 library for luajit
	-- using https://github.com/dansanderson/picotool/blob/main/pico8/lua/lua.py#L110
	local p8ToUnicode= table({
		-- 0 thru 15 match
		['\16'] = '▮',	['\17'] = '■',	['\18'] = '□',	['\19'] = '⁙',	['\20'] = '⁘',	['\21'] = '‖',	['\22'] = '◀',	['\23'] = '▶',
		['\24'] = '「',	['\25'] = '」',	['\26'] = '¥',	['\27'] = '•',	['\28'] = '、',	['\29'] = '。',	['\30'] = '゛',	['\31'] = '゜',
		-- 32 thru 127 match
		['\127'] = '○',
		['\128'] = '█',	['\129'] = '▒',	['\130'] = '🐱',	['\131'] = '⬇️',	['\132'] = '░',	['\133'] = '✽',	['\134'] = '●',	['\135'] = '♥',
		['\136'] = '☉',	['\137'] = '웃',	['\138'] = '⌂',	['\139'] = '⬅️',	['\140'] = '😐',	['\141'] = '♪',	['\142'] = '🅾️',	['\143'] = '◆',
		['\144'] = '…',	['\145'] = '➡️',	['\146'] = '★',	['\147'] = '⧗',	['\148'] = '⬆️',	['\149'] = 'ˇ',	['\150'] = '∧',	['\151'] = '❎',
		['\152'] = '▤',	['\153'] = '▥',	['\154'] = 'あ',	['\155'] = 'い',	['\156'] = 'う',	['\157'] = 'え',	['\158'] = 'お',	['\159'] = 'か',
		['\160'] = 'き',	['\161'] = 'く',	['\162'] = 'け',	['\163'] = 'こ',	['\164'] = 'さ',	['\165'] = 'し',	['\166'] = 'す',	['\167'] = 'せ',
		['\168'] = 'そ',	['\169'] = 'た',	['\170'] = 'ち',	['\171'] = 'つ',	['\172'] = 'て',	['\173'] = 'と',	['\174'] = 'な',	['\175'] = 'に',
		['\176'] = 'ぬ',	['\177'] = 'ね',	['\178'] = 'の',	['\179'] = 'は',	['\180'] = 'ひ',	['\181'] = 'ふ',	['\182'] = 'へ',	['\183'] = 'ほ',
		['\184'] = 'ま',	['\185'] = 'み',	['\186'] = 'む',	['\187'] = 'め',	['\188'] = 'も',	['\189'] = 'や',	['\190'] = 'ゆ',	['\191'] = 'よ',
		['\192'] = 'ら',	['\193'] = 'り',	['\194'] = 'る',	['\195'] = 'れ',	['\196'] = 'ろ',	['\197'] = 'わ',	['\198'] = 'を',	['\199'] = 'ん',
		['\200'] = 'っ',	['\201'] = 'ゃ',	['\202'] = 'ゅ',	['\203'] = 'ょ',	['\204'] = 'ア',	['\205'] = 'イ',	['\206'] = 'ウ',	['\207'] = 'エ',
		['\208'] = 'オ',	['\209'] = 'カ',	['\210'] = 'キ',	['\211'] = 'ク',	['\212'] = 'ケ',	['\213'] = 'コ',	['\214'] = 'サ',	['\215'] = 'シ',
		['\216'] = 'ス',	['\217'] = 'セ',	['\218'] = 'ソ',	['\219'] = 'タ',	['\220'] = 'チ',	['\221'] = 'ツ',	['\222'] = 'テ',	['\223'] = 'ト',
		['\224'] = 'ナ',	['\225'] = 'ニ',	['\226'] = 'ヌ',	['\227'] = 'ネ',	['\228'] = 'ノ',	['\229'] = 'ハ',	['\230'] = 'ヒ',	['\231'] = 'フ',
		['\232'] = 'ヘ',	['\233'] = 'ホ',	['\234'] = 'マ',	['\235'] = 'ミ',	['\236'] = 'ム',	['\237'] = 'メ',	['\238'] = 'モ',	['\239'] = 'ヤ',
		['\240'] = 'ユ',	['\241'] = 'ヨ',	['\242'] = 'ラ',	['\243'] = 'リ',	['\244'] = 'ル',	['\245'] = 'レ',	['\246'] = 'ロ',	['\247'] = 'ワ',
		['\248'] = 'ヲ',	['\249'] = 'ン',	['\250'] = 'ッ',	['\251'] = 'ャ',	['\252'] = 'ュ',	['\253'] = 'ョ',	['\254'] = '◜',	['\255'] = '◝',
	}):setmetatable(nil)
	local unicodeToP8 = table.map(p8ToUnicode, function(v,k)
		assert.ne(k,v,"redundant entry "..string.bytes(k):concat',')
		return k,v
	end):setmetatable(nil)
	local unicodeMaxLen = select(2, table.keys(unicodeToP8):map(function(s) return #s end):sup())
	-- now replace all unicode characters with their original P8 characters
	-- TODO this now needs a proper utf8 library so that I don't end up decoding misaligned characters
	-- but until then meh ...
	do
		local i = 1
		while i <= #code do
			local found = false
			for j=1,unicodeMaxLen do
				local k = code:sub(i,i+j-1)
				local p8 = unicodeToP8[k]
				if p8 then
print('replacing', string.bytes(k):concat',', string.bytes(p8):concat',')
					code = code:sub(1,i-1)..p8..code:sub(i+j)
					found = true
					break
				end
			end
			if not found then
				i = i + 1
			end
		end
	end

	local function toImage(ls, _8bpp, name)
		ls = ls:filteri(function(line) return #line > 0 end)
		if #ls == 0 then
			error("section got no lines: "..tostring(nextSection))
		end
		if _8bpp then
			assert(#ls[1] % 2 == 0)
		end
		for i=2,#ls do assert.eq(#ls[1], #ls[i]) end
		local width = #ls[1]
		if _8bpp then
			width = width >> 1
		end
		local height = #ls
print('toImage', name, 'width', width, 'height', height)
--print(tolua(ls))
		local image = Image(width, height, 1, uint8_t):clear()
		-- for now output 4bpp -> 8bpp
		for j=0,height-1 do
			local srcrow = ls[j+1]
			for i=0,width-1 do
				local color
				if _8bpp then
					color = assert(tonumber(srcrow:sub(2*i+1,2*i+2), 16))
					assert(0 <= color and color < 256)
				else
					color = assert(tonumber(srcrow:sub(i+1,i+1), 16))
					assert(0 <= color and color < 16)
				end
				image.buffer[i + width * j] = color
			end
		end
		return image
	end

	-- fill out the default pico8 palette
	local palette = assert.len(table{
		{0x00, 0x00, 0x00, 0x00},
		{0x1D, 0x2B, 0x53, 0xFF},
		{0x7E, 0x25, 0x53, 0xFF},
		{0x00, 0x87, 0x51, 0xFF},
		{0xAB, 0x52, 0x36, 0xFF},
		{0x5F, 0x57, 0x4F, 0xFF},
		{0xC2, 0xC3, 0xC7, 0xFF},
		{0xFF, 0xF1, 0xE8, 0xFF},
		{0xFF, 0x00, 0x4D, 0xFF},
		{0xFF, 0xA3, 0x00, 0xFF},
		{0xFF, 0xEC, 0x27, 0xFF},
		{0x00, 0xE4, 0x36, 0xFF},
		{0x29, 0xAD, 0xFF, 0xFF},
		{0x83, 0x76, 0x9C, 0xFF},
		{0xFF, 0x77, 0xA8, 0xFF},
		{0xFF, 0xCC, 0xAA, 0xFF},
	}:rep(16), 16*16)
	savePal(palette, basepath'palette.png')

	local gfxImg = toImage(move(sections, 'gfx'), false, 'gfx')
	assert.eq(gfxImg.channels, 1)
	assert.eq(gfxImg.width, 128)
	assert.le(gfxImg.height, 128)  -- how come the jelpi.p8 cartridge I exported from pico-8-edu.com has only 127 rows of gfx?
	gfxImg = Image(256,256,1,uint8_t)
		:clear()
		:pasteInto{image=gfxImg, x=0, y=0}
	gfxImg.palette = palette
	gfxImg:save(basepath'sheet.png'.path)

	local tileImage = gfxImg:clone()
	for j=0,7 do
		for i=0,7 do
			tileImage.buffer[i + tileImage.width * j] = 0
		end
	end
	tileImage.palette = palette
	tileImage:save(basepath'sheet1.png'.path)

	local labelSrc = move(sections, 'label')
	if labelSrc then
		local labelImg = toImage(labelSrc, false, 'label'):resize(256, 256)
		labelImg.palette = palette
		-- TODO FIXME is the palette off or something?
		labelImg:rgb():save(basepath'label.png'.path)
	end

	-- TODO embed this somewhere in the ROM
	-- how about as code?
	-- how about something for mapping random resources to random locations in RAM?
	local flagSrc = move(sections, 'gff')
	local spriteFlagCode
	if flagSrc then
		flagSrc = flagSrc:concat():gsub('%s', '')	-- only hex chars
		assert.len(flagSrc, 512)
		flagSrc = flagSrc:gsub('..', function(c)
			return string.char((tonumber(c,16)))
		end)
		assert.len(flagSrc, 256)
		-- data 1 is 256 bytes of the sprite flags
		basepath'data1.bin':write(flagSrc)
	else
		basepath'data1.bin':write(('\0'):rep(256))
	end

	-- map is 8bpp not 4pp
	local mapSrc = move(sections, 'map')
	if mapSrc then
		local tilemapImg = toImage(mapSrc, true, 'map')
		assert.eq(tilemapImg.channels, 1)
		assert.eq(tilemapImg.width, 128)
		assert.le(tilemapImg.height, 64)
		-- start as 8bpp
		tilemapImg = Image(256,256,1,uint8_t)
			:clear()
			-- paste our tilemapImg into it (to resize without resampling)
			:pasteInto{image=tilemapImg, x=0, y=0}
			-- now grow to 16bpp
			:combine(Image(256,256,1,uint8_t):clear())
			-- and now modify all the entries to go from pico8's 8bit addressing tiles to my 10bit addressing tiles ...
		do
			local p = ffi.cast(uint16_t_p, tilemapImg.buffer)
			for j=0,tilemapImg.height-1 do
				for i=0,tilemapImg.width-1 do
					p[0] = (0x0f & p[0]) | ((0xf0 & p[0]) << 1)
					p=p+1
				end
			end
		end
		--[[
		ok spritesheet is 128x64 4bpp with another shared 128x64 4bpp
		tilemap is 128x32 8bpp with shared 128x32 8bpp
		so that's what's shared ... so 128 pixels of the spritesheet fit into 64 pixels of the tilesheet
		--]]
		do
			local p = ffi.cast(uint16_t_p, tilemapImg.buffer)
			for j=64,127 do
				for i=0,63 do
					local dstp
					if j & 1 == 0 then
						dstp = p + i + tilemapImg.width * (j >> 1)
					else
						dstp = p + i + 64 + tilemapImg.width * (j >> 1)
					end
					local srcp = gfxImg.buffer + (i << 1) + gfxImg.width * j
					dstp[0] = (0x0f & srcp[0]) | ((0x0f & srcp[1]) << 5)
				end
			end
		end
		-- now grow to 24bpp
		tilemapImg = tilemapImg:combine(Image(256,256,1,uint8_t):clear())

		tilemapImg:save(basepath'tilemap.png'.path)
	end

	local sfxs = table()
	do
		-- [[ also in audio/test/test.lua ... consider consolidating
		local function sinewave(t)
			return math.sin(t * 2 * math.pi)
		end
		local function trianglewave(t)
			--t = t + .5		-- why the buzzing noise ...
			--t = t + .25
			--return -(math.abs(t - math.floor(t + .5)) * 4 - 1)
			return math.abs(math.floor(t + .5) - t) * 4 - 1
		end
		local function sawwave(t)
			return (t % 1) * 2 - 1
		end
		local function tiltedsawwave(t)
			t = t % 1
			return math.min(
				t  / (3 / 4),	-- 3:4 is our ratio of tilt lhs to rhs
				(1 - t) * 4
			) * 2 - 1
		end
		local function squarewave(t)
			t = t % 1
			return t > .5 and 1 or -1
			--return (2 * math.floor(t) - math.floor(2 * t)) * 2 + 1
		end
		local function pulsewave(t)
			t = t % 1
			return t > .75 and 1 or -1

		end
		local function organwave(t)
			return (sinewave(t) + sinewave(2*t) + sinewave(.5*t))/3
		end
		local function noisewave(t)
			-- too random <-> too high-pitched?  needs to be spectral noise at a certain frequency?
			--return math.random() * 2 - 1
			return sinewave(t)
		end
		local function phaserwave(t)
			return sinewave(t) * .75 + sinewave(3*t) * .25
		end
		--]]
		local wavefuncs = table{
			trianglewave,
			sawwave,
			tiltedsawwave,
			squarewave,
			pulsewave,
			organwave,
			noisewave,
			phaserwave,
		}

		-- while we're here, try to make them into waves
		-- then use that same sort of functionality (music -> sound effects -> waveforms -> raw audio) for SDL_QueueAudio ...

		-- - pico8 is 22050 hz sampling
		-- - 1 note duration on full speed (effect-speed=1) is 183 audio samples
		-- ... so 32 notes long = 32 * 183 samples long, at rate of 22050 samples/second, is 0.265 seconds
		-- 183 samples per update at 22050 samples/second means we're updating our sound buffers 22050/183 times/second = 120 times/second ...
		-- why 120 times per second?  why not update 60 fps and let our notes last as long as our refresh-rate?
		-- either way, we can only issue audio commands every update() , which itself is 60hz, so might as well size our buffers at 22050/60 = 387.5 samples
		-- or use 32000 and size our 1/60 buffers to be 533.333 samples
		-- or use 44100 and size our 1/60 buffers to be 735 samples
		local channels = 1	-- save mono samples, mix stereo, right?
		--local channels = 2	-- stereo
		--local sampleFramesPerSecond = 22050
		--local sampleFramesPerSecond = 32000
		--local sampleFramesPerSecond = 44100
		local sampleFramesPerSecond = audioSampleRate	-- 32000
		--local sampleType, amplMax, amplZero = uint8_t, 127, 128
		local sampleType, amplMax, amplZero = int16_t, 32767, 0
		assert.eq(sampleType, audioSampleType)
		local sampleArrType = ffi.typeof('$[?]', sampleType)
		local samplePtrType = ffi.typeof('$*', sampleType)
		local sampleFrameInSeconds = 1 / sampleFramesPerSecond
		-- https://www.lexaloffle.com/bbs/?pid=79335#p
		-- "The sample rate of exported audio is 22,050 Hz. It looks like 1 tick is 183 samples. 1 quarter note was 10,980 samples. That's 120.4918 BPM."
		local noteBaseLengthInSeconds =  183 / 22050 -- 1/120	-- length of a duration-1 note
		local sampleFramesPerNoteBase = math.floor(sampleFramesPerSecond * noteBaseLengthInSeconds)	-- 183
		local baseVolume = 1


		--[[ pico8-to-tic80's converter's waveforms: https://gitlab.com/bztsrc/p8totic/-/blob/main/src/p8totic.c?ref_type=heads
    	local waveforms = table{
			{0x76, 0x54, 0x32, 0x10, 0xf0, 0x0e, 0xdc, 0xba, 0xba, 0xdc, 0x0e, 0xf0, 0x10, 0x32, 0x54, 0x76}, -- 0 - sine
			{0xba, 0xbc, 0xdc, 0xd0, 0x0e, 0xf0, 0x00, 0x00, 0x10, 0x02, 0x32, 0x34, 0x54, 0x56, 0x30, 0xda}, -- 1 - triangle
			{0x00, 0x10, 0x12, 0x32, 0x34, 0x04, 0x50, 0x06, 0x0a, 0xb0, 0x0c, 0xdc, 0xde, 0xfe, 0xf0, 0x00}, -- 2 - sawtooth
			{0x30, 0x30, 0x30, 0x30, 0xd0, 0xd0, 0xd0, 0xd0, 0xd0, 0xd0, 0xd0, 0xd0, 0x30, 0x30, 0x30, 0x30}, -- 3 - square
			{0x04, 0x04, 0x04, 0x04, 0x04, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c}, -- 4 - short square / pulse
			{0x34, 0x12, 0xf0, 0xde, 0xdc, 0xfe, 0xf0, 0x00, 0x00, 0xf0, 0xfe, 0xdc, 0xde, 0xf0, 0x12, 0x34}, -- 5 - ringing / organ
			{0xf0, 0xd0, 0xf0, 0x1e, 0xb0, 0x0e, 0xf0, 0x52, 0xfa, 0x0e, 0xf0, 0xd4, 0x0e, 0x06, 0x34, 0x3a}, -- 6 - noise
			{0x32, 0x12, 0x00, 0xf0, 0xfe, 0xd0, 0xbc, 0xba, 0x0a, 0xbc, 0xd0, 0xfe, 0xf0, 0x00, 0x12, 0x32}, -- 7 - ringing sine / phaser
		}
		-- [=[ are the waveform ampls in 8bit or 4bit?
		:mapi(function(waveform)
			local w = table()
			for i,a in ipairs(waveform) do
				--[==[
				w:insert(((a >> 4) & 15) / 15 * 255)
				w:insert((a & 15) / 15 * 255)
				--]==]
				-- [==[ "out: 16 bytes as in picowave, each byte contains 2 values so 32 samples in total, one is -8 to 7, on 4 bits"
				local function _4bit_unsigned_as_signed_to_8bit_unsigned(x)
					if x >= 8 then x = x - 16 end	-- convert values [8, 15] to [-8, -1] so now all oru values go from [0,15] to [-8,7]
					return (x / 8) * 127 + 128		-- convert from [-8,7] 0-centered to [0,255] 128-centered
				end
				w:insert(_4bit_unsigned_as_signed_to_8bit_unsigned(((a >> 4) & 15)))
				w:insert(_4bit_unsigned_as_signed_to_8bit_unsigned((a & 15)))
				--]==]
			end
			return w
		end)
		--]=]
		:mapi(function(waveform)
			-- change from uint8_t to int26_t and change from 22050 to 32000
			local data = sampleArrType(sampleFramesPerNoteBase)
			local p = ffi.cast(samplePtrType, data)
			for i=0,sampleFramesPerNoteBase-1 do
				-- hmm original frequency convert is too high
				-- original ... / 8 as I'm doing in 'waveformFreq' is too low ...
				-- or should I use LERP or somethign else?
				--local j = (i * 22050 / 32000) % #waveform + 1
				local j = (i * 22050 / 32000) % #waveform + 1
				local j0 = math.floor(j)
				local f = j - j0
				local j1 = (j0 % #waveform) + 1
				local function uint8_to_int16(x)
					--return (tonumber(x) - 128) / 128 * 32768
					return (tonumber(x) - 128) / 127 * 32767
					--return tonumber(ffi.cast(int8_t, x)) / 127 * 32767
				end
				p[0] = uint8_to_int16(waveform[j0] * (1 - f) + waveform[j1] * f)
				--p[0] = uint8_to_int16(waveform[j0])
				p = p + 1
			end
			assert.eq(p, data + sampleFramesPerNoteBase)
			return {data=data, len=sampleFramesPerNoteBase}
		end)
		--]]
		-- [[
		-- there's gotta be some math rule about converting from one frequency wave to another and how well that works ...
		-- ANOTHER OPTION is just use more samples for this, and not 183
		local waveforms = wavefuncs:mapi(function(f)
			-- TODO I don't need to do this size ... I just need a size that's proportional to the wavelength so we dont' get clicks
			--local len = sampleFramesPerNoteBase
			-- now that we loop waveforms thorughout the note, no need ot constrain the waveform size to the note size
			-- inf act, better to constrain it to an integer power of its wavelength
			local len = math.ceil(audioSampleRate / waveformFreq * 2)
			local data = sampleArrType(len)
			local p = ffi.cast(samplePtrType, data)
			--local tf = .25	-- time x frequency
			local tf = 0	-- time x frequency
			for i=0,len-1 do
				p[0] = math.round(f(tf) * amplMax * .5) + amplZero
				tf = tf + waveformFreq / audioSampleRate -- one period wave per waveform sample
				p = p + 1
			end
			assert.eq(p, data + len)
			return {data=data, len=len}
		end)
		--]]
		for j,waveform in ipairs(waveforms) do
			-- TODO make these the sfx samples in-game
			-- and then turn the sfx into whatever the playback-format is
			AudioWAV:save{
				filename = basepath('sfx'..(j == 1 and '' or (j-1))..'.wav').path,
				ctype = sampleType,
				channels = 1,
				data = waveform.data,
				size = waveform.len * ffi.sizeof(sampleType),
				freq = sampleFramesPerSecond,
			}
		end

		-- http://pico8wiki.com/index.php?title=P8FileFormat
		local sfxSrc = move(sections, 'sfx')
		basepath'sfx.txt':write(sfxSrc:concat'\n'..'\n')
		for sfxIndexPlusOne,line in ipairs(sfxSrc) do
			local sfxIndex = sfxIndexPlusOne-1
			local sfx = {
				index = sfxIndex,
				editorMode = tonumber(line:sub(1,2), 16),
				duration = tonumber(line:sub(3,4), 16),
				loopStart = tonumber(line:sub(5,6), 16),
				loopEnd = tonumber(line:sub(7,8), 16),
			}
			-- Should be 32 notes, each note is represented by 20 bits = 5 nybbles
			-- each is note is per update? 30hz? 60hz? idk?
			-- from http://pico8wiki.com/index.php?title=Memory it sounds like
			sfx.notes = table()
			for i=9,#line,5 do
				sfx.notes:insert{
					pitch = tonumber(line:sub(i,i+1), 16),		-- 0-63,
					waveform = tonumber(line:sub(i+2,i+2), 16),	-- 0-15 ... 0-7 are builtin, 8-15 are sfx 0-7
					volume = tonumber(line:sub(i+3,i+3), 16),	-- 0-7
					effect = tonumber(line:sub(i+4,i+4), 16),	-- 0-7
				}
			end

			-- make sure the original sfx.notes has a volume=0 at the end to clear the channel
			sfx.notes:insert{
				pitch = 0,
				waveform = 0,
				volume = 0,
				effect = 0,
			}

			--[[
			-- truncate the generated music and wav by removing volume=0 notes at the end ...
			-- ... but don't modify the original, because music track generation below needs the #notes to match
			local sfxNotes = table(sfx.notes)
			while #sfxNotes > 1
			and sfxNotes:last().volume == 0
			do
				sfxNotes:remove()
			end
			--]]
			-- [[
			local sfxNotes = sfx.notes
			--]]
			-- [[ keep at least the last volume==0 note so delta-compress can tell us to set the channel to 0 when we're done
			-- but DONT DELAY on that last note also (or with looping tracks you will notice it)
			sfxNotes:insert{
				pitch = 0,
				waveform = 0,
				volume = 0,
				effect = 0,
			}
			--]]

			if #sfxNotes > 0 then

				-- no notes = no sound file ...
				sfxs[sfxIndexPlusOne] = sfx

				--[[
				TODO here write out an equivalent of our "spc"-ish commands for playing back our "sfx" i mean waveforms
				or midi-ish ... idk
				Time to define a SPC-ish MIDI-ish format of my own ...
				or maybe I'll just use MIDI?  but MIDI has no samples and then I'd have to map MIDI instruments to samples.
				--]]
				local prevSoundState = Numo9Channel_arr(audioMixChannels)
				ffi.fill(prevSoundState, audioAllMixChannelsInBytes)
				local soundState = Numo9Channel_arr(audioMixChannels)
				ffi.fill(soundState, audioAllMixChannelsInBytes)

				local playbackDeltas = vector(uint8_t)
				local tmpshort = uint16_t_1()
				local tmpbyte = ffi.cast(uint8_t_p, tmpshort)
				tmpshort[0] = 120 / math.max(1, sfx.duration)	-- bps
				playbackDeltas:push_back(tmpbyte[0])
				playbackDeltas:push_back(tmpbyte[1])
				local lastNoteIndex = 1
				for noteIndex,note in ipairs(sfxNotes) do
					do --if note.volume > 0 then
						-- when converting pico8 sfx to my music tracks, just put them at track zero, I'll figure out how to shift them around later *shrug*
						for k=0,audioOutChannels-1 do
							soundState[0].volume[k] = math.floor(note.volume / 7 * 255)
						end

						-- convert from note to multiplier
						local freq = C0freq * chromastep^note.pitch
						local pitchScale = 0x1000 * freq / waveformFreq
						assert.lt(pitchScale, 0x10000, "you have an out of bounds pitch scale")	-- is frequency-scalar signed?  what's the point of a negative frequency scalar ... the wavefunctions tend to be symmetric ...
						soundState[0].pitch = pitchScale

						soundState[0].sfxID = note.waveform

						-- insert wait time in beats
						-- how to distingish this from deltas?  start-frame or end-frame message?
						tmpshort[0] = noteIndex == #sfx.notes and 0 or noteIndex - lastNoteIndex
						lastNoteIndex = noteIndex
						playbackDeltas:emplace_back()[0] = tmpbyte[0]
						playbackDeltas:emplace_back()[0] = tmpbyte[1]

						-- insert delta
						deltaCompress(
							ffi.cast(uint8_t_p, prevSoundState),
							ffi.cast(uint8_t_p, soundState),
							audioAllMixChannelsInBytes,
							playbackDeltas
						)
						-- if we're on the first note and the sfxID is 0 then make sure we insert a 0 anyways, to trigger the first sfx playback
						-- TODO rethink playback by volume vs playback by manually setting flags.isPlaying vs playback by encoding flags.isPlaying ...
						if noteIndex==1 then
							-- TODO to properly do this I'd have to check every frame until the volume was >0 ...
							-- or another TODO could be just issue the isPlaying flag maybe
							for i=0,audioMixChannels-1 do
								if (soundState[i].volume[0] > 0
									or soundState[i].volume[1] > 0)
								and soundState[i].sfxID == 0
								then
									playbackDeltas:emplace_back()[0] = ffi.offsetof(Numo9Channel, 'sfxID') + i * ffi.sizeof(Numo9Channel)
									playbackDeltas:emplace_back()[0] = 0
								end
							end
						end

						-- insert an end-frame
						playbackDeltas:emplace_back()[0] = 0xff
						playbackDeltas:emplace_back()[0] = 0xff

						-- update
						ffi.copy(prevSoundState, soundState, audioAllMixChannelsInBytes)
					end
				end
				local data = playbackDeltas:dataToStr()
--print('music'..index..'.bin')
--print(string.hexdump(data))
				basepath('music'..(sfxIndex == 0 and '' or sfxIndex)..'.bin'):write(data)
			end
		end
		for i=0,127 do
			local f = basepath('music'..(i==0 and '' or i)..'.bin')
			if not f:exists() then f:write'\0\0\0\0' end
		end

		--[=[ don't need to generate these here anymore...
		for pass=0,1 do	-- second pass to handle sfx that reference themselves out of order
			for sfxIndexPlusOne=1,64 do
				local index = sfxIndexPlusOne-1
				local sfx = sfxs[sfxIndexPlusOne]
				if sfx and #sfx.notes > 0 then
					local sfxNotes = sfx.notes
					local duration = math.max(1, sfx.duration)
					local sampleFramesPerNote = sampleFramesPerNoteBase * duration
					local sampleFrames = sampleFramesPerNote * #sfxNotes
					local samples = sampleFrames * channels
					local data = sampleArrType(samples)
					local p = ffi.cast(samplePtrType, data)
					local wi = 0
					local tf = 0	-- time x frequency
					local tryagain = false

					for noteIndex,note in ipairs(sfxNotes) do
						-- TODO are you sure about these waveforms?
						-- maybe I should generate the patterns again myself ...
						local waveformData,waveformLen
						if note.waveform < 8 then
							local waveformIndex = 7 & note.waveform
							waveformData  = waveforms[waveformIndex+1].data
							waveformLen = waveforms[waveformIndex+1].len
						else
							local srcsfxindex = 1+note.waveform-8
							local srcsfx = sfxs[srcsfxindex]
							if not (srcsfx and srcsfx.data) then
								if pass==0 then
									tryagain = true
								else
									print("WARNING even on 2nd pass couldn't fulfill sfx "..sfxIndexPlusOne..' uses sfx '..srcsfxindex..' based on waveform '..note.waveform)
								end
								break
							end
							waveformData = srcsfx.data
							waveformLen = srcsfx.samples / channels
							assert.eq(channels, 1)	-- ...otherwise I have to do some adjusting between the original waveform data and the reused rendered sfx data
						end

						local f = wavefuncs[(7 & note.waveform)+1]
						local volume = baseVolume * note.volume / 7
						local freq = C0freq * chromastep^note.pitch
						for i=0,sampleFramesPerNote-1 do
							-- [[ use sampled buffer, just like we'll reuse it for custom sfx of sfx ...
							local ampl = (waveformData[math.floor(wi) % waveformLen] - amplZero) / amplMax
							ampl = volume * ampl * amplMax + amplZero
							-- oh yeah ... when using custom sfx ... what freq should we assume they are in?
							wi = wi + freq / waveformFreq
--print(freq / waveformFreq * 0x1000)
							--]]
							--[[ WE'LL DO IT LIVE
							tf = tf + sampleFrameInSeconds * freq
							local ampl = f(tf) * volume * amplMax + amplZero
							--]]

							for k=0,channels-1 do
								p[0] = ampl
								p=p+1
							end
						end
					end
					if not tryagain then
						assert.eq(p, data + samples)
						sfx.data = data
totalSfxSize = (totalSfxSize or 0) + samples * ffi.sizeof(sampleType)
print('sfx'..index..' size', samples * ffi.sizeof(sampleType))
						sfx.samples = samples
						-- write data to an audio file ...
						AudioWAV:save{
							filename = basepath('sfx'..index..'.wav').path,
							ctype = sampleType,
							channels = channels,
							data = data,
							size = samples * ffi.sizeof(sampleType),
							freq = sampleFramesPerSecond,
						}
					end
				end
			end
		end
		--]=]
		basepath'sfx.lua':write(tolua(sfxs))

--print('total SFX data size: '..totalSfxSize)
--[[ TODO don't bother BRR-encode SFX data, it's going to turn into music commands anyways
-- but go ahead and BRR-encode the waveforms, they're going to become our SFX data
print("total SFX data size if I'd use BRR: "..(
	-- 16 samples x 2 bytes @ 16bits = 32 bytes ...
	-- ... is replaced with 8 bytes + 1 byte header
	math.ceil(totalSfxSize / 32 * 9)
))
--]]
	end

	local musicCode
	do
		local musicSrc = move(sections, 'music')
		local musicTracks = table()
		while #musicSrc > 0 and #musicSrc:last() == 0 do musicSrc:remove() end
		--[[
		TODO how to convert pico8 music to my music ...
		pico8 music issues play commands for its sfx onto dif channels
		my music issues play of waveform/samples onto dif channels
		can my music issue play commands of other music tracks?
		should it be allowed to?
		or should I just copy the music data here and recompress it again

		or I could just store it as a lua structure in the code, like sprFlags is...
		--]]
		--[[
		local p8MusicTable = table()
		--]]
		local lastBegin = 0	-- 0-based track index
		for musicTrackIndexPlusOne,line in ipairs(musicSrc) do
			local musicTrackIndex = musicTrackIndexPlusOne-1
			local flags = tonumber(line:sub(1,2), 16)
			local beginLoop = 0 ~= 1 & flags
			local endLoop = 0 ~= 2 & flags
			if beginLoop then
				lastBegin = musicTrackIndex
			end
			local musicTrack = {
				index = musicTrackIndex,
				flags = flags,
				beginLoop = beginLoop,
				endLoop = endLoop,
				loopTo = endLoop
					and assert(lastBegin, "music has an end-loop without a begin-loop...")
					or musicTrackIndex + 1,	-- or just play through to the next track
				stopAtEnd = 0 ~= 4 & flags,
				sfxs = table{
					line:sub(4):gsub('..', function(h)
						-- btw what are those top 2 bits for?
						return string.char(tonumber(h, 16))
					end):byte(1,4)
				}:filteri(function(i)
					return i < 64
				end),
			}
			musicTracks:insert(musicTrack)
			--[[
			p8MusicTable:insert(flags)
			p8MusicTable:append(musicTrack.sfxs)
			p8MusicTable:append(table{0xff}:rep(4 - #musicTrack.sfxs))
			assert(#p8MusicTable % 5 == 0)
			--]]
		end
		--[[
		musicCode = 'musicTable={'..p8MusicTable:mapi(function(i)
			return ('0x%02x'):format(i)
		end):concat','..'}\n'
		--]]
		basepath'music.lua':write(tolua(musicTracks))

		for musicTrackIndexPlusOne,musicTrack in ipairs(musicTracks) do
			local musicTrackIndex = musicTrackIndexPlusOne-1

			-- regen and recombine the music data
			-- if pico8 music plays two tracks of different length, what does it do?
			--  loop the shorter track?
			--  stop when the shorter track stops?
			-- how about if the tracks have different duration/bps?
			local musicSfxs = musicTrack.sfxs:mapi(function(id)
				return (assert.index(sfxs, id+1))
			end)
			if #musicSfxs > 0 then
				local prevSoundState = Numo9Channel_arr(audioMixChannels)
				ffi.fill(prevSoundState, audioAllMixChannelsInBytes)
				local soundState = Numo9Channel_arr(audioMixChannels)
				ffi.fill(soundState, audioAllMixChannelsInBytes)

				local playbackDeltas = vector(uint8_t)
				local tmpshort = uint16_t_1()
				local tmpbyte = ffi.cast(uint8_t_p, tmpshort)
				local durations = musicSfxs:mapi(function(sfx) return sfx.duration end)
				local sortedDurations = table(durations):sort()
				for beatIndex=1,#sortedDurations-1 do
					if sortedDurations[beatIndex+1] % sortedDurations[beatIndex] ~= 0 then
						print('!!!! WARNING !!!! music '..musicTrackIndex..' sfxs '
							..musicTrack.sfxs:concat' '
							..' have durations that do not divide: '..durations:concat' ')
					end
				end
print('durations '..sortedDurations:concat' ')
				--[[ TOOD pick the lcm of the durations and use that
				-- or just pick the lowest idk
				for _,sfx in ipairs(musicSfxs) do
					if sfx.duration ~= musicSfxs[1].duration then
						error('music '..musicTrackIndex..' sfxs '
							..musicTrack.sfxs:concat' '
							..' have different durations: '..durations:concat' ')
					end
				end
				--]]
				tmpshort[0] = 120 / math.max(1, musicSfxs[1].duration)	-- bps
				playbackDeltas:push_back(tmpbyte[0])
				playbackDeltas:push_back(tmpbyte[1])
				--[[ will all music sfx have the same # of notes?
				-- maybe I shouldn't be deleting notes ...
				for _,sfx in ipairs(musicSfxs) do
					assert.eq(#sfx.notes, #musicSfxs[1].notes)
				end
				--]]
				--local beatRatio = sortedDurations:last() / sortedDurations[1]
				local lastNoteIndex = 0
assert.eq(#musicSfxs[1].notes, 34)	-- all always have 32, then i added one with 0's at the end
				for beatIndex=0,33-1 do
					local changed = false
					for channelIndexPlusOne,sfx in ipairs(musicSfxs) do
						local note = sfx.notes[beatIndex+1]
						if note then -- and note.volume > 0 then
							local channelIndex = channelIndexPlusOne-1
							-- when converting pico8 sfx to my music tracks, just put them at track zero, I'll figure out how to shift them around later *shrug*
							for k=0,audioOutChannels-1 do
								soundState[channelIndex].volume[k] = math.floor(note.volume / 7 * 255)
							end

							-- convert from note to multiplier
							local freq = C0freq * chromastep^note.pitch
							local pitchScale = 0x1000 * freq / waveformFreq
							assert.lt(pitchScale, 0x10000)	-- is frequency-scalar signed?  what's the point of a negative frequency scalar ... the wavefunctions tend to be symmetric ...
							soundState[channelIndex].pitch = pitchScale

							soundState[channelIndex].sfxID = note.waveform
							changed = true
						end
					end

					if changed then
						-- insert wait time in beats
						-- how to distingish this from deltas?  start-frame or end-frame message?
						tmpshort[0] = beatIndex == #musicSfxs[1].notes-1 and 0 or beatIndex - lastNoteIndex
						lastNoteIndex = beatIndex
						playbackDeltas:emplace_back()[0] = tmpbyte[0]
						playbackDeltas:emplace_back()[0] = tmpbyte[1]

						-- insert delta
						deltaCompress(
							ffi.cast(uint8_t_p, prevSoundState),
							ffi.cast(uint8_t_p, soundState),
							audioAllMixChannelsInBytes,
							playbackDeltas
						)
						-- if we're on the first note and the sfxID is 0 then make sure we insert a 0 anyways, to trigger the first sfx playback
						-- TODO rethink playback by volume vs playback by manually setting flags.isPlaying vs playback by encoding flags.isPlaying ...
						if beatIndex==0 then
							-- TODO to properly do this I'd have to check every frame until the volume was >0 ...
							-- or another TODO could be just issue the isPlaying flag maybe
							for i=0,audioMixChannels-1 do
								if (soundState[i].volume[0] > 0
									or soundState[i].volume[1] > 0)
								and soundState[i].sfxID == 0
								then
									playbackDeltas:emplace_back()[0] = ffi.offsetof(Numo9Channel, 'sfxID') + i * ffi.sizeof(Numo9Channel)
									playbackDeltas:emplace_back()[0] = 0
								end
							end
						end

						-- insert an end-frame
						playbackDeltas:emplace_back()[0] = 0xff
						playbackDeltas:emplace_back()[0] = 0xff

						-- update
						ffi.copy(prevSoundState, soundState, audioAllMixChannelsInBytes)
					end
				end
				if musicTrack.loopTo then
--print('MUSIC', musicTrackIndex+128,'LOOPING TO', 128 + musicTrack.loopTo)
					-- insert another 1-beat delay
					playbackDeltas:emplace_back()[0] = 0 --1
					playbackDeltas:emplace_back()[0] = 0
					-- then a jump-to-track
					playbackDeltas:emplace_back()[0] = 0xfe
					playbackDeltas:emplace_back()[0] = 128 + musicTrack.loopTo
				end

				local data = playbackDeltas:dataToStr()
--print('music'..(musicTrackIndex + 128)..'.bin')
--print(string.hexdump(data))
				basepath('music'..(musicTrackIndex + 128)..'.bin'):write(data)
			end
		end
	end

	--[[
	now parse and re-emit the lua code to work around pico8's weird syntax
	or nah, maybe I can just grep it out
	https://pico-8.fandom.com/wiki/Lua#Conditional_statements
	--]]
	-- [[
	-- TODO try using patterns, but I think I need a legit regex library ... or parser ...
	-- TODO for parser, functions whose arg is _ENV, or _ENV-assignment, replace with setfenv call
	-- or if you don't want to expose setfenv then how about doing this in langfix?
	code = string.split(code, '\n')
	:mapi(function(line, lineNo)
		-- change // comments with -- comments
		line = line:gsub('//', '--')

		-- change --#include comments to something that mine doesn't pick up
		local rest = line:match'^%-%-#include'
		if rest then
			line = '-- NUMO9 COMMENT INCLUDE '..rest
		end

		-- change not-equal != to ~=
		line = line:gsub('!=', '~=')

		-- change bitwise-xor ^^ with ~
		line = line:gsub('^^', '~')

		-- change `?[arglist]` to `print([arglist])`
		line = line:gsub('^(.*)%?([%S].-)%s*$', '%1print(%2)')
		-- https://www.lexaloffle.com/dl/docs/pico-8_manual.html#PRINT
		-- "Shortcut: written on a single line, ? can be used to call print without brackets:"
		-- then how come I see it inside single-line if-statement blocks ...

		-- pico8 uses some "control codes" ... but it created its own control-codes for its own string-processing soo ....
		-- TODO modify parser here, parse , and regenerate (minify does this already)
		-- and replace these codes with a lua escape code of some kind
		-- ... for now I'm just going to filter them out so the parser works.
		line = line:gsub('\\^', '')--ctrl-carat')
		line = line:gsub('\\#', '')--esc-hash')

		for k,v in pairs{
			['\139'] = 0,	-- ⬅️
			['\145'] = 1,	-- ➡️
			['\148'] = 2,	-- ⬆️
			['\131'] = 3,	-- ⬇️
			['\142'] = 4,	-- 🅾️
			['\151'] = 5,	-- ❎
		} do
			--[[ why isn't this working? Lua doesn't like unicode in their patterns?
			line = line:gsub('btn('..k..')', 'btn('..v..')')
			line = line:gsub('btnp('..k..')', 'btnp('..v..')')
			--]]
			-- [[
			for _,f in ipairs{'btn', 'btnp'} do
				local find = f..'('..k -- ..')'
				local repl = f..'('..v -- ..')'
				for i=1,#line do
					if line:sub(i,i+#find-1) == find then
						line = line:sub(1,i-1)..repl..line:sub(i+#find)
					end
				end
			end
			--]]
		end

		-- change 'if (' without 'then' on same line (with parenthesis wrap) into 'if' with 'then'
		for _,info in ipairs{
			{'if', 'then'},
			{'while', 'do'},
		} do
			local first, second = table.unpack(info)
			local spaces, firstWithCond, rest = line:match('^(%s*)('..first..'%s*%b())(.*)$')
			if firstWithCond and not rest:find(second) then
				-- can't have comments or they'll mess up 'rest' ...
				local stmt, comment = rest:match'^(.*)%-%-(.-)$'
				stmt = stmt or rest
				stmt = string.trim(stmt)

				if stmt ~= ''
				-- TODO this is a bad test, 'and' 'or' etc could trail and this would pick up on it
				-- I should just subclass the Lua-parser and parse this ...
				and stmt ~= 'and'
				and stmt ~= 'or'
				then
					line = spaces..firstWithCond..' '..second..' '..stmt..' end'
					if comment then
						line = line .. ' -- ' .. comment
					end
				end
			end
		end

		-- man this is ugly.  i really need to just subclass the luaparser ...
		-- TODO DON'T DO THIS WHEN IT'S IN A STRING
		-- really I need to subclass LuaParser for this
		for _,info in ipairs{
			{'@', 'peek'},
			--{'%', 'peek2'}, -- parser problems with modulo vs this
			{'$', 'peek4'},
		} do
			while true do
				local sym, func = table.unpack(info)
				-- do these work with expressions or only constants?
				-- if it's expressions then this makes the parser ambiguous for % ...
				local a,b,c = line:match('^(.*)'..string.patescape(sym)..'([_a-zA-Z][_a-zA-Z0-9]*)(.-)$')
				if a then
					if string.trim(c):sub(1,1) == '[' then
						error("here's an edge case I cannot yet handle: handling "..sym.."...[...] pokes ")
					end
					line = a..' '..func..'('..b..') '..c
				else
					local a,b,c = line:match('^(.*)'..string.patescape(sym)..'(%b())(.-)$')
					if a then
						if string.trim(c):sub(1,1) == '[' then
							error("here's an edge case I cannot yet handle: handling "..sym.." ...[...] pokes ")
						end
						line = a..' '..func..'('..b..') '..c
					else
						break	-- no more matches/changes
					end
				end
			end
		end

		--[[
		still TODO
		*) <<> with bit.rol
		*) >>< with bit.ror (why not <>> to keep things symmetric?)
		*) a \ b with math.floor(a / b) .  Lua uses a//b.  I don't want to replace all \ with // because escape codes in strings.
		*) shorthand print: ? , raw memory writes, etc
		*) special control codes in strings
		--]]
		line = line:match'^(.-)%s*$' or line

		return line
	end):concat'\n'
	--]]

	-- write out our userdata blob ...
	-- TODO mechanism to request cart space without specifying empty files
	assert(basepath'data.bin':write(('\0'):rep(0x1300)))

	-- now add our glue between APIs ...
	code = table{
		spriteFlagCode
	}:append{	-- append each separately so if it's nil then it wont leave a nil in the table
		musicCode
	}:append{
		'-- begin compat layer',
		assert(path'n9a_p8_glue.lua':read()),
		'-- end compat layer',
		code,
		-- if this one global seems like a bad idea, I can always just wrap the whole thing in a function , then setfenv on the function env, and then have the function return the _init and _update (to call and set)
		'__numo9_finished(_init, _update, _update60, _draw)'
	}:concat'\n'..'\n'

	code = table{
		'-- title = Pico8: '..origname,
		'-- saveid = '..basepath,
		'',
		code,
	}:concat'\n'

	assert(basepath'code.lua':write(code))

	if cmd == 'p8run' then
		assert(os.exec('luajit n9a.lua r "'..path(basepath:getname()):setext'n9'..'"'))
	end

	if next(sections) then
		error("unhandled sections: "..table.keys(sections):sort():concat', ')
	end

-- TODO make this auto-detect 'x' and 'r' based on extension
elseif cmd == 'tic' or cmd == 'ticrun' then

	local ticpath = rundir/fn
	local baseNameAndDir, ext = ticpath:getext()
	assert.eq(ext, 'tic')
	local basepath = select(2, baseNameAndDir:getdir())
	local origname = basepath.path
	basepath.path = basepath.path..'_tic'
	basepath:mkdir()
	assert(basepath:isdir())

	local data = assert(ticpath:read())
	local ptr = ffi.cast(uint8_t_p, data)
	local endptr = ptr + #data
	local ticbanks = {}	-- ticbanks[0-7][chunkType]
	while ptr < endptr do
		local bankNo = ptr[0] >> 5
		local bank = ticbanks[bankNo]
		if not bank then
			bank = {}
			ticbanks[bankNo] = bank
		end
		local chunkType = ptr[0] & 0x1f
		local chunkSize = ffi.cast(uint16_t_p, ptr+1)[0]
		ptr = ptr + 4
		if ptr >= endptr then break end
		if bank[chunkType] then
			error("bank "..tostring(bankNo).." has two of chunk "..tostring(chunkType))
		end
		bank[chunkType] = ffi.string(ptr, chunkSize)
		ptr = ptr + chunkSize
	end
	if ptr > endptr then
		error("read past end of file! ptr is "..tostring(ptr).." end is "..tostring(endptr))
	end

	for bankNo=0,7 do
		local chunks = ticbanks[bankNo]
		for _,chunkid in ipairs(table.keys(chunks or {})) do
			print('got bank', bankNo, 'chunk', chunkid, 'size', #chunks[chunkid])
		end
	end

	-- how should I do extensible memory?
	-- like tic80? multiple banks
	-- or just have memory freeform and let you use it for whatever?
	-- or do like tic80 and store a collection of chunks?
	-- or worst case, do I just have multiple ROM copies in a row?  cuz there would be lots of wasted space I think...
	-- but then how to change my cart file format?
	-- follow TIC-80's lead and use custom PNG chunks?

	-- TODO what if we get mutiple?
	local spriteFlagCode = table()

	local code = table()
	for bankNo=0,7 do
		local bankpath = basepath
		if bankNo > 0 then
			bankpath = basepath/tostring(bankNo)
			bankpath:mkdir()
		end
		local chunks = ticbanks[bankNo] or {}

		-- save the palettes
		local palette = assert.len(table{
			{0x00, 0x00, 0x00, 0xff},
			{0x56, 0x2b, 0x5a, 0xff},
			{0xa4, 0x46, 0x54, 0xff},
			{0xe0, 0x82, 0x60, 0xff},
			{0xf7, 0xce, 0x82, 0xff},
			{0xb7, 0xed, 0x80, 0xff},
			{0x60, 0xb4, 0x6c, 0xff},
			{0x3b, 0x70, 0x78, 0xff},
			{0x2b, 0x37, 0x6b, 0xff},
			{0x41, 0x5f, 0xc2, 0xff},
			{0x5c, 0xa5, 0xef, 0xff},
			{0x93, 0xec, 0xf5, 0xff},
			{0xf4, 0xf4, 0xf4, 0xff},
			{0x99, 0xaf, 0xc0, 0xff},
			{0x5a, 0x6c, 0x84, 0xff},
			{0x34, 0x3c, 0x55, 0xff},
		}:rep(15)
		-- then add the system palette at the end for the editor
		:append{
			{0x00, 0x00, 0x00, 0x00},
			{0x56, 0x2b, 0x5a, 0xff},
			{0xa4, 0x46, 0x54, 0xff},
			{0xe0, 0x82, 0x60, 0xff},
			{0xf7, 0xce, 0x82, 0xff},
			{0xb7, 0xed, 0x80, 0xff},
			{0x60, 0xb4, 0x6c, 0xff},
			{0x3b, 0x70, 0x78, 0xff},
			{0x2b, 0x37, 0x6b, 0xff},
			{0x41, 0x5f, 0xc2, 0xff},
			{0x5c, 0xa5, 0xef, 0xff},
			{0x93, 0xec, 0xf5, 0xff},
			{0xf4, 0xf4, 0xf4, 0xff},
			{0x99, 0xaf, 0xc0, 0xff},
			{0x5a, 0x6c, 0x84, 0xff},
			{0x34, 0x3c, 0x55, 0xff},
		}, 16*16)

		if chunks[12] then	-- CHUNK_PALETTE
			-- https://github.com/nesbox/TIC-80/wiki/.tic-File-Format#palette
			-- "This represents the palette data... In 0.70.6 and above, each bank gets its own palette."
			-- how many banks can we have? how many banks do most carts have?
			-- "This chunk type is 96 bytes long: 48 bytes for the SCN palette, followed by 48 bytes for the OVR palette"
			-- what if it's only 48 bytes?  are the 2nd 48 bytes zeroes, or default? default I think.
			local data = chunks[12]
			for i=0,#data-1 do
				local rgbindex = i%3
				local colorindex = (i-rgbindex)/3
				assert.lt(colorindex, 256)
				local v = data:byte(i+1)
				palette[colorindex+1][rgbindex+1] = v
			end
		end

		savePal(palette, bankpath'palette.png')

		local function chunkToImage(data)
			-- how is it stored ... raw? compressed? raw until all zeroes remain ... lol no lzw compression
			local subimg = Image(128, 128, 1, uint8_t):clear()
			local ptr = ffi.cast(uint8_t_p, data)
			assert(#data <= subimg.width * subimg.height)
			for i=0,#data-1 do
				-- extract as 4bpp
				-- TODO maybe keep 2bpp and 1bpp copies as well
				-- is it stored as sequential sprites, or is it one giant texture like pico8?
				-- looks like TIC-80 is a lot more like a proper console than Pico8
				local spriteIndex = i >> 5
				local x = (i & 3) << 1
				local y = (i >> 2) & 7
				local spriteX = spriteIndex & 0xf
				local spriteY = spriteIndex >> 4
				local dstx = x + (spriteX << 3)
				local dsty = y + (spriteY << 3)
				assert(0 <= dstx and dstx < subimg.width)
				assert(0 <= dsty and dsty < subimg.height)
				local destindex = dstx + subimg.width * dsty
				assert(0 <= destindex and destindex < subimg.width * subimg.height)
				subimg.buffer[destindex] = ptr[i] & 0xf
				subimg.buffer[destindex+1] = ptr[i] >> 4
			end
			local image = Image(spriteSheetSize.x, spriteSheetSize.y, 1, uint8_t)
				:clear()
				:pasteInto{image=subimg, x=0, y=0}
			image.palette = palette
			return image
		end

		if chunks[1] then	-- CHUNK_TILES / bank 8
			chunkToImage(chunks[1]):save(bankpath'sheet1.png'.path)
		end
		if chunks[2] then	-- CHUNK_SPRITES / bank 8
			chunkToImage(chunks[2]):save(bankpath'sheet.png'.path)
		end
		if chunks[4] then	-- CHUNK_MAP / bank 8
			-- copy tilemap, 0x7F7F worth of data
			local srcw, srch = 240, 136
			assert.ge(tilemapSize.x, srcw)
			assert.ge(tilemapSize.y, srch)
			local image = Image(tilemapSize.x, tilemapSize.y, 3, uint8_t):clear()
			local data = chunks[4]
			local ptr = ffi.cast(uint8_t_p, data)
			for i=0,#data-1 do
				-- change from 240x136 to 256x256
				local x = i % srcw
				local y = (i - x) / srcw
				-- change sprite index from 16x16 to 32x32
				image.buffer[0 + 3 * (x + image.width * y)] = (0x0f & ptr[i]) | ((0xf0 & ptr[i]) << 1)
			end
			image:save(bankpath'tilemap.png'.path)
		end

		if chunks[5] then	-- CHUNK_CODE / bank 8
			-- does code have to be parseable per chunk, or can words get split across chunk/bank boundaries?
			code:insert(chunks[5])
		end
		if chunks[6] then	-- CHUNK_FLAGS / bank 8
			-- afaik this is sprite flags like pico8 has.  interesting that it was added later to TIC-80, I wonder if it was only added as a compat feature, or by request of pico8 users.
			local flagSrc = chunks[6]
			assert.le(#flagSrc, 512)
			spriteFlagCode:insert(1, 'sprFlags'..(bankNo==0 and '' or bankNo)..'={\n'
				..range(0,#flagSrc-1):mapi(function(index)
					local s = ('0x%02x,'):format(flagSrc:byte(index+1))
					if index==0 then s='[0]='..s end
					if index & 0xf == 0xf then s = s .. '\n' end
					return s
				end):concat()
				..'}\n'
			)
		end
		if chunks[9] then	-- CHUNK_SAMPLES / bank 8
			-- sfx data ...
		end
		if chunks[10] then	-- CHUNK_WAVEFORM
			-- wave-table data ...
		end
		if chunks[14] then	-- CHUNK_MUSIC / bank 8
		end
		if chunks[15] then	-- CHUNK_PATTERNS / bank 8
		end
		if chunks[17] then	-- CHUNK_DEFAULT
		end
		if chunks[18] then	-- CHUNK_SCREEN / bank 8
		end
		if chunks[19] then	-- CHUNK_BINARY / bank 4
		end
		if chunks[3] then	-- CHUNK_COVER_DEP		deprecated as of 0.90
			print("!!!WARNING!!! found deprecated CHUNK_COVER_DEP")
		end
		if chunks[13] then	-- CHUNK_PATTERNS_DEP / bank 8	deprecated as of 0.80
			print("!!!WARNING!!! found deprecated CHUNK_PATTERNS_DEP")
		end
		if chunks[16] then	-- CHUNK_CODE_ZIP	deprecated as of 1.00
			print("!!!WARNING!!! found deprecated CHUNK_CODE_ZIP")
		end
	end

	basepath'persist.bin':write(('\0'):rep(0x400))

	code = table{
		'-- begin compat layer',
		spriteFlagCode:concat'\n',
		assert(path'n9a_tic_glue.lua':read()),
		'-- end compat layer',
	}:append(
		code
	):append{
		'__numo9_finished(BOOT, TIC, OVR, SCN, BDR)'
	}

	code = table{
		'-- title = TIC-80: '..basepath,
		'-- saveid = '..basepath,
		'',
	}:append(code)

	basepath'code.lua':write(code:concat'\n')

	if cmd == 'ticrun' then
		assert(os.exec('luajit n9a.lua r "'..path(basepath:getname()):setext'n9'..'"'))
	end

elseif cmd == 'nes' or cmd == 'nesrun' then

	local nespath = rundir/fn
	local baseNameAndDir, ext = nespath:getext()
	assert.eq(ext, 'nes')
	local basepath = select(2, baseNameAndDir:getdir())
	local origname = basepath.path
	basepath.path = basepath .. '_nes'
	basepath:mkdir()
	assert(basepath:isdir())

	local data = assert(nespath:read())
	local ptr = ffi.cast(uint8_t_p, data)
	local endptr = ptr + #data

	-- put the header in another data so the addressing doesnt mess up stuff?
	local header = data:sub(1, 0x10)
	data = data:sub(0x10+1)

	local nes_PRG_ROM_size = header:byte(4+1) << 14
	print('nes_PRG_ROM_size', ('0x%x'):format(nes_PRG_ROM_size))
	local nes_CHR_ROM_size = header:byte(5+1) << 13
	print('nes_CHR_ROM_size', ('0x%x'):format(nes_CHR_ROM_size))
	if header:byte(6+1) & 2 ~= 0 then
		header = header .. data:sub(1, 0x200)
		data = data:sub(0x200+1)
	end

	if #data ~= nes_PRG_ROM_size + nes_CHR_ROM_size then
		print('data excluding header size: '..#data)
		print('PRG+CHR size '..nes_PRG_ROM_size + nes_CHR_ROM_size)
		print"TODO there's some extra data idk about in the .nes file."
	end
	local ROM = data:sub(1, nes_PRG_ROM_size)

	-- so wait
	-- addressing of ROM starts at $8000
	-- so is $0000-$7FFF RAM then ...
	local RAMROM = ('\0'):rep(0x8000)..ROM
	basepath'data.bin':write(RAMROM)
	basepath'rom.hex':write(string.hexdump(RAMROM))


	local CHR_ROM_size = 0x4000
	assert.le(nes_CHR_ROM_size, CHR_ROM_size)	-- assert our CHR ROM is less than VRAM size ... ?
	local VRAM = data:sub(nes_PRG_ROM_size+1)

	-- only after reading whats available to NuMo9 resources, then fill to the VRAM total size and write out
	VRAM = VRAM .. ('\0'):rep(CHR_ROM_size - #VRAM)

	-- "startup vram palette" wait does ths mean I won't find vram > 0x2000 in size?
	-- From https://github.com/christopherpow/nes-test-roms/blob/master/blargg_ppu_tests_2005.09.15b/source/power_up_palette.asm
	for i,v in ipairs{
		0x09, 0x01, 0x00, 0x01, 0x00, 0x02, 0x02, 0x0D, 0x08, 0x10, 0x08, 0x24, 0x00, 0x00, 0x04, 0x2C,
        0x09, 0x01, 0x34, 0x03, 0x00, 0x04, 0x00, 0x14, 0x08, 0x3A, 0x00, 0x02, 0x00, 0x20, 0x2C, 0x08
	} do
		ffi.cast(uint8_t_p, VRAM)[i-1 + 0x3F00] = v
		-- and with this, init the palette
	end

	basepath'data1.bin':write(VRAM)



	-- https://www.nesdev.org/wiki/PPU_palettes
	-- from https://github.com/Gumball2415/pally/blob/main/docs/NESDev/2C02G_wiki_palette_page.txt
	local palette = table{
		0x626262, 0x001C95, 0x1904AC, 0x42009D, 0x61006B, 0x6E0025, 0x650500, 0x491E00, 0x223700, 0x004900, 0x004F00, 0x004816, 0x00355E, 0x000000, 0x000000, 0x000000,
		0xABABAB, 0x0C4EDB, 0x3D2EFF, 0x7115F3, 0x9B0BB9, 0xB01262, 0xA92704, 0x894600, 0x576600, 0x237F00, 0x008900, 0x008332, 0x006D90, 0x000000, 0x000000, 0x000000,
		0xFFFFFF, 0x57A5FF, 0x8287FF, 0xB46DFF, 0xDF60FF, 0xF863C6, 0xF8746D, 0xDE9020, 0xB3AE00, 0x81C800, 0x56D522, 0x3DD36F, 0x3EC1C8, 0x4E4E4E, 0x000000, 0x000000,
		0xFFFFFF, 0xBEE0FF, 0xCDD4FF, 0xE0CAFF, 0xF1C4FF, 0xFCC4EF, 0xFDCACE, 0xF5D4AF, 0xE6DF9C, 0xD3E99A, 0xC2EFA8, 0xB7EFC4, 0xB6EAE5, 0xB8B8B8, 0x000000, 0x000000,
	}:mapi(function(c)
		local r = c >> 16
		local g = 0xFF & (c >> 8)
		local b = 0xFF & c
		return {r,g,b,0xFF}
	end)
	:rep(4)	-- 64 -> 256


	-- fill in anything from VRAM
	for i=0x3F00,0x3F1F do
		-- also in n9a_nes_glue.lua
		local palindex = (i - 0x3F00)
		local v = VRAM:byte(i+1)
		--palindex &= 0xf	-- mirror? or nah?
		palette[palindex+1] = table(palette[(0xC0 | (v & 0x3F))+1])
	end

	-- convert palette array to image ... also in p8 above
	savePal(palette, basepath'palette.png')

	-- copy our pictures into the sprite sheet
	local sheetImg = Image(256, 256, 1, uint8_t)
	ffi.fill(sheetImg.buffer, sheetImg:getBufferSize())
	for i=0,0x1FFF do
		local v = VRAM:byte(i+1)
		-- duplicated from n9a_nes_glue.lua nespoke PPUMemPtr < 0x2000  :
		local y = 0x7 & i		-- bits 012 = row
		local hi = 1 & (i >> 3)	-- bit 3 = hi bit
		local sprIndex = i >> 4
		local sprX = 0x1F & sprIndex
		local sprY = sprIndex >> 5
--trace('...to sprIndex='..sprIndex..' sprX='..sprX..' sprY='..sprY..' hi='..hi)
		for x=0,7 do
			local addr = (x | (sprX << 3))
				| ((y | (sprY << 3)) << 8)
			local pix = sheetImg.buffer[addr]
			pix = pix & ~(1 << hi)
			pix = pix | ((1 & (v >> (7 - x))) << hi)
			sheetImg.buffer[addr] = pix
		end
	end
	sheetImg.palette = palette
	sheetImg:save(basepath'sheet.png'.path)

	local tileSheetImg = Image(256,256,1,uint8_t)
	ffi.fill(tileSheetImg.buffer, tileSheetImg:getBufferSize())
	tileSheetImg:save(basepath'sheet1.png'.path)

	-- do ROMs come with initialized tilemaps? #CHR > 0x2000 ?
	local tilemapImg = Image(256, 256, 3, uint8_t)
	ffi.fill(tilemapImg.buffer, tilemapImg:getBufferSize())
	for i=0x2000,0x3FFF do
		local v = VRAM:byte(i+1)

		local tileIndex = 3 & (i >> 10)
		local pageaddr = 0x3FF & i
		--if pageaddr < 960 then
			local x = 0x1f & pageaddr
			local y = pageaddr >> 5
			-- 32x30 tilemap
			tilemapImg.buffer[3 * (
				x | ((tileIndex & 1) << 5)
				| ((y | ((tileIndex & 2) << 4)) << 8)
			)] = v
		--else
			-- attribute-flags
		--end
	end
	tilemapImg:save(basepath'tilemap.png'.path)

	-- put the nes file header here in case we need it
	basepath'data2.bin':write(header)

	local OAM_RAM_size = 0x100
	local cartRAMSize = 0x2000

	-- 256 bytes for PPU OAM
	basepath'data3.bin':write(('\0'):rep(OAM_RAM_size))

	-- persistent ram of 0x2000
	basepath'persist.bin':write(('\0'):rep(cartRAMSize))

	local code = table{
		'-- begin compat layer',
		assert(path'n9a_nes_glue.lua':read()),
		'-- end compat layer',
	}

	code = table{
		'-- title = NES: '..origname,
		'-- saveid = '..basepath,
		'',
	}:append(code)

	basepath'code.lua':write(code:concat'\n')

	-- TODO TODO instead, disasm the asm, and transpile it into Lua instructions.

	if cmd == 'nesrun' then
		assert(os.exec('luajit n9a.lua r "'..path(basepath:getname()):setext'n9'..'"'))
	end

else

	error("unknown cmd "..tostring(cmd))

end

print'done'
