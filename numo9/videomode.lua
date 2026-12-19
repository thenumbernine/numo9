--[[
ok flowchart on how our rendering is supposed to work ...

FC API draw commands: `AppVideo:triBuf_flushButDontClear`
input:
	- sceneObj: app.triBuf_sceneObj, assigned upon typically assigned to app.vertexBufCPU / app.vertexBufGPU
	- textures: ... each is assigned upon AppVideo:triBuf_prepAddTri()
		- app.lastPaletteTex ... usu app.blobs.palette[i].ramgpu.tex
		- app.lastSheetTex ... usu app.blobs.sheet[i].ramgpu.tex
		- app.lastTilemapTex ... usu app.blobs.tilemap[i].ramgpu.tex (optional, only for tilemap() calls)
		- app.lastAnimSheetTex ... usu app.blobs.animsheet[i].ramgpu.tex
		- app.lastNormalMapTex ... from AppVideo:getNormalMapTex()
shader:
	- applies bumpmapping over solid-normals where `HD2DFlags_useBumpMap` is set
output:
	- videoMode.fb
		- depth: videoMode.framebufferDepthTex as GL_DEPTH_COMPONENT32F attached to depth ... hmm its not read from, is it?  nah.
		- color0: videoMode.framebufferRAM.tex ("framebufferTex" in GLSL) attached to 0 for underlying color ...
			- RGB565 => GL_RGB565
			- 8bppIndex => GL_R8UI
			- RGB332 => GL_R8UI
		- color1: videoMode.framebufferNormalTex GL_RGBA32F attached to color 1
		- color2: videoMode.framebufferPosTex GL_RGBA32F attached to color 2

separate, if `HD2DFlags_lightingCastShadows` is set then per-draw-flush, per-light the scene is rendered from the light's view:
input:
	- sceneObj: same as FC API draw
	- textures: same as FC API draw: `AppVideo:triBuf_flushButDontClear`
output:
	- app.lightmapFB
		- depth: app.lightDepthTex GL_DEPTH_COMPONENT32F attached to depth
		- (nothing attached to color ...)
			- ... TODO I can save some calcs by copying the whole ubershader and just cut out all the color stuff, and just only do depth read/writes here.
			- but there is a lot of alpha-based discard so it might not be that much less calcs ...

in AppVideo:updateHD2DPass:

bakeRGBPP/bakeRGBBlitObj:
videoMode.framebufferRAM.tex -> decode indexed mode or rgb332 into `rgbaTempTex` -> `prevTex`
(not needed for RGB565, only for 8bppIndexed and RGB332)
input:
	- sceneObj: videoMode.bakeRGBBlitObj
		- geometry: app.quadGeom
output:
	- videoMode.bakeRGBPP.fbo
		- videoMode.bakeRGBPP:cur() -> prevTex

if the following HD2D flags are set...
	HD2DFlags_useSSAO (per-fragment)
	HD2DFlags_lightingApplyToSurface (per-fragment)
	(... should this be for dynamic lights or for SSAO lights?
		... or a separate flag?)
...then apply ssao lighting:
input:
	- sceneObj: videoMode.calcSSAOBlitObj
		- geometry: app.quadGeom
	- textures:
		- 0: videoMode.framebufferNormalTex -> worldNormal
		- 1: videoMode.framebufferPosTex -> worldCoordAndClipDepth
		- 2: app.ssaoUnitCircleNoiseTex, for SSAO
		- 3: app.lightDepthTex
shader:
	- applies SSAO where `HD2DFlags_useSSAO` is set
output:
	- videoMode.calcSSAOPP.fbo
		- color0: videoMode.calcSSAOPP:cur() GL_RGBA32F for light color scale

if the following HD2D flags are set...
(I think I'll only run this if any of those flags are set when `flushHD2D` is called or end-of-frame is reached.)
	HD2DFlags_lightingApplyToSurface (per-fragment)
	HD2DFlags_calcFromLightMap (per-fragment), i.e. apply lightmap shadows
	HD2DFlags_calcFromLights (per-fragment), i.e. accum light amb diff spec calcs
... then apply lighting:
input:
	- sceneObj: videoMode.calcLightBlitObj
		- geometry: app.quadGeom
	- textures:
		- 0: videoMode.framebufferNormalTex -> worldNormal
		- 1: videoMode.framebufferPosTex -> worldCoordAndClipDepth
		- 3: app.lightDepthTex
		- 4: calcSSAOPP:cur()
shader:
	- applies light where `HD2DFlags_lightingApplyToSurface` is set on `worldNormal.w`
	- `HD2DFlags_calcFromLightMap` flag = occlude shadows
	- `HD2DFlags_calcFromLights` flag = accum light amb diff spec
output:
	- videoMode.calcLightPP.fbo
		- color0: videoMode.calcLightPP:cur() GL_RGBA32F for light color scale

combine color & lighting when lighting is used
input:
	- sceneObj: videoMode.applyLightCalcsBlitObj
		- geometry: app.quadGeom
	- textures:
		- 0: videoMode.framebufferRAM.tex (TODO replace with prevTex = rgbaTempTex)
		- 1: videoMode.framebufferPosTex,
		- 2: videoMode.calcLightPP:cur()
		- 3: (indexed only): app.blobs.palette[1+app.ram.paletteBlobIndex].ramgpu.tex
output:
	- videoMode.appliedLightPP.fbo
		- color0: videoMode.appliedLightPP:cur() -> prevTex

... apply HDR bloom
input:
	- sceneObj: videoMode.hdrBlitObj
		- geometry: app.quadGeom
	- textures:
		- 0: prevTex = videoMode.appliedLightPP:cur()
shader:
	- applies HDR where `HD2DFlags_useHDR` is set
output:
	- videoMode.hdrPP.fbo
		- color0: videoMode.hdrPP:cur() -> prevTex

... apply DoF blur
input:
	- sceneObj: videoMode.dofBlitObj
		- geometry: app.quadGeom
	- textures:
		- 0: prevTex = videoMode.hdrPP:cur() or videoMode.appliedLightPP:cur()
shader:
	- applies DoF where `HD2DFlags_useDoF` is set
output:
	- videoMode.dofPP.fbo
		- color0: videoMode.dofPP:cur() -> prevTex

TODO here: if any HD2D passes were applied:
- if we are in RGB332 mode, write prevTex back to videoMode.framebufferRAM.tex)
- if we are in Indexed mode, write prevTex back to videoMode.framebufferRAM.tex using GPU-quantization)
... will it be worth the slowdown(if any) to do this?

last in App:update end-of-frame:
input:
	- sceneObj: videoMode.finalBlitScreenObj ...
		- geometry: app.quadGeom
	- textures:
		- ... used to be self.appliedLightPP:cur()
		... but now that is always pushed/popped??
			and its always self.currentVideoMode.framebufferRAM.tex ...
output: no FB used, drawn direct to screen.

--]]
local ffi = require 'ffi'
local template = require 'template'
local assert = require 'ext.assert'
local table = require 'ext.table'
local class = require 'ext.class'
local vec2i = require 'vec-ffi.vec2i'
local vec2f = require 'vec-ffi.vec2f'
local vec3f = require 'vec-ffi.vec3f'
local vec4us = require 'vec-ffi.vec4us'
local vec4f = require 'vec-ffi.vec4f'
local vec4i = require 'vec-ffi.vec4i'
local vec4x4fcol = require 'vec-ffi.vec4x4fcol'
local Image = require 'image'
local gl = require 'gl'
local glnumber = require 'gl.number'
local GLFramebuffer = require 'gl.framebuffer'
local GLTex2D = require 'gl.tex2d'
local GLUniformBuffer = require 'gl.uniformbuffer'
local GLTypes = require 'gl.types'
local GLSceneObject = require 'gl.sceneobject'
local GLPingPong = require 'gl.pingpong'

local RAMGPUTex = require 'numo9.ramgpu'


local numo9_rom = require 'numo9.rom'
local tilemapSize = numo9_rom.tilemapSize
local paletteSize = numo9_rom.paletteSize
local framebufferAddr = numo9_rom.framebufferAddr
local maxLights = numo9_rom.maxLights


local uint8_t_p = ffi.typeof'uint8_t*'


local struct = require 'struct'
local Numo9Vertex = struct{
	name = 'Numo9Vertex',
	fields = {
		{name='vertex', type='vec3f'},
		{name='texcoord', type='vec2f'},
		{name='normal', type='vec3f'},	-- df/dw <-> df/du x df/dv
		{name='tangent', type='vec3f'},	-- df/du <-> normal x tangent = bitangent
		{name='extra', type='vec4us'},
		{name='box', type='vec4f'},
	},
}

ffi.cdef[[
typedef struct calcLightBlit_light_t {
	vec4x4fcol viewProjMat;		// used for light depth coord transform, and for determining the light pos
	vec4f region;               // uint16_t[4] x y w h / (lightmapWidth, lightmapHeight)
	vec4f ambientColor;         // per light ambient (is attenuated, so its diffuse without dot product dependency).
	vec4f diffuseColor;         // = vec3(1., 1., 1.);
	vec4f specularColor;        // = vec3(.6, .5, .4, 30.);	// w = shininess
	vec4f distAtten;            // vec3(const, linear, quadratic) attenuation
	vec4f viewPos;              // translation components of inverse-view-matrix of the light
	vec4f negViewDir;           // negative-z-axis of inverse-view-matrix of the light
	vec2f cosAngleRange;        // cosine(outer angle), 1 / (cosine(inner angle) - cosine(outer angle)) = {0,1}
	int32_t enabled;
	int32_t hitNextIndex;
} calcLightBlit_light_t;
]]
--DEBUG:print("ffi.sizeof'calcLightBlit_light_t'", ffi.sizeof'calcLightBlit_light_t')

ffi.cdef(template([[
typedef struct calcLightBlit_fragUni_t {

	calcLightBlit_light_t lights[<?=maxLights?>];

	// lighting variables in RAM:

	vec3f lightAmbientColor;	// overall ambient level
	int32_t numLights;

	vec3f drawViewPos;
	int debugDraw;

} calcLightBlit_fragUni_t;
]], {
	maxLights = maxLights,
}))
--DEBUG:print("ffi.sizeof'calcLightBlit_fragUni_t'", ffi.sizeof'calcLightBlit_fragUni_t')

local VideoMode = class()

function VideoMode:init(args)
	for k,v in pairs(args) do self[k] = v end

	self.formatDesc = self.width..'x'..self.height..'x'..self.format
end

--[[
only on request, build the framebuffers, shaders, etc
--]]
function VideoMode:build()
	-- see if its already built
	if self.built then return end

	self:buildFramebuffers()
	self:buildUberShader()

	self.built = true
end

