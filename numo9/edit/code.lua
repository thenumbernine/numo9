--[[
code editor
--]]
local ffi = require 'ffi'
local table = require 'ext.table'

local UITextArea = require 'numo9.ui.textarea'
local UICheckbox = require 'numo9.ui.checkbox'
local UIBlobSelect = require 'numo9.ui.blobselect'

local numo9_rom = require 'numo9.rom'
local spriteSize = numo9_rom.spriteSize

local blobIndexField = 'codeBlobIndex'
local blobField = 'currentCodeBlob'
local blobType = 'code'


local EditCode = require 'numo9.ui':subclass()	-- the UI/editor page

function EditCode:init(args)
	EditCode.super.init(self, args)

	-- TODO make EditCode a widget

	self:newUI_setup()
	self:newUI_addEditTabs()

	-- TODO offset correctly, and handle input correctly
	self.uiTextArea = UITextArea{
		owner = self,
		pos = {0, spriteSize.y},
		size = {9999, 256},
	}
	self:addChild(self.uiTextArea)

	self:addChild(UICheckbox{
		owner = self,
		text = 'N',
		pos = {120, 0},
		tooltip = 'line numbers',
		-- `isset` makes it more like a checkbox I admit...
		-- might need an update if self.uiTextAreaChanges ...
		-- good argument for getChecked/setChecked...
		valueTable = self.uiTextArea,
		valueKey = 'useLineNumbers',
	})

	self.codeBlobSelect = UIBlobSelect{
		owner = self,
		pos = {80, 0},
		blobName = blobType,
		valueTable = self,
		valueKey = blobIndexField,
	}
	self:addChild(self.codeBlobSelect)

	require 'numo9.ui.addgetset'(self, {
		[blobIndexField] = {
			set = function(private, self, k, v)
				-- TODO clamp here or elsehwere?
				if private[k] ~= v then
					private[k] = v
					self:onCodeBlobChange()
				end
			end,
		},
	})

	self:onCartLoad()
end

-- external, called by app upon openCart
function EditCode:onCartLoad()
	self[blobIndexField] = 0
	self:onCodeBlobChange()	-- in case it was already zero, force update

	self.uiTextArea:refreshText()
	self.uiRoot:setFocusWidget(self.uiTextArea)
end

function EditCode:onCodeBlobChange()
	local v = self[blobIndexField]
	self.codeBlobSelect.textfield.value = tostring(v)

	self[blobField] = self.app.blobs[blobType][v+1]

	-- update textarea underlying vec as well ...
	-- TODO more proper way would be to memcpy back and forth and keep the two buffers separate ....
	if self[blobField] then
		self.uiTextArea.vec = self[blobField].vec
		self.uiTextArea:refreshText()
	end
end

function EditCode:update()
	EditCode.super.update(self)

	-- but not for text area ...
	self.uiTextArea.pos:set(0, spriteSize.y)
	self.uiTextArea.size:set(self.uiTextArea.parent.size)
	self.uiTextArea.size.y = self.uiTextArea.size.y - spriteSize.y

	self:newUI_update()
end

return EditCode