function VideoMode:buildFramebuffers()
	local app = self.app

	-- push and pop any currently-bound FBO
	-- this can happen if a runThread calls mode()
	if app.inUpdateCallback then
		app.currentVideoMode.fb:unbind()
	end

	local width, height = self.width, self.height
	local internalFormat, gltype

	-- this is Image # channels with the ctypeForGLType, not the # rgb channels
	-- i.e. RGB565 ctypeForGLType is uint16_t, so that would be just 1 channel of uint16_t
	-- whereas RGB8 ctypeForGLType is uint8_t, so that would be 3 channels
	local channels = 1
	if self.useNativeOutput then
		internalFormat = gl.GL_RGB8
		--internalFormat = gl.GL_RGB32F	-- does using a float buffer look any better? hmmm
		channels = 3
	elseif self.format == 'RGB565' then
		-- framebuffer is 16bpp rgb565 -- used for mode-0
		-- [[
		internalFormat = gl.GL_RGB565
		gltype = gl.GL_UNSIGNED_SHORT_5_6_5	-- for an internalFormat there are multiple gltype's so pick this one
		--]]
		--[[
		-- TODO do this but in doing so the framebuffer fragment vec4 turns into a uvec4
		-- and then the reads from u16_to_5551_uvec4() which output vec4 no longer fit
		-- ... hmm ...
		-- ... but if I do this then the 565 hardware-blending no longer works, and I'd have to do that blending manually ...
		internalFormat = internalFormat5551
		--]]
	elseif self.format == '8bppIndex'
	or self.format == 'RGB332'
	then
		-- framebuffer is 8bpp indexed -- used for mode-1, mode-2
		internalFormat = gl.GL_R8UI
		-- hmm TODO maybe
		-- if you want blending with RGB332 then you can use GL_R3_G3_B2 ...
		-- but it's not in GLES3/WebGL2
	elseif self.format == '4bppIndex' then
		-- here's where exceptions need to be made ...
		-- hmm, so when I draw sprites, I've got to shrink coords by half their size ... ?
		-- and then track whether we are in the lo vs hi nibble ... ?
		-- and somehow preserve the upper/lower nibbles on the sprite edges?
		-- maybe this is too tedious ...
		internalFormat = gl.GL_R8UI
		--width = (width >> 1) + (width & 1)
	else
		error("unknown format "..tostring(self.format))
	end

	-- framebuffer for rendering geometry to 'framebufferRAM.tex' + framebufferDepthTex + framebufferNormalTex + framebufferPosTex
	self.fb = GLFramebuffer{
		width = self.width,
		height = self.height,
	}

	self.fb:drawBuffers(
		gl.GL_COLOR_ATTACHMENT0,	-- fragColor
		gl.GL_COLOR_ATTACHMENT1,	-- fragNormal
		gl.GL_COLOR_ATTACHMENT2)	-- fragPos
	self.fb:unbind()

	-- make a depth tex per size
	self.fb:bind()
	self.framebufferDepthTex = GLTex2D{
		--internalFormat = gl.GL_DEPTH_COMPONENT,
		-- gles3 needs a specific type ...
		--internalFormat = gl.GL_DEPTH_COMPONENT16,
		--internalFormat = gl.GL_DEPTH_COMPONENT24,
		internalFormat = gl.GL_DEPTH_COMPONENT32F,
		width = self.width,
		height = self.height,
		format = gl.GL_DEPTH_COMPONENT,
		type = gl.GL_FLOAT,
		minFilter = gl.GL_NEAREST,
		magFilter = gl.GL_NEAREST,
		wrap = {
			s = gl.GL_CLAMP_TO_EDGE,
			t = gl.GL_CLAMP_TO_EDGE,
		},
	}
	gl.glFramebufferTexture2D(gl.GL_FRAMEBUFFER, gl.GL_DEPTH_ATTACHMENT, gl.GL_TEXTURE_2D, self.framebufferDepthTex.id, 0)
	self.framebufferDepthTex:unbind()
	self.fb:unbind()

	-- while we're here, attach a normalmap as well, for "hardware"-based post-processing lighting effects?
	-- make a FBO normalmap per size.
	-- Don't store it in fantasy-console "hardware" RAM just yet.
	-- For now it's just going to be accessible by a single switch in RAM.
	self.framebufferNormalTex = GLTex2D{
		width = width,
		height = height,
		-- 4th component holds 'HD2DFlags' for this geom at this fragment
		internalFormat = gl.GL_RGBA32F,
		format = gl.GL_RGBA,
		type = gl.GL_FLOAT,

		minFilter = gl.GL_NEAREST,
		--magFilter = gl.GL_NEAREST,
		magFilter = gl.GL_LINEAR,	-- maybe take off some sharp edges of the lighting?
		wrap = {
			s = gl.GL_CLAMP_TO_EDGE,
			t = gl.GL_CLAMP_TO_EDGE,
		},
	}:unbind()
	self.fb:bind()
		:setColorAttachmentTex2D(self.framebufferNormalTex.id, 1, self.framebufferNormalTex.target)
		:unbind()

	self.framebufferPosTex = GLTex2D{
		width = width,
		height = height,
		-- 4th component holds clip-coord z, since SSAO needs to sample that a lot
		internalFormat = gl.GL_RGBA32F,
		format = gl.GL_RGBA,
		type = gl.GL_FLOAT,

		minFilter = gl.GL_NEAREST,
		magFilter = gl.GL_NEAREST,
		--magFilter = gl.GL_LINEAR,	-- maybe take off some sharp edges of the lighting?
		wrap = {
			s = gl.GL_CLAMP_TO_EDGE,
			t = gl.GL_CLAMP_TO_EDGE,
		},
	}:unbind()
	self.fb:bind()
		:setColorAttachmentTex2D(self.framebufferPosTex.id, 2, self.framebufferPosTex.target)
		:unbind()

	-- this shares between 8bppIndexed (R8UI) and RGB322 (R8UI)
	do
		-- is specified for GL_UNSIGNED_SHORT_5_6_5.
		-- otherwise falls back to default based on internalFormat
		-- set this here so we can determine .ctype for the ctor.
		-- TODO determine ctype = GLTypes.ctypeForGLType in RAMGPU ctor?)
		local formatInfo = assert.index(GLTex2D.formatInfoForInternalFormat, internalFormat)
		gltype = gltype or formatInfo.types[1]  -- there are multiple, so let the caller override

		if self.useNativeOutput then
			-- make a fake-wrapper that doesn't connect to the address space and does nothing for flushing to/from CPU
			self.framebufferRAM = setmetatable({}, RAMGPUTex)
			self.framebufferRAM.addr = 0
			self.framebufferRAM.addrEnd = 0

			local ctype = assert.index(GLTypes.ctypeForGLType, gltype)
			local image = Image(width, height, channels, ctype)
			self.framebufferRAM.image = image

			self.framebufferRAM.tex = GLTex2D{
				internalFormat = internalFormat,
				format = formatInfo.format,
				type = gltype,

				width = width,
				height = height,
				wrap = {
					s = gl.GL_CLAMP_TO_EDGE,
					t = gl.GL_CLAMP_TO_EDGE,
				},
				magFilter = gl.GL_NEAREST,
				minFilter = gl.GL_NEAREST,
				data = ffi.cast(uint8_t_p, image.buffer),
			}

			function self.framebufferRAM:delete() return false end	-- :delete() is called on sheet/font/palette RAMGPU's between cart loading/unloading
			function self.framebufferRAM:overlaps() return false end
			function self.framebufferRAM:checkDirtyCPU()
				self.dirtyCPU = false
			end
			function self.framebufferRAM:checkDirtyGPU()
				self.dirtyGPU = false
			end
			function self.framebufferRAM:updateAddr(newaddr) end
		else
			self.framebufferRAM = RAMGPUTex{
				app = app,
				addr = framebufferAddr,
				width = width,
				height = height,
				channels = channels,
				internalFormat = internalFormat,
				glformat = formatInfo.format,
				gltype = gltype,
				ctype = assert.index(GLTypes.ctypeForGLType, gltype),
				wrap = {
					s = gl.GL_CLAMP_TO_EDGE,
					t = gl.GL_CLAMP_TO_EDGE,
				},
				magFilter = gl.GL_NEAREST,
				minFilter = gl.GL_NEAREST,
			}
		end
	end

-- [[ do this here?
-- wait aren't the fb's shared between video modes?
	self.fb:bind()
		:setColorAttachmentTex2D(self.framebufferRAM.tex.id, 0, self.framebufferRAM.tex.target)
		:unbind()
--]]

	-- hmm this is becoming a mess ...
	-- link the fbRAM to its respective .fb so that , when we checkDirtyGPU and have to readPixels, it can use its own
	-- hmmmm
	-- can I just make one giant framebuffer and use it everywhere?
	-- or do I have to make one per screen mode's framebuffer?
	self.framebufferRAM.fb = self.fb
	-- don't bother do the same with framebufferNormalTex cuz it isn't a RAMGPU / doesn't have address space


	-- do SSAO separately so we can do it at a lower resolution than the rest of the light calcs
	local ssaoTexWidth = math.max(math.ceil(.5 * self.width), 512)
	local ssaoTexHeight = math.max(math.ceil(.5 * self.height), 512)
	self.calcSSAOPP = GLPingPong{
		numBuffers = 2,	-- so I can do filter on it
		width = ssaoTexWidth,
		height = ssaoTexHeight,
		internalFormat = gl.GL_R8, --gl.GL_R32F,
		minFilter = gl.GL_NEAREST,
		magFilter = gl.GL_NEAREST,
		wrap = {
			s = gl.GL_CLAMP_TO_EDGE,
			t = gl.GL_CLAMP_TO_EDGE,
		},
	}
	self.calcSSAOPP.fbo
		:bind()
		:drawBuffers(gl.GL_COLOR_ATTACHMENT0)
		:setColorAttachmentTex2D(self.calcSSAOPP.hist[1].id, 0)
		:setColorAttachmentTex2D(self.calcSSAOPP.hist[2].id, 1)
	gl.glViewport(0, 0, self.calcSSAOPP.width, self.calcSSAOPP.height)
	gl.glClearColor(1,1,1,1)
	gl.glClear(gl.GL_COLOR_BUFFER_BIT)
	self.calcSSAOPP.fbo
		:unbind()

	self.calcSSAOBlitObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			-- same as lots of other blits
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
void main() {
	tcv = vertex;
	gl_Position = vec4(vertex.xy * 2. - 1., 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
precision highp isampler2D;
precision highp usampler2D;	// needed by #version 300 es

in vec2 tcv;

layout(location=0) out float fragLum;

uniform <?=videoMode.framebufferNormalTex:getGLSLSamplerType()?> framebufferNormalTex;
uniform <?=videoMode.framebufferPosTex:getGLSLSamplerType()?> framebufferPosTex;
uniform <?=app.ssaoUnitCircleNoiseTex:getGLSLSamplerType()?> ssaoUnitCircleNoiseTex;

uniform mat4 drawViewMat;
uniform mat4 drawProjMat;
uniform float ssaoSampleRadius;
uniform float ssaoInfluence;

#define ssaoNumSamples <?=#app.ssaoSampleVecs?>
const vec3[ssaoNumSamples] ssaoRandomVectors = vec3[ssaoNumSamples](
<? for i,sample in ipairs(app.ssaoSampleVecs) do
?>	vec3(<?=sample.x?>, <?=sample.y?>, <?=sample.z?>)<?=i < #app.ssaoSampleVecs and ',' or ''?>
<? end
?>);

void main() {
	ivec2 tci = ivec2(gl_FragCoord);

	vec4 worldNormal = texture(framebufferNormalTex, tcv);
	int HD2DFlags = int(worldNormal.w);

	// only apply ssao if both "apply to surface" and "use ssao" are set
	if ((HD2DFlags & <?=
		ffi.C.HD2DFlags_lightingApplyToSurface
		| ffi.C.HD2DFlags_useSSAO
	?>) != <?=
		ffi.C.HD2DFlags_lightingApplyToSurface
		| ffi.C.HD2DFlags_useSSAO
	?>) {
		fragLum = 1.;
		return;
	}

	//vec3 normalizedWorldNormal = normalize(worldNormal.xyz);

	vec4 worldCoordAndClipDepth = texture(framebufferPosTex, tcv);
	vec4 worldCoord = vec4(worldCoordAndClipDepth.xyz, 1.);
	float clipDepth = worldCoordAndClipDepth.w;

	vec4 viewNormal = drawViewMat * vec4(worldNormal.xyz, 0.);
	vec3 normalizedViewNormal = normalize(viewNormal.xyz);

	// make sure normal is pointing towards the view, i.e. z+
	//if (normalizedViewNormal.z < -.05) normalizedViewNormal = -normalizedViewNormal;

	vec4 viewCoord = drawViewMat * worldCoord;

	// clipCoord = drawProjMat * viewCoord
	// ndcCoord = homogeneous(clipCoord)
	// ndcCoord should == tcv.xy * 2. - 1. .......

	// current fragment in [-1,1]^2 screen coords x clipDepth
	//vec3 viewCoord = vec3(tcv.xy * 2. - 1., clipDepth);

	vec3 rvec = vec3(texelFetch(ssaoUnitCircleNoiseTex, tci & 255, 0).xy * 2. - 1., 0.);

	// frame in view coordinates
	vec3 tangent = normalize(rvec - normalizedViewNormal * dot(rvec, normalizedViewNormal));
	vec3 bitangent = cross(normalizedViewNormal, tangent);
	mat3 tangentMatrix = mat3(tangent, bitangent, normalizedViewNormal);

	float numOccluded = 0.;
	for (int i = 0; i < ssaoNumSamples; ++i) {
		// rotate random hemisphere vector into our tangent space
		// but this is still in [-1,1]^2 screen coords x clipDepth, right?
		vec3 sampleViewCoord = viewCoord.xyz + tangentMatrix * (ssaoRandomVectors[i] * ssaoSampleRadius);
		vec4 sampleClipCoord = drawProjMat * vec4(sampleViewCoord, 1.);
		vec4 fbtc = sampleClipCoord / sampleClipCoord.w * .5 + .5;
		if (fbtc.x < 0. || fbtc.x > 1. || fbtc.y < 0. || fbtc.y > 1.) continue;
		vec3 bufferWorldPos = texture(framebufferPosTex, fbtc.xy).xyz;
		float bufferViewZ = (drawViewMat * vec4(bufferWorldPos, 1.)).z;
		float bias = ssaoSampleRadius * 0.05;
		float rangeCheck = smoothstep(0., 1., ssaoSampleRadius / abs(viewCoord.z - bufferViewZ));
		numOccluded += (bufferViewZ >= sampleViewCoord.z + bias ? 1. : 0.) * rangeCheck;
	}

	fragLum = 1. - ssaoInfluence * numOccluded / float(ssaoNumSamples);
}
]],			{
				ffi = ffi,
				app = app,
				videoMode = self,
			}),
			uniforms = {
				framebufferNormalTex = 0,
				framebufferPosTex = 1,
				ssaoUnitCircleNoiseTex = 2,
			},
		},
		texs = {
			assert(self.framebufferNormalTex),
			assert(self.framebufferPosTex),
			assert(app.ssaoUnitCircleNoiseTex),
		},
		geometry = app.quadGeom,
	}

	self.ssaoBlurObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			-- same as lots of other blits
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
void main() {
	tcv = vertex;
	gl_Position = vec4(vertex.xy * 2. - 1., 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
precision highp isampler2D;
precision highp usampler2D;	// needed by #version 300 es

layout(location=0) out float fragLum;

in vec2 tcv;

uniform <?=videoMode.calcSSAOPP:cur():getGLSLSamplerType()?> calcSSAOTex;
uniform <?=videoMode.framebufferNormalTex:getGLSLSamplerType()?> framebufferNormalTex;
uniform <?=videoMode.framebufferPosTex:getGLSLSamplerType()?> framebufferPosTex;

// offset for ssao tex sampling
uniform vec2 ofs;

//> matrix{9}:lambda(|i| math.exp(-(i-5)^2 / (2*( math.sqrt(3) )^2) )) -> (|m|m/m:sum())
const float weights[5] = float[](
<? for i,w in ipairs(app.ssaoSampleWeights) do
?>	<?=w?><?=i < #app.ssaoSampleWeights and ',' or ''?>
<? end
?>);

#define depthSharpness 10.

float pow8(float x) {
	float x2 = x*x;
	float x4 = x2*x2;
	return x4*x4;
}

void main() {
	//float depthC = texture(framebufferPosTex, tcv).w;
	//vec3 normalC = normalize(texture(framebufferNormalTex, tcv).xyz * 2. - 1.);
	float lum = texture(calcSSAOTex, tcv).r * weights[0];
	float sum = weights[0];

	vec2 tcL = tcv;
	vec2 tcR = tcv;

	for (int i = 1; i < 5; i++) {
		tcL -= ofs;
		tcR += ofs;

		float weight = weights[i];

		//float depthL = texture(framebufferPosTex, tcL).w;
		//vec3 normalL = normalize(texture(framebufferNormalTex, tcL).xyz);
		float wL = weight
			//* exp(-abs(depthC - depthL) * depthSharpness)
			//* pow8(max(0., dot(normalL, normalC)))
			;
		lum += texture(calcSSAOTex, tcL).r * wL;
		sum += wL;

		//float depthR = texture(framebufferPosTex, tcR).w;
		//vec3 normalR = normalize(texture(framebufferNormalTex, tcR).xyz);
		float wR = weight
			//* exp(-abs(depthC - depthR) * depthSharpness)
			//* pow8(max(0., dot(normalR, normalC)))
			;
		lum += texture(calcSSAOTex, tcR).r * wR;
		sum += wR;
	}

	fragLum = lum / sum;
}
]],			{
				app = app,
				videoMode = self,
			}),
			uniforms = {
				calcSSAOTex = 0,
				--framebufferNormalTex = 1,
				--framebufferPosTex = 2,
			},
		},
		uniforms = {
			ofs = {1, 0},		-- set this to {dx, 0} or {0, dy}
		},
		geometry = app.quadGeom,
	}

	-- deferred lighting framebuffer,
	-- save the light-calc stuff here too
	--
	-- TODO
	-- Google AI is retarded.
	-- No Google, it is not a good idea to downsample the SSAO buffer.  It makes tearing appear at edges' lighting.
	-- No it is not a good idea to blend it with past SSAO buffers, that makes ghosting and TV-static effects.
	-- The best I found was just 1 texture, rendered with only its info, no blurring, no past iterations, no miplevels, no other resolutions.
	-- and use it in the final pass.
	-- so TODO you can replace calcLightPP with just a tex and a fbo.
	-- but meh it does package the two into one class well.
	--
	-- downsample gbuffer into here for ssao calcs and use that tex to render to the final scene
	-- TODO blending multiple buffers together doesn't seem to make that much of a difference
	-- 	but it does cause ghosting and tearing at edges.  so..
	self.calcLightPP = GLPingPong{
		numBuffers = 1,	-- just for the fbo + tex
		width = self.width,
		height = self.height,
		internalFormat = gl.GL_RGBA32F,
		minFilter = gl.GL_NEAREST,
		magFilter = gl.GL_LINEAR,
		wrap = {
			s = gl.GL_REPEAT,
			t = gl.GL_REPEAT,
		},
	}
	-- TODO put drawBuffers init in gl.pingpong ... when you dont provide a fbo?
	--  or is it even needed for single-color-attachment fbos?
	self.calcLightPP.fbo
		:bind()
		:drawBuffers(gl.GL_COLOR_ATTACHMENT0)
		:setColorAttachmentTex2D(self.calcLightPP:cur().id)
	-- but there's no need to clear it so long as all geometry gets rendered with the 'HD2DFlags' set to zero
	-- then in the light combine pass it wont combine
	gl.glViewport(0, 0, self.calcLightPP.width, self.calcLightPP.height)
	gl.glClearColor(1,1,1,1)
	gl.glClear(gl.GL_COLOR_BUFFER_BIT)
	self.calcLightPP.fbo
		:unbind()
--]]

-- [[ more deferred lighting
	-- do this after resetting video so that we have a videoMode object
	self.calcLightBlitObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
void main() {
	tcv = vertex;
	gl_Position = vec4(vertex.xy * 2. - 1., 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
precision highp isampler2D;
precision highp usampler2D;	// needed by #version 300 es

in vec2 tcv;

layout(location=0) out vec4 fragColor;

uniform <?=videoMode.framebufferNormalTex:getGLSLSamplerType()?> framebufferNormalTex;
uniform <?=videoMode.framebufferPosTex:getGLSLSamplerType()?> framebufferPosTex;
uniform <?=app.lightDepthTex:getGLSLSamplerType()?> lightDepthTex;
uniform <?=videoMode.calcSSAOPP:cur():getGLSLSamplerType()?> calcSSAOTex;

#define maxLights ]]..maxLights..[[

struct Light_t {
	mat4 viewProjMat;	// used for light depth coord transform, and for determining the light pos
	vec4 region;		// uint16_t[4] x y w h / (lightmapWidth, lightmapHeight)
	vec3 ambientColor;	// per light ambient (is attenuated, so its diffuse without dot product dependency).
	vec3 diffuseColor;	// = vec3(1., 1., 1.);
	vec4 specularColor;	// = vec3(.6, .5, .4, 30.);	// w = shininess
	vec3 distAtten;		// vec3(const, linear, quadratic) attenuation
	vec3 viewPos;		// translation components of inverse-view-matrix of the light
	vec3 negViewDir;	// negative-z-axis of inverse-view-matrix of the light
	vec2 cosAngleRange;	// cosine(outer angle), 1 / (cosine(inner angle) - cosine(outer angle)) = {0,1}
	int enabled;		// enabled-flags
	int hitNextIndex;	// next light index on light pass.  used for CSM
};

// spirv doesn't support binding,
// but I have only managed to get spirv to work with gl for compute,
// not frag or vert, so who cares about spirv.
// webgl2 <-> gles3.0 does not as well
layout(std140 /*, binding=0 */) uniform fragBlock {
	Light_t lights[maxLights];

	// lighting variables in RAM:

	vec3 lightAmbientColor;	// overall ambient level
	int numLights;

	vec3 drawViewPos;
	int debugDraw;
};	// fragBlock

void main() {

	if (debugDraw == 1) {	// debug - show the lightmap
		float l = texture(lightDepthTex, tcv).x;
		fragColor = vec4(l, l * 10., 1. - l * 100., .0);	// tell debug compositer to use this color here.
		return;
	} else if (debugDraw == 8) {
		fragColor = vec4(vec3(1., 1., 1.) * texture(calcSSAOTex, tcv).r, 1.);
		return;
	}

	vec4 worldNormal = texture(framebufferNormalTex, tcv);
	int HD2DFlags = int(worldNormal.w);
	// no lighting on this fragment
	if ((HD2DFlags & <?=ffi.C.HD2DFlags_lightingApplyToSurface?>) == 0) {
		fragColor = vec4(1., 1., 1., 1.);
		return;
	}

	vec3 normalizedWorldNormal = normalize(worldNormal.xyz);

	if (debugDraw == 2) {
		//normals remapped from [-1,1] to [0,1]
		fragColor = vec4(normalizedWorldNormal * .5 + .5, 0.);	// w=0 is debugging and means 'show the lightmap at this point'
		return;
	} else if (debugDraw == 3) {
		//normals abs'd from [-1,1] to [0,1]
		fragColor = vec4(abs(normalizedWorldNormal), 0.);
		return;
	}

	vec4 worldCoordAndClipDepth = texture(framebufferPosTex, tcv);
	vec4 worldCoord = vec4(worldCoordAndClipDepth.xyz, 1.);
	float clipDepth = worldCoordAndClipDepth.w;

	if ((HD2DFlags & <?=ffi.C.HD2DFlags_calcFromLightMap | ffi.C.HD2DFlags_calcFromLights?>) == 0) {
		// no light calcs = full light
		fragColor = vec4(1., 1., 1., 1.);
	} else {
		bool calcFromLightMap = 0 != (HD2DFlags & <?=ffi.C.HD2DFlags_calcFromLightMap?>);
		bool calcFromLights = 0 != (HD2DFlags & <?=ffi.C.HD2DFlags_calcFromLights?>);

		// start off with scene ambient
		fragColor = vec4(lightAmbientColor.xyz, 1.);

		int nextLightIndex = 1;
		for (int bailoutCounter = 0, lightIndex = 0;
			bailoutCounter < numLights && lightIndex < numLights;
			++bailoutCounter, lightIndex = nextLightIndex
		) {
			int lightEnabled = lights[lightIndex].enabled;
			nextLightIndex = lightIndex + 1;	// by default consider the next light as well
			if (0 == (lightEnabled & <?=~ffi.C.LIGHT_ENABLED_UPDATE_DEPTH_TEX?>)) continue;

			// this has to be calc'd here instead of in lightUpdateCalcs
			// so that I can determine if the light is shining on the front or back face
			vec3 surfaceToLightVec = lights[lightIndex].viewPos - worldCoord.xyz;
			float surfaceToLightDist = length(surfaceToLightVec);
			vec3 surfaceToLightNormalized = surfaceToLightVec / surfaceToLightDist;
			float cosNormalToLightAngle = dot(surfaceToLightNormalized, normalizedWorldNormal);

			// see if we are testing front or back only
			int lightFrontBack = lightEnabled & <?=ffi.C.LIGHT_ENABLED_UPDATE_CALCS_FRONT | ffi.C.LIGHT_ENABLED_UPDATE_CALCS_BACK?>;
			if (lightFrontBack == <?=ffi.C.LIGHT_ENABLED_UPDATE_CALCS_FRONT?>) {
				if (cosNormalToLightAngle < 0.) {
					continue;
				}
			} else if (lightFrontBack == <?=ffi.C.LIGHT_ENABLED_UPDATE_CALCS_BACK?>) {
				if (cosNormalToLightAngle > 0.) {
					continue;
				}
			}

			if (calcFromLightMap) {
				vec4 lightClipCoord = lights[lightIndex].viewProjMat * worldCoord;

				// frustum test before homogeneous transform
				if (!(lightClipCoord.w > 0.
					&& all(lessThanEqual(vec3(-lightClipCoord.w, -lightClipCoord.w, -lightClipCoord.w), lightClipCoord.xyz))
					&& all(lessThanEqual(lightClipCoord.xyz, vec3(lightClipCoord.w, lightClipCoord.w, lightClipCoord.w)))
				)) {
					// flag for light-on-clip vs shadow-on-clip
					if (0 == (lightEnabled & <?=ffi.C.LIGHT_ENABLED_OUTSIDE_CLIP?>)) {
						continue;
					}
					// otherwise ... oob lightmap, skip the shadow depth testing
				} else {
					vec3 lightNDCoord = lightClipCoord.xyz / lightClipCoord.w;
					vec3 lightND01Coord = lightNDCoord * .5 + .5;

					vec2 lightTC = lightND01Coord.xy * lights[lightIndex].region.zw + lights[lightIndex].region.xy;

					// in bounds
					float lightBufferDepth = texture(lightDepthTex, lightTC).x;

					// zero gets depth alias stripes
					// nonzero is dependent on the scene
					// the proper way to do this is to save the depth range per-fragment and use that here as the epsilon
//const float lightDepthTestEpsilon = 0.;		// not enough
//const float lightDepthTestEpsilon = 0.0001;	// not enough
const float lightDepthTestEpsilon = 0.001;		// works for what i'm testing atm
//const float lightDepthTestEpsilon = 0.01;

if (debugDraw == 4) {	// debug show the first light buffer
	fragColor = vec4(lightBufferDepth, .5, 1. - lightBufferDepth, 0.);	// tell debug compositer to use this color here.
	return;
} else if (debugDraw == 5) {	// debug show the first light clip depth
	fragColor = vec4(lightND01Coord.z, .5, 1. - lightND01Coord.z, 0.);	// tell debug compositer to use this color here.
	return;
} else if (debugDraw == 6) {	// debug show the first light clip depth
	float delta = lightND01Coord.z - (lightBufferDepth + lightDepthTestEpsilon);
	fragColor = vec4(.5 + delta, .5, .5 - delta, 0.);	// tell debug compositer to use this color here.
	return;
}
					// TODO normal test here as well?
					// or just in the light color calc?

					if (!(lightND01Coord.z < (lightBufferDepth + lightDepthTestEpsilon))) {
						continue;
					}
				}
			}

			if (!calcFromLights) {
				fragColor.xyz += vec3(1., 1., 1.);
			} else {
				vec3 viewDir = normalize(drawViewPos - worldCoord.xyz);

				// TODO front vs back face light flags...
//				if (cosNormalToLightAngle >= 0.)
				{

					float cos_lightToSurface_to_lightFwd = dot(
						-surfaceToLightNormalized,
						-lights[lightIndex].negViewDir);

					// TODO i need an input/output map or bias or something
					// outdoor lights need to disable this
					// and I have no way to do so ...
					// I can just do mx+b and then ... clamp range ...
					// thats 4 args ...
					// in min, in max, out min, out max
					float atten =
						// clamp this?  at least above zero... no negative lights.
						clamp(
							(cos_lightToSurface_to_lightFwd - lights[lightIndex].cosAngleRange.x)
							* lights[lightIndex].cosAngleRange.y,	// .y holds 1/(cos(inner) - cos(outer))
							0., 1.
						);

					vec3 lightColor =
						lights[lightIndex].ambientColor
						+ lights[lightIndex].diffuseColor * abs(cosNormalToLightAngle)
						// maybe you just can't do specular lighting in [0,1]^3 space ...
						// maybe I should be doing inverse-frustum-projection stuff here
						// hmmmmmmmmmm
						// I really don't want to split projection and modelview matrices ...
						+ lights[lightIndex].specularColor.xyz * pow(
							abs(dot(viewDir, reflect(-surfaceToLightNormalized, normalizedWorldNormal))),
							lights[lightIndex].specularColor.w
						);
					atten *= 1. /
						max(1e-7,
							lights[lightIndex].distAtten.x
							+ surfaceToLightDist * (lights[lightIndex].distAtten.y
								+ surfaceToLightDist * lights[lightIndex].distAtten.z
							)
						);

					// TODO scale atten by angle range

					// apply bumpmap lighting
					fragColor.xyz += lightColor * atten;

					// if we did get a hit on this light at this fragment
					// then skip past any possible CSM batch
					nextLightIndex = lights[lightIndex].hitNextIndex;
				}
			}
		}
	}

	if ((HD2DFlags & <?=ffi.C.HD2DFlags_useSSAO?>) != 0) {
		// apply ssao
		fragColor.xyz *= texture(calcSSAOTex, tcv).r;
	}
}
]],			{
				ffi = ffi,
				app = app,
				videoMode = self,
			}),
			uniforms = {
				framebufferNormalTex = 0,
				framebufferPosTex = 1,
				lightDepthTex = 2,
				calcSSAOTex = 3,
			},
		},
		-- setup bindings here since GLES3-WebGL2-ANGLE-GLSL doesn't let us set layout(bindings) like Mesa-GLES3 does
		uniformBlocks = {
			fragBlock = {
				binding = 0,
			},
		},
		texs = {
			assert(self.framebufferNormalTex),
			assert(self.framebufferPosTex),
			assert(app.lightDepthTex),
			assert(self.calcSSAOPP:cur()),
		},
		geometry = app.quadGeom,

		--[=[ TODO don't use this
		-- these are set every frame
		-- but I"m using these because I'm lazy
		-- instead just call glUniform yourself.
		uniforms = {
			lightmapRegion = {0,0,1,1},
			lightAmbientColor = {.4, .3, .2},
			lightDiffuseColor = {1, 1, 1},
			lightSpecularColor = {.6, .5, .4, 30},
		},
		--]=]
	}
	--]]

	do
		-- TODO MAYBE ... put a matching struct on CPU in ffi types
		-- allocate it here
		-- write it in uniforms
		-- and upload it all at once
		-- .. but just look how bloated the GPU memory layout is ...
		local fragBlock = self.calcLightBlitObj.program.uniformBlocks.fragBlock

		-- hmm, on some platforms / GL drivers this works, on others it doesn't ...
		assert.eq(
			ffi.sizeof'calcLightBlit_fragUni_t',
			fragBlock.dataSize,
			'sizeof(calcLightBlit_fragUni_t) vs fragBlock.dataSize'
		)
		self.fragUniCPU = ffi.new'calcLightBlit_fragUni_t'
		self.fragUniGPU = GLUniformBuffer{
			data = self.fragUniCPU,
			size = fragBlock.dataSize,
			usage = gl.GL_DYNAMIC_DRAW,
			binding = fragBlock.binding,
		}:unbind()
	end

	-- build bakeRGBPP if necessary
	self:buildColorOutputAndBlitScreenObj()

	-- and use either it or self.framebufferRAM.tex for input
	-- ... but the sampler gets rebound anyways
	-- ... and I can just assert it is a sampler2D in shader anwyays
	local rgbTex = self.format == 'RGB565'
		and assert(self.framebufferRAM.tex)
		or assert(self.bakeRGBPP:cur())

	self.applyLightCalcsBlitObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			-- I could just make a vertex shader obj of its own and link to the other programs but meh
			vertexCode = [[
layout(location=0) in vec2 vertex;
uniform mat4 mvProjMat;
void main() {
	gl_Position = mvProjMat * vec4(vertex, 0., 1.);
}
]],
-- this string can include template code that appears in all of them
-- TODO now this is just use for the lighting-application pass
			fragmentCode = template([[
precision highp sampler2D;
precision highp isampler2D;
precision highp usampler2D;	// needed by #version 300 es

layout(location=0) out vec4 fragColor;

uniform <?=rgbTex:getGLSLSamplerType()?> framebufferTex;
uniform <?=self.framebufferPosTex:getGLSLSamplerType()?> framebufferPosTex;
uniform <?=self.calcLightPP:cur():getGLSLSamplerType()?> calcLightTex;

uniform int debugDraw;

void main() {
	ivec2 tci = ivec2(gl_FragCoord);

	vec4 lightColor = texelFetch(calcLightTex, tci, 0);

	if (debugDraw == 7 || debugDraw == 8) {
		// debugging - show calcLight tex
		fragColor = vec4(lightColor.xyz, 1.);
		return;
	}

	// use lightColor.w as a flag for determining where to apply lighting.
	// notice esp in calcLightBlitObj that all the debug draws write 0 to lightColor.w
	if (lightColor.w == 0.) {
		fragColor = vec4(lightColor.xyz, 1.);
	} else {
		vec4 fbColor = texelFetch(framebufferTex, tci, 0);
		fragColor = vec4(fbColor.xyz * lightColor.xyz, 1.);
	}
}
]],			{
				self = self,
				rgbTex = rgbTex,
			}),
			uniforms = {
				debugDraw = 0,
				framebufferTex = 0,
				framebufferPosTex = 1,
				calcLightTex = 2,
			},
		},
		texs = {
			rgbTex,
			self.framebufferPosTex,
			assert(self.calcLightPP:cur()),
		},
		geometry = app.quadGeom,
		-- glUniform()'d every frame
		uniforms = {
			mvProjMat = app.blitScreenView.mvProjMat.ptr,
		},
	}


-- [=[
	-- ok TODO
	-- before we'd combine deferred-lighting buf + framebuffer and apply directly to output
	-- but now we ...
	-- (1) need to input that into hdrPP
	-- (2) can't use framebuffer cuz it doesnt have mipmapping or filterable textures
	-- so we need a new texture here to combine calcLightPP:cur() + framebufferTex
	-- ... should I build it with calcLight stuff and combine once there and then with non-hdr just render that one in the final pass?
	-- or would that be a waste / slow?
	-- thinking about it .... yes it'd be a waste for non-HDR/DOF pathway.  why blow up the format to a float?
	-- so I should bother with this only if I'm going to use HDR or DOF.
	self.appliedLightPP = GLPingPong{
		numBuffers = 1,	-- just for the fbo + tex
		width = self.width,
		height = self.height,
		-- does mipmap work with RGBA32F?
		-- ... for GLES3 ... technically ...no.
		-- how to know when it will and when it wont work?
		-- welp at least RGBA16F is textureFilterable
		internalFormat = gl.GL_RGBA16F,
		-- [[ using mipmaps for blurs
		magFilter = gl.GL_NEAREST,
		minFilter = gl.GL_LINEAR_MIPMAP_LINEAR,
		--]]
		--[[ blur with kernel
		magFilter = gl.GL_NEAREST,
		minFilter = gl.GL_NEAREST,
		--]]
		wrap = {
			s = gl.GL_REPEAT,
			t = gl.GL_REPEAT,
		},
		generateMipmap = true,
	}
	self.appliedLightPP.fbo
		:bind()
		:drawBuffers(gl.GL_COLOR_ATTACHMENT0)
		:setColorAttachmentTex2D(self.appliedLightPP:cur().id)
	gl.glClearColor(1,1,1,1)
	gl.glClear(gl.GL_COLOR_BUFFER_BIT)
	self.appliedLightPP.fbo
		:unbind()
	-- TODO blit here to combine calcLightPP and framebufferTex into appliedLightPP
	-- hmm, it is going to vary depending on video mode
	-- can I just use applyLightCalcsBlitObj? why not?
--]=]


-- [=[
	-- now same as lights but for ... which order ...
	-- HDR then DoF?  or DoF then HDR?
	-- HDR first means more light affecting neighbor pixels before blurring neighbors
	-- DoF first means blurring light value, possibly decreasing it, before applying HDR glow ...
	-- HDR first?
	self.hdrPP = GLPingPong{
		numBuffers = 1,	-- just for the fbo + tex
		width = self.width,
		height = self.height,
		internalFormat = gl.GL_RGBA16F,
		-- [[ using mipmaps for blurs
		magFilter = gl.GL_NEAREST,
		minFilter = gl.GL_LINEAR_MIPMAP_LINEAR,
		--]]
		--[[ blur with kernel
		magFilter = gl.GL_NEAREST,
		minFilter = gl.GL_NEAREST,
		--]]
		wrap = {
			s = gl.GL_REPEAT,
			t = gl.GL_REPEAT,
		},
	}
	self.hdrPP.fbo
		:bind()
		:drawBuffers(gl.GL_COLOR_ATTACHMENT0)
		:setColorAttachmentTex2D(self.hdrPP:cur().id)
	gl.glClearColor(1,1,1,1)
	gl.glClear(gl.GL_COLOR_BUFFER_BIT)
	self.hdrPP.fbo
		:unbind()

	-- ... and this is gonna write out to screen, when HDR is being used:
	-- TODO pre pass, generateMipmaps on appliedLightPP
	self.hdrBlitObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
void main() {
	tcv = vertex;
	gl_Position = vec4(vertex.xy * 2. - 1., 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
in vec2 tcv;
layout(location=0) out vec4 fragColor;
uniform <?=videoMode.appliedLightPP:cur():getGLSLSamplerType()?> prevTex;
uniform <?=videoMode.framebufferNormalTex:getGLSLSamplerType()?> framebufferNormalTex;

void main() {
	vec4 worldNormal = texture(framebufferNormalTex, tcv, 0.);
	int HD2DFlags = int(worldNormal.w);
	if ((HD2DFlags & <?=ffi.C.HD2DFlags_useHDR?>) == 0) {
		fragColor = texture(prevTex, tcv, 0.);
		return;
	}

	vec4 color = texture(prevTex, tcv, 0.);

	// https://mini.gmshaders.com/p/tonemaps
	//color.rgb / (color.rgb + 0.155) * 1.019;

	fragColor.a = color.a;
	fragColor.rgb =
		color.rgb
		+ texture(prevTex, tcv, 1.).rgb * max(vec3(0., 0., 0.), color.rgb - 1.)
		+ texture(prevTex, tcv, 2.).rgb * max(vec3(0., 0., 0.), color.rgb - 1.25)
		+ texture(prevTex, tcv, 3.).rgb * max(vec3(0., 0., 0.), color.rgb - 1.375)
	;
}
]],			{
				ffi = ffi,
				videoMode = self,
			}),
			uniforms = {
				prevTex = 0,
				framebufferNormalTex = 1,
			},
		},
		texs = {
			self.appliedLightPP:cur(),
			self.framebufferNormalTex,
		},
		geometry = app.quadGeom,
	}
--]=]


-- [=[
	self.dofPP = GLPingPong{
		numBuffers = 1,	-- just for the fbo + tex
		width = self.width,
		height = self.height,
		internalFormat = gl.GL_RGBA16F,
		magFilter = gl.GL_NEAREST,
		minFilter = gl.GL_NEAREST,
		wrap = {
			s = gl.GL_REPEAT,
			t = gl.GL_REPEAT,
		},
	}
	self.dofPP.fbo
		:bind()
		:drawBuffers(gl.GL_COLOR_ATTACHMENT0)
		:setColorAttachmentTex2D(self.dofPP:cur().id)
	gl.glClearColor(1,1,1,1)
	gl.glClear(gl.GL_COLOR_BUFFER_BIT)
	self.dofPP.fbo
		:unbind()

	self.dofBlitObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
void main() {
	tcv = vertex;
	gl_Position = vec4(vertex.xy * 2. - 1., 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
in vec2 tcv;
layout(location=0) out vec4 fragColor;

// prevTex is either appliedLightPP if HDR is disabled,
//  or hdrPP if HDR is enabled
uniform <?=videoMode.hdrPP:cur():getGLSLSamplerType()?> prevTex;
uniform <?=videoMode.framebufferPosTex:getGLSLSamplerType()?> framebufferPosTex;
uniform <?=videoMode.framebufferNormalTex:getGLSLSamplerType()?> framebufferNormalTex;

uniform vec3 drawViewDir;		// the dest-z row of the drawViewMat
uniform vec3 drawViewPos;		// the dest-w of drawViewMatInv
uniform float dofFocalDist;		// in view space, compared to framebufferPosTex.w
uniform float dofFocalRange;	// how far +- that is in focus
uniform float dofAperature;		// rate of going out of focus
uniform float dofBlurMax;		// max blur / miplevel to use

void main() {
	vec4 worldNormal = texture(framebufferNormalTex, tcv, 0.);
	int HD2DFlags = int(worldNormal.w);
	if ((HD2DFlags & <?=ffi.C.HD2DFlags_useDoF?>) == 0) {
		fragColor = texture(prevTex, tcv, 0.);
		return;
	}

	ivec2 tci = ivec2(gl_FragCoord);
	vec3 pos = texelFetch(framebufferPosTex, tci, 0).xyz;
	float depth = -dot(drawViewDir, pos - drawViewPos);
	float depthBlurAmount = clamp(
		dofAperature * (abs(depth - dofFocalDist) - dofFocalRange),
		0.,
		dofBlurMax
	);

#if 0	//using mipmpas
	fragColor = texture(prevTex, tcv, depthBlurAmount);
#elif 1	//using multiple mipmaps ... TODO with some kind of basis function
	vec4 center = texture(prevTex, tcv, depthBlurAmount);
	fragColor.a = center.a;
	fragColor.rgb = (
		center.rgb
		+ texture(prevTex, tcv, clamp(depthBlurAmount - 1., 0., dofBlurMax)).rgb
		+ texture(prevTex, tcv, clamp(depthBlurAmount + 1., 0., dofBlurMax)).rgb
	) / 3.;
#else	// using blur kernel
	// https://www.researchgate.net/figure/Discrete-approximation-of-the-Gaussian-kernels-3x3-5x5-7x7_fig2_325768087
	vec4 center = texelFetch(prevTex, tci, 0);
	fragColor.a = center.a;
	fragColor.rgb = (
		  41. * center.rgb
		+ 26. * texelFetch(prevTex, tci + ivec2(1,0), 0).rgb
		+ 26. * texelFetch(prevTex, tci + ivec2(0,1), 0).rgb
		+ 26. * texelFetch(prevTex, tci + ivec2(-1,0), 0).rgb
		+ 26. * texelFetch(prevTex, tci + ivec2(0,-1), 0).rgb
		+ 16. * texelFetch(prevTex, tci + ivec2(1,1), 0).rgb
		+ 16. * texelFetch(prevTex, tci + ivec2(-1,1), 0).rgb
		+ 16. * texelFetch(prevTex, tci + ivec2(-1,-1), 0).rgb
		+ 16. * texelFetch(prevTex, tci + ivec2(1,-1), 0).rgb
		+ 7. * texelFetch(prevTex, tci + ivec2(2,0), 0).rgb
		+ 7. * texelFetch(prevTex, tci + ivec2(0,2), 0).rgb
		+ 7. * texelFetch(prevTex, tci + ivec2(-2,0), 0).rgb
		+ 7. * texelFetch(prevTex, tci + ivec2(0,-2), 0).rgb
		+ 4. * texelFetch(prevTex, tci + ivec2(2,1), 0).rgb
		+ 4. * texelFetch(prevTex, tci + ivec2(1,2), 0).rgb
		+ 4. * texelFetch(prevTex, tci + ivec2(-1,2), 0).rgb
		+ 4. * texelFetch(prevTex, tci + ivec2(-2,1), 0).rgb
		+ 4. * texelFetch(prevTex, tci + ivec2(-2,-1), 0).rgb
		+ 4. * texelFetch(prevTex, tci + ivec2(-1,-2), 0).rgb
		+ 4. * texelFetch(prevTex, tci + ivec2(1,-2), 0).rgb
		+ 4. * texelFetch(prevTex, tci + ivec2(-2,1), 0).rgb
		+      texelFetch(prevTex, tci + ivec2(2,2), 0).rgb
		+      texelFetch(prevTex, tci + ivec2(-2,2), 0).rgb
		+      texelFetch(prevTex, tci + ivec2(-2,-2), 0).rgb
		+      texelFetch(prevTex, tci + ivec2(2,-2), 0).rgb
	) / 273.;
#endif
}
]],			{
				ffi = ffi,
				videoMode = self,
			}),
			uniforms = {
				prevTex = 0,
				framebufferPosTex = 1,
				framebufferNormalTex = 2,
			},
		},
		texs = {
			self.hdrPP:cur(),	-- this will be self.hdrPP:cur() if hdr is on, or self.appliedLightPP:cur() if hdr is off
			self.framebufferPosTex,
			self.framebufferNormalTex,
		},
		geometry = app.quadGeom,
	}
--]=]

	-- used for combining lighting calcs and/or final palette application to our destination rgba buffer
	-- 'applyLightCalcsBlitObj' is the lighting pass
	-- should I always do it to a prev float16 buffer, or is it fine going straight to the screen?
	self.finalBlitScreenObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
uniform mat4 mvProjMat;
void main() {
	tcv = vertex;
	gl_Position = mvProjMat * vec4(vertex, 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
in vec2 tcv;
layout(location=0) out vec4 fragColor;
uniform sampler2D prevTex;
void main() {
	fragColor = texture(prevTex, tcv);
}
]],			{
				videoMode = self,
			}),
			uniforms = {
				prevTex = 0,
			},
		},
		texs = {
			self.appliedLightPP:cur(),
		},
		geometry = app.quadGeom,
	}

	if app.inUpdateCallback then
		app.currentVideoMode.fb:bind()
	end
end

-- used with nativemode to recreate its resources every time the screen resizes
function VideoMode:delete()
	self.built = false
	if self.fb then
		self.fb:delete()
		self.fb = nil
	end
	if self.framebufferDepthTex then
		self.framebufferDepthTex:delete()
		self.framebufferDepthTex = nil
	end
	if self.framebufferNormalTex then
		self.framebufferNormalTex:delete()
		self.framebufferNormalTex = nil
	end
	if self.framebufferPosTex then
		self.framebufferPosTex:delete()
		self.framebufferPosTex = nil
	end
	if self.framebufferRAM then
		self.framebufferRAM:delete()
		self.framebufferRAM = nil
	end
end

-- convert it here to vec4 since default UNSIGNED_SHORT_1_5_5_5_REV uses vec4
local glslCode5551 = [[
// assumes the uint is [0,0xffff]
// returns rgba in [0,0x1f]^4
uvec4 u16_to_5551_uvec4(uint x) {
	return uvec4(
		x & 0x1fu,
		(x & 0x3e0u) >> 5u,
		(x & 0x7c00u) >> 10u,
		((x & 0x8000u) >> 15u) * 0x1fu
	);
}

// assumes the uint is [0,0xffff]
// returns rgba in [0,1]^4
// only used by a commented path of blitscreen for RGB565
vec4 u16_to_5551_vec4(uint x) {
	return vec4(
		float(x & 0x1fu) / 31.,
		float((x >> 5) & 0x1fu) / 31.,
		float((x >> 10) & 0x1fu) / 31.,
		float(x >> 15)
	);
}
]]

-- code for converting 'uint colorIndex' to '(u)vec4' fragColor
-- assert palleteSize is 256 ...
-- requires glslCode5551
local colorIndexToFrag = [[
	u16_to_5551_uvec4(texelFetch(
		paletteTex,
		ivec2(int(colorIndex & 0xFFu), 0),
		0
	).r)
]]

-- TODO now this creates bakeRGBPP & bakeRGBBlitObj
-- that is input for self.applyLightCalcsBlitObj
--   which is built inside of VideoMode:buildFramebuffers
-- so now I'll call this inside there right before it is made
function VideoMode:buildColorOutputAndBlitScreenObj()
	if self.format == 'RGB565' then
		self:buildColorOutputAndBlitScreenObj_RGB565(self)
	elseif self.format == '8bppIndex' then
		self:buildColorOutputAndBlitScreenObj_8bppIndex(self)
	elseif self.format == 'RGB332' then
		self:buildColorOutputAndBlitScreenObj_RGB332(self)
-- TODO?  it would need a 2nd pass ...
--	elseif self.format == '4bppIndex' then
--		return nil
	else
		error("unknown format "..tostring(self.format))
	end
end

function VideoMode:buildColorOutputAndBlitScreenObj_RGB565()
	local app = self.app
	-- [=[ internalFormat = gl.GL_RGB565
	self.colorIndexToFragColorCode = [[
vec4 colorIndexToFragColor(uint colorIndex) {
	uvec4 ufragColor = ]]..colorIndexToFrag..[[;
	vec4 resultFragColor = vec4(ufragColor) / 31.;

	if (blendColorSolid.a > 0.) {
		resultFragColor.rgb = vec3(blendColorSolid.rgb);
	}

	return resultFragColor;
}
]]
	--]=]
	--[=[ internalFormat = internalFormat5551
	self.colorIndexToFragColorCode = [[
		fragColor = texelFetch(paletteTex, ivec2(int(colorIndex & 0xFFu), 0), 0);

#if 0	// if anyone needs the rgb ...
		fragColor.a = (fragColor.r >> 15) * 0x1fu;
		fragColor.b = (fragColor.r >> 10) & 0x1fu;
		fragColor.g = (fragColor.r >> 5) & 0x1fu;
		fragColor.r &= 0x1fu;
		fragColor = (fragColor << 3) | (fragColor >> 2);
#else	// I think I'll just save the alpha for the immediate-after glsl code alpha discard test ...
		fragColor.a = (fragColor.r >> 15) * 0x1fu;
#endif

		if (blendColorSolid.a > 0.) {
			fragColor.rgb = uvec3(blendColorSolid.rgb);
		}

]],
	--]=]


	-- NOTICE
	-- bakeRGBPP & bakeRGBBlitObj would otherwise go here
	-- but it's identity for RGB565 mode
	-- so just use framebufferTex instead
	-- TODO this only works for internalFormat == GL_RGB565
	-- if we are ever using internalFormat = gl.GL_R16UI then we will need a pass here

	-- convert back from lighting to framebuffer
	self.flushBackToFBObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
void main() {
	tcv = vertex;
	gl_Position = vec4(vertex.xy * 2. - 1., 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
in vec2 tcv;
layout(location=0) out vec4 fragColor;
uniform sampler2D rgbTex;
void main() {
	fragColor = texture(rgbTex, tcv);
}
]],			{
				videoMode = self,
			}),
			uniforms = {
				prevTex = 0,
			},
		},
		texs = {},
		geometry = app.quadGeom,
	}
end

function VideoMode:buildColorOutputAndBlitScreenObj_8bppIndex()
	local app = self.app

	-- indexed mode can't blend so ... no draw-override
	-- this part is only needed for alpha
	self.colorIndexToFragColorCode = [[
uvec4 colorIndexToFragColor(uint colorIndex) {
	uvec4 palColor = ]]..colorIndexToFrag..[[;

	uvec4 resultFragColor;
	resultFragColor.r = colorIndex;
	resultFragColor.g = 0u;
	resultFragColor.b = 0u;
	// only needed for quadSprite / quadMap:
	resultFragColor.a = (palColor.a << 3) | (palColor.a >> 2);

	// the only way to get 5551 solid color to work in 8bpp-indexed mode is performing a lookup from 5551 to the palette
	// for now I'll just use its lower byte
	if (blendColorSolid.a > 0.) {
		resultFragColor.r = 0xFFu & (
			uint(blendColorSolid.r * 31.)
			| (uint(blendColorSolid.g * 31.) << 5u)
		);
	}

	return resultFragColor;
}
]]


	-- if it's indexed or 332 mode then we need to convert to rgba here
	-- separate of lighting for when lighting is disabled
	self.bakeRGBPP = GLPingPong{
		numBuffers = 1,	-- just for the fbo + tex
		width = self.width,
		height = self.height,
		internalFormat = gl.GL_RGB,
		magFilter = gl.GL_NEAREST,
		minFilter = gl.GL_NEAREST,
	}
	self.bakeRGBPP.fbo
		:bind()
		:drawBuffers(gl.GL_COLOR_ATTACHMENT0)
		:setColorAttachmentTex2D(self.bakeRGBPP:cur().id)
	gl.glClearColor(1,1,1,1)
	gl.glClear(gl.GL_COLOR_BUFFER_BIT)
	self.bakeRGBPP.fbo
		:unbind()

	self.bakeRGBBlitObj = GLSceneObject{
		program = {
			rowMajor = false,
			version = app.glslVersion,
			precision = 'best',
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
void main() {
	tcv = vertex;
	gl_Position = vec4(vertex.xy * 2. - 1., 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
in vec2 tcv;
layout(location=0) out vec4 fragColor;
uniform <?=self.framebufferRAM.tex:getGLSLSamplerType()?> framebufferTex;

// specific to 8bppIndexed:
uniform <?=app.blobs.palette[1].ramgpu.tex:getGLSLSamplerType()?> paletteTex;

]]..glslCode5551..[[

void main() {
	uint colorIndex = texture(framebufferTex, tcv).r;
	uvec4 ufragColor = ]]..colorIndexToFrag..[[;
	fragColor = vec4(ufragColor) / 31.;
}
]],			{
				app  = app,
				self = self,
				glnumber = glnumber,
			}),
			uniforms = {
				framebufferTex = 0,
				paletteTex = 1,
			},
		},
		texs = {
			self.framebufferRAM.tex,
			app.blobs.palette[1].ramgpu.tex,	-- TODO ... what if we regen the resources?  we have to rebind this right?
		},
		geometry = app.quadGeom,
	}

	-- convert back from lighting to framebuffer
	-- TODO quantize here
	self.flushBackToFBObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
void main() {
	tcv = vertex;
	gl_Position = vec4(vertex.xy * 2. - 1., 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
in vec2 tcv;
layout(location=0) out uvec4 fragColor;
uniform sampler2D rgbTex;
void main() {
	vec4 rgb = texture(rgbTex, tcv);

	fragColor.r = uint(rgb.r * 255.);
	fragColor.g = 0u;
	fragColor.b = 0u;
	fragColor.a = uint(rgb.a * 255.);
}
]],			{
				videoMode = self,
			}),
			uniforms = {
				prevTex = 0,
			},
		},
		texs = {},
		geometry = app.quadGeom,
	}
end

function VideoMode:buildColorOutputAndBlitScreenObj_RGB332()
	local app = self.app
	self.colorIndexToFragColorCode = [[
uvec4 colorIndexToFragColor(uint colorIndex) {
	uvec4 palColor = ]]..colorIndexToFrag..[[;

	// only needed for quadSprite / quadMap:
	// do blendColorSolid before doing the dithering
	if (blendColorSolid.a > 0.) {
		palColor.r = uint(blendColorSolid.r * 31.);
		palColor.g = uint(blendColorSolid.g * 31.);
		palColor.b = uint(blendColorSolid.b * 31.);
	}

	/*
	palColor is 5 5 5 5
	fragColor is 3 3 2
	so we lose   2 2 3 bits
	so we can dither those in ...
	*/
#if 1	// RGB332 dithering
	uvec2 ufc = uvec2(gl_FragCoord);

	// 2x2 dither matrix, for the lower 2 bits that get discarded
	// hmm TODO should I do dither discard bitflags?
	uint threshold = (ufc.y & 1u) | (((ufc.x ^ ufc.y) & 1u) << 1u);	// 0-3

	if ((palColor.x & 3u) > threshold) palColor.x+=4u;
	if ((palColor.y & 3u) > threshold) palColor.y+=4u;
	if ((palColor.z & 3u) > threshold) palColor.z+=4u;
	palColor = clamp(palColor, 0u, 31u);
#endif

	uvec4 resultFragColor;
	resultFragColor.r = (palColor.r >> 2) |
				((palColor.g >> 2) << 3) |
				((palColor.b >> 3) << 6);
	resultFragColor.g = 0u;
	resultFragColor.b = 0u;
	resultFragColor.a = (palColor.a << 3) | (palColor.a >> 2);

	return resultFragColor;
}
]]


	-- if it's indexed or 332 mode then we need to convert to rgba here
	-- separate of lighting for when lighting is disabled
	self.bakeRGBPP = GLPingPong{
		numBuffers = 1,	-- just for the fbo + tex
		width = self.width,
		height = self.height,
		internalFormat = gl.GL_RGB,
		magFilter = gl.GL_NEAREST,
		minFilter = gl.GL_NEAREST,
	}
	self.bakeRGBPP.fbo
		:bind()
		:drawBuffers(gl.GL_COLOR_ATTACHMENT0)
		:setColorAttachmentTex2D(self.bakeRGBPP:cur().id)
	gl.glClearColor(1,1,1,1)
	gl.glClear(gl.GL_COLOR_BUFFER_BIT)
	self.bakeRGBPP.fbo
		:unbind()

	self.bakeRGBBlitObj = GLSceneObject{
		program = {
			rowMajor = false,
			version = app.glslVersion,
			precision = 'best',
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
void main() {
	tcv = vertex;
	gl_Position = vec4(vertex.xy * 2. - 1., 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
in vec2 tcv;
layout(location=0) out vec4 fragColor;
uniform <?=self.framebufferRAM.tex:getGLSLSamplerType()?> framebufferTex;

void main() {
	uint rgb332 = texture(framebufferTex, tcv).r;
	fragColor.r = float(rgb332 & 0x7u) / 7.;
	fragColor.g = float((rgb332 >> 3) & 0x7u) / 7.;
	fragColor.b = float((rgb332 >> 6) & 0x3u) / 3.;
	fragColor.a = 1.;

}
]],			{
				app  = app,
				self = self,
				glnumber = glnumber,
			}),
			uniforms = {
				framebufferTex = 0,
			},
		},
		texs = {
			self.framebufferRAM.tex,
		},
		geometry = app.quadGeom,
	}


	-- convert back from lighting to framebuffer
	-- back to rgb332
	self.flushBackToFBObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			vertexCode = [[
layout(location=0) in vec2 vertex;
out vec2 tcv;
void main() {
	tcv = vertex;
	gl_Position = vec4(vertex.xy * 2. - 1., 0., 1.);
}
]],
			fragmentCode = template([[
precision highp sampler2D;
in vec2 tcv;
layout(location=0) out uvec4 fragColor;
uniform sampler2D rgbTex;
void main() {
	vec4 rgb = texture(rgbTex, tcv);

	fragColor.r = uint(rgb.r * 7.) |
				(uint(rgb.g * 7.) << 3) |
				(uint(rgb.b * 3.) << 6);
	fragColor.g = 0u;
	fragColor.b = 0u;
	fragColor.a = uint(rgb.a * 255.);
}
]],			{
				videoMode = self,
			}),
			uniforms = {
				prevTex = 0,
			},
		},
		texs = {},
		geometry = app.quadGeom,
	}
end

function VideoMode:buildUberShader()
	local app = self.app

	-- now that we have our .colorIndexToFragColorCode defined,
	-- make our output shader
	-- TODO this also expects the following to be already defined:
	-- app.blobs.palette[1], app.blobs.sheet[1], app.blobs.tilemap[1]

	assert.eq(math.log(paletteSize, 2) % 1, 0)	-- make sure our palette is a power-of-two

	-- my one and only shader for drawing to FBO (at the moment)
	-- I picked an uber-shader over separate shaders/states, idk how perf will change, so far good by a small but noticeable % (10%-20% or so)
--DEBUG:print('mode '..self.formatDesc..' drawObj')
	self.drawObj = GLSceneObject{
		program = {
			rowMajor = false,	-- dafult to col-major glUniformMatrix's
			version = app.glslVersion,
			precision = 'best',
			vertexCode = template([[
precision highp sampler2D;
precision highp isampler2D;
precision highp usampler2D;

layout(location=0) in vec3 vertex;

/*
This is the texcoord for sprite shaders.
This is the model-space coord (within box min/max) for solid/round shaders.
(TODO for round shader, should this be after transform? but then you'd have to transform the box by mvmat in the fragment shader too ...)
*/
in vec2 texcoord;

in vec3 normal;
in vec3 tangent;

/*
flat, flags for sprite vs solid etc:

extra.x:
	bit 0:1 =
		00 = use solid path
		01 = use sprite path
		10 = use tilemap path

for solid:
	.x = flags:
		bit 0:1 = render pathway = 00
		bit 2 = draw a solid round quad
		bit 4 = solid shader uses borderOnly
		bits 8-15 = colorIndex

for sprites:
	.x:
		bit 0:1 = render pathway = 01

for tilemap:
	.x
		bit 0:1 = render pathway = 10
		bit 2 = on = 16x16 tiles, off = 8x8 tiles

	.z = tilemapIndexOffset
*/
in uvec4 extraAttr;

// flat, the bbox of the currently drawn quad, only used for round-rendering of solid-shader
// TODO just use texcoord?
in vec4 boxAttr;

//GLES3 says we have at least 16 attributes to use ...

// the bbox world coordinates, used with 'boxAttr' for rounding
out vec2 tcv;

flat out vec3 worldTangentv;
flat out vec3 worldBitangentv;
flat out vec3 worldNormalv;
flat out uvec4 extra;
flat out vec4 box;

out float clipDepth;
out vec3 worldCoordv;

uniform mat4 modelMat;	// fwd-transform of model->world
uniform mat4 viewMat;	// wait so really this is the inverse-transform of the view ....
uniform mat4 projMat;	// fwd-transform of view coord -> ONB homogeneous coord

void main() {
	tcv = texcoord;

	mat3 normalMat = mat3(modelMat[0].xyz, modelMat[1].xyz, modelMat[2].xyz);
	normalMat = transpose(inverse(normalMat));	//worth it for non-uniform scale?
#if 0
	worldNormalv = normalize(normalMat * normal);
	worldTangentv = normalize(normalMat * tangent);
	worldBitangentv = normalize(cross(worldNormalv, worldTangentv));
#else	//don't normalize until fragment?
	worldNormalv = normalMat * normal;
	worldTangentv = normalMat * tangent;
	worldBitangentv = cross(worldNormalv, worldTangentv);
#endif

	extra = extraAttr;
	box = boxAttr;

	vec4 worldCoord = modelMat * vec4(vertex, 1.);
	worldCoordv = worldCoord.xyz;

	vec4 viewCoord = viewMat * worldCoord;
	gl_Position = projMat * viewCoord;

	// TODO is this technically "clipCoord"?  because clipping is to [-1,1]^3 volume, which is post-homogeneous transform.
	//  so what's the name of the coordinate system post-projMat but pre-homogeneous-transform?  "projection/projected coordinates" ?
	clipDepth = gl_Position.z;
}
]]),
			fragmentCode = template([[
precision highp sampler2D;
precision highp isampler2D;
precision highp usampler2D;

in vec2 tcv;					// framebuffer pixel coordinates before transform, so they are sprite texels

flat in vec3 worldTangentv;		// df/dx
flat in vec3 worldBitangentv;	// df/dy
flat in vec3 worldNormalv;		// df/dz = dh/dx x dh/dy
flat in uvec4 extra;			// flags (round, borderOnly), colorIndex
flat in vec4 box;				// x, y, w, h in world coordinates, used for round / border calculations

in float clipDepth;
in vec3 worldCoordv;

layout(location=0) out <?=fragType?> fragColor;
layout(location=1) out vec4 fragNormal;	// worldNormal.xyz, w=HD2DFlags
layout(location=2) out vec4 fragPos;	// worldCoord.xyz, w=clipCoord.z

uniform <?=app.blobs.palette[1].ramgpu.tex:getGLSLSamplerType()?> paletteTex;
uniform <?=app.blobs.sheet[1].ramgpu.tex:getGLSLSamplerType()?> sheetTex;
uniform <?=app.blobs.tilemap[1].ramgpu.tex:getGLSLSamplerType()?> tilemapTex;
uniform <?=app.blobs.animsheet[1].ramgpu.tex:getGLSLSamplerType()?> animSheetTex;
uniform sampler2D normalMapTex;

// hmm if I introduced image blobs with fixed bpp, and didn't allow variable masks/planes, then the last two would go ... but palette shifting too? hmm... not sure I want to get rid of that feature ...
//uniform sampler2D sheetAndPalTex;	// cached sheet indexed + palette rgba baked together, only needed for RGB565 mode for lighting
//uniform sampler2D normalTex;		// cached sheetAndPalTex normalmap from heightmap from greyscale conversion of sheetAndPalTex


uniform uint paletteOffset;
uniform int transparentIndex;
uniform int spriteBit;
uniform int spriteMask;

uniform int HD2DFlags;
uniform vec4 blendColorSolid;
uniform uint dither;
//uniform vec2 frameBufferSize;

<?=glslCode5551?>

float sqr(float x) { return x * x; }
float lenSq(vec2 v) { return dot(v,v); }

//create an orthonormal basis from two vectors
// the second, normalized, is used as the 'y' column
// the third is the normalized cross of 'a' and 'b'.
// the first is the cross of the 2nd and 3rd
mat3 onb2(vec3 a, vec3 b) {
	mat3 m;
	m[1] = normalize(b);
	m[2] = normalize(cross(a, m[1]));
	m[0] = normalize(cross(m[1], m[2]));
	return m;
}

// https://en.wikipedia.org/wiki/Grayscale#Luma_coding_in_video_systems
const vec3 greyscale = vec3(.2126, .7152, .0722);	// HDTV / sRGB / CIE-1931
//const vec3 greyscale = vec3(.299, .587, .114);	// Y'UV
//const vec3 greyscale = vec3(.2627, .678, .0593);	// HDR TV

float toGreyscale(<?=fragType?> color) {
<? if modeObj.format == 'RGB565' then ?>
	return dot(color.xyz, greyscale);
<? elseif modeObj.format == '8bppIndex' then ?>
	uint x = texelFetch(paletteTex, ivec2(color.r, 0), 0).r;
	// TODO this in uint?  any faster? meh?
	// TODO this code somewhere shared between it and the screen blit?
	vec3 rgb = vec3(
		float(x & 0x1fu) / 31.,
		float((x & 0x3e0u) >> 5u) / 31.,
		float((x & 0x7c00u) >> 10u) / 31.
	);
	return dot(rgb, greyscale);
<? elseif modeObj.format == 'RGB332' then ?>
	// TODO this code somewhere shared between it and the screen blit?
	vec3 rgb = vec3(
		float(color.r & 0x7u) / 7.,
		float((color.r >> 3) & 0x7u) / 7.,
		float((color.r >> 6) & 0x3u) / 3.
	);
	return dot(rgb, greyscale);
<? else
	error'here'
end ?>
}

<?=modeObj.colorIndexToFragColorCode?>

<?=fragType?> solidShading(vec2 tc) {
	bool round = (extra.x & 4u) != 0u;
	bool borderOnly = (extra.x & 8u) != 0u;

	uint colorIndex = (extra.x >> 8u) & 0xffu;
	colorIndex += paletteOffset;
	colorIndex &= 0xFFu;

	<?=fragType?> resultColor = colorIndexToFragColor(colorIndex);

	// TODO think this through
	// calculate screen space epsilon at this point
	//float eps = abs(dFdy(tc.y));
	//float eps = abs(dFdy(tc.x));
	// more solid for 3D
	// TODO ... but adding borders at the 45 degrees...
	float eps = sqrt(lenSq(dFdx(tc)) + lenSq(dFdy(tc)));
	//float eps = length(vec2(dFdx(tc.x), dFdy(tc.y)));
	//float eps = max(abs(dFdx(tc.x)), abs(dFdy(tc.y)));

	if (round) {
		// midpoint-circle / Bresenham algorithm, like Tic80 uses:
		// figure out which octant of the circle you're in
		// then compute deltas based on if |dy| / |dx|
		// (x/a)^2 + (y/b)^2 = 1
		// x/a = √(1 - (y/b)^2)
		// x = a√(1 - (y/b)^2)
		// y = b√(1 - (x/a)^2)
		vec2 radius = .5 * box.zw;
		vec2 center = box.xy + radius;
		vec2 delta = tc - center;
		vec2 frac = delta / radius;

		if (abs(delta.y) > abs(delta.x)) {
			// top/bottom quadrant
			float by = radius.y * sqrt(1. - frac.x * frac.x);
			if (delta.y > by || delta.y < -by) discard;
			if (borderOnly) {
				if (delta.y < by-eps && delta.y > -by+eps) discard;
			}
		} else {
			// left/right quadrant
			float bx = radius.x * sqrt(1. - frac.y * frac.y);
			if (delta.x > bx || delta.x < -bx) discard;
			if (borderOnly) {
				if (delta.x < bx-eps && delta.x > -bx+eps) discard;
			}
		}
	} else {
		if (borderOnly) {
			if (tc.x > box.x+eps
				&& tc.x < box.x+box.z-eps
				&& tc.y > box.y+eps
				&& tc.y < box.y+box.w-eps
			) discard;
		}
		// else default solid rect
	}

	return resultColor;
}

<?=fragType?> spriteShading(vec2 tc) {
	// sheetTex is usampler2D / returns uvec4
	// sheetTex.r holds the uint8 value of the indexed color
	uint colorIndex = texture(sheetTex, tc).r;

	colorIndex >>= spriteBit;
	colorIndex &= uint(spriteMask);

	// if you discard based on alpha here then the bilinear interpolation that samples this 4x will cause unnecessary discards
	bool forceTransparent = colorIndex == uint(transparentIndex);

	colorIndex += paletteOffset;
	colorIndex &= 0xFFu;

	<?=fragType?> resultColor = colorIndexToFragColor(colorIndex);
	if (forceTransparent) {
<? if fragType == 'uvec4' then ?>
		resultColor.a = 0u;
<? else ?>
		resultColor.a = 0.;
<? end ?>
	}

	return resultColor;
}

void tilemapShading(
	vec2 tc,
	out <?=fragType?> outColor,
	out vec3 outNormal
) {
	uint tilemapIndexOffset = uint(extra.z);

	//0 = draw 8x8 sprites, 1 = draw 16x16 sprites
	uint draw16Sprites = (extra.x >> 2) & 1u;

	const uint tilemapSizeX = <?=tilemapSize.x?>u;
	const uint tilemapSizeY = <?=tilemapSize.y?>u;

	// convert from input normalized coordinates to tilemap texel coordinates
	// [0, tilemapSize)^2
	ivec2 tci = ivec2(
		int(tc.x * float(tilemapSizeX << draw16Sprites)),
		int(tc.y * float(tilemapSizeY << draw16Sprites))
	);

	// convert to map texel coordinate
	// [0, tilemapSize)^2
	ivec2 tileTC = ivec2(
		(tci.x >> (3u + draw16Sprites)) & 0xFF,
		(tci.y >> (3u + draw16Sprites)) & 0xFF
	);

	//read the tileIndex in tilemapTex at tileTC
	//tilemapTex is R16, so red channel should be 16bpp (right?)
	uint tileIndex = texelFetch(tilemapTex, tileTC, 0).r;

	// should tilemapOffset affect orientation2D / palHi? no
	// calculate orientation here first
	uint palHi = (
		// if I add before shifting then the lower bits can carry up ...
		(tileIndex >> 10)
		+ (tilemapIndexOffset >> 10)
	) & 7u;	// tilemap bits 10..12
	uint orient2D = (
		(tileIndex >> 13)
		+ (tilemapIndexOffset >> 13)
	) & 7u;
	bool hflip = (orient2D & 1u) != 0u;		// tilemap bit 13 = hflip
	uint rot = (orient2D >> 1) & 3u;		// tilemap bits 14..15 = rotation

	// should tilemapOffset affect animation?  yes
	// before animation, consider tilemap offset
	tileIndex += tilemapIndexOffset;
	tileIndex &= 0x3FFu;

	// animsheet is R16UI
	tileIndex = texelFetch(
		animSheetTex,
		ivec2(int(tileIndex), 0),
		0
	).r & 0x3FFu;

	//[0, 31)^2 = 5 bits for tile tex sprite x, 5 bits for tile tex sprite y
	ivec2 tileIndexTC = ivec2(
		int(tileIndex & 0x1Fu),				// tilemap bits 0..4
		int((tileIndex >> 5) & 0x1Fu)		// tilemap bits 5..9
	);

	if (rot == 1u) {
		tci = ivec2(tci.y, ~tci.x);
	} else if (rot == 2u) {
		tci = ivec2(~tci.x, ~tci.y);
	} else if (rot == 3u) {
		tci = ivec2(~tci.y, tci.x);
	}
	if (hflip) {
		tci.x = ~tci.x;
	}

	int mask = (1 << (3u + draw16Sprites)) - 1;
	// [0, spriteSize)^2
	ivec2 tileTexTC = ivec2(
		(tci.x & mask) ^ (tileIndexTC.x << 3),
		(tci.y & mask) ^ (tileIndexTC.y << 3)
	);

	// sheetTex is R8 indexing into our palette ...
	uint colorIndex = texelFetch(sheetTex, tileTexTC, 0).r;

	colorIndex += (palHi << 5);// + paletteOffset;
	colorIndex &= 0xFFu;

	outColor = colorIndexToFragColor(colorIndex);

	// hmm I guess I am doing a lot of wasted calcs when lighting is disabled...
	const float spriteSheetSize = 256.;
	outNormal = texture(normalMapTex, vec2(tileTexTC) / spriteSheetSize).xyz * 2. - 1.;
}

// this is a horrible hack
// sheetTex is typically our blob sheet tex, GL_R8UI, usampler2D
// but for the cart display I'm binding it to a GL_RGBA8UI so I can also use usampler2D but for RGBA
// and I'm only using this in RGB565 mode when fragType==vec4
<?=fragType?> directShading(vec2 tc) {
<? if modeObj.format == 'RGB565' then ?>
	return vec4(texture(sheetTex, tc)) / 255.;
<? elseif modeObj.format == '8bppIndex' then ?>
	return uvec4(vec4(texture(sheetTex, tc)) / 255.);
<? elseif modeObj.format == 'RGB332' then ?>
	return uvec4(vec4(texture(sheetTex, tc))/ 255.);
<? else
	error'here'
end ?>
}

void main() {
	uvec2 uFragCoord = uvec2(gl_FragCoord);
	uint threshold = (uFragCoord.y >> 1) & 1u
		| ((uFragCoord.x ^ uFragCoord.y) & 2u)
		| ((uFragCoord.y & 1u) << 2)
		| (((uFragCoord.x ^ uFragCoord.y) & 1u) << 3);

	if ((dither & (1u << threshold)) != 0u) discard;

	uint pathway = extra.x & 3u;

	vec3 surfaceCoordsNormal = vec3(0., 0., 1);

	// solid shading pathway
	if (pathway == 0u) {

		fragColor = solidShading(tcv);

	// sprite shading pathway
	} else if (pathway == 1u) {
		fragColor = spriteShading(tcv);
		surfaceCoordsNormal = texture(normalMapTex, tcv).xyz * 2. - 1.;

	} else if (pathway == 2u) {

		tilemapShading(tcv, fragColor, surfaceCoordsNormal);

	// I had an extra pathway and I didn't know what to use it for
	// and I needed a RGB option for the cart browser (maybe I should just use this for all the menu system and just skip on the menu-palette?)
	} else if (pathway == 3u) {

		fragColor = directShading(tcv);

	}	// pathway

<? if fragType == 'uvec4' then ?>
	if (fragColor.a == 0u) discard;
<? else ?>
	if (fragColor.a < .5) discard;
<? end ?>

/*
TODO
what about when we are rendering the blending of unlit polys
with a previously-lit scene?
In such a case you would not want to update the fragNormal.w == HD2DFlags ...
So I should have another flag for HD2DFlags to update the flags...

Instead of adding one new flag, I could just have it so if lighting is disabled then don't write ...
That means blending will only preserve the buffer if you are blending your lit scene with an unlit object ...
Manual control would be better in the long run ...

What happens if we've only written one of our many color attachments?
The rest get a default version?
what I should be doing here instead is disabling the color attachments that i'm not using...
what I should be doing is splitting this into 4 different renderers per-path, and maybe 8 x2 for lighting vs no lighting, maybe more...
*/
	if (HD2DFlags == 0) return;

// position

	fragPos = vec4(worldCoordv, clipDepth);

// lighting:

	if ((HD2DFlags & <?=ffi.C.HD2DFlags_useBumpMap?>) == 0) {
		// normal from flat sided objs
		fragNormal.xyz = worldNormalv;
	} else {

#if 0	// debug - show sprite normals only
		// TODO transform from viewCoords to worldCoords by the inverse-view matrix
		fragNormal.xyz = normalize(surfaceCoordsNormal);

#else	// rotate sprite normals onto frag normal plane

		//flat-shaded normalized in vertex shader so it should be normalized here too
		mat3 modelBasis;
		modelBasis[0] = normalize(worldTangentv);
		modelBasis[1] = normalize(worldBitangentv);
		modelBasis[2] = normalize(worldNormalv);
		fragNormal.xyz = normalize(modelBasis * surfaceCoordsNormal);
#endif
	}

	// save per-fragment whether lighting is enabled or not
	fragNormal.w = float(HD2DFlags);
}
]],			{
				ffi = ffi,
				app = app,
				modeObj = self,
				fragType = self.framebufferRAM.tex:getGLSLFragType(),
				glslCode5551 = glslCode5551,
				tilemapSize = tilemapSize,
			}),
			uniforms = {
				paletteTex = 0,
				sheetTex = 1,
				tilemapTex = 2,
				animSheetTex = 3,
				normalMapTex = 4,
			},
		},
		geometry = {
			mode = gl.GL_TRIANGLES,
			count = 0,
		},
		attrs = {
			vertex = {
				type = gl.GL_FLOAT,
				size = 3,	-- 'dim' in buffer
				buffer = app.vertexBufGPU,
				stride = ffi.sizeof(Numo9Vertex),
				offset = ffi.offsetof(Numo9Vertex, 'vertex'),
			},
			texcoord = {
				type = gl.GL_FLOAT,
				size = 2,
				buffer = app.vertexBufGPU,
				stride = ffi.sizeof(Numo9Vertex),
				offset = ffi.offsetof(Numo9Vertex, 'texcoord'),
			},
			normal = {
				type = gl.GL_FLOAT,
				size = 3,
				buffer = app.vertexBufGPU,
				stride = ffi.sizeof(Numo9Vertex),
				offset = ffi.offsetof(Numo9Vertex, 'normal'),
			},
			tangent = {
				type = gl.GL_FLOAT,
				size = 3,
				buffer = app.vertexBufGPU,
				stride = ffi.sizeof(Numo9Vertex),
				offset = ffi.offsetof(Numo9Vertex, 'tangent'),
			},
			-- 8 bytes = 32 bit so I can use memset?
			extraAttr = {
				type = gl.GL_UNSIGNED_SHORT,
				size = 4,
				--divisor = 3,
				buffer = app.vertexBufGPU,
				stride = ffi.sizeof(Numo9Vertex),
				offset = ffi.offsetof(Numo9Vertex, 'extra'),
			},
			-- 16 bytes =  128-bit ...
			boxAttr = {
				size = 4,
				type = gl.GL_FLOAT,
				--divisor = 3,	-- 6 honestly ...
				buffer = app.vertexBufGPU,
				stride = ffi.sizeof(Numo9Vertex),
				offset = ffi.offsetof(Numo9Vertex, 'box'),
			},
		},
	}
end

return {
	VideoMode = VideoMode,
	Numo9Vertex = Numo9Vertex,
}
