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


local EditCode = require 'numo9.ui':subclass()	-- the UI/editor page
EditCode.blobType = 'code'
EditCode.blobIndexField = 'codeBlobIndex'
EditCode.blobField = 'currentCodeBlob'

function EditCode:init(args)
	EditCode.super.init(self, args)

	self[self.blobIndexField] = 0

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
		blobName = self.blobType,
		valueTable = self,
		valueKey = self.blobIndexField,
	}
	self:addChild(self.codeBlobSelect)

	self:onCartLoad()
end

-- external, called by app upon openCart
function EditCode:onCartLoad()
	self:setBlobIndex(0)
	self.uiTextArea:refreshText()
	self.uiRoot:setFocusWidget(self.uiTextArea)
end

-- called internally, upon init or when the user changes the current code blob
-- updates the text field to the blob associated with .blobType, .blobField, .blobIndexField
function EditCode:setBlobIndex(i)
	self[self.blobIndexField] = i
	self[self.blobField] = self.app.blobs[self.blobType][self[self.blobIndexField]+1]

	-- TODO 'addgetset' for self.blobIndexField...
	self.codeBlobSelect.textfield.value = tostring(i)

	-- update textarea underlying vec as well ...
	-- TODO more proper way would be to memcpy back and forth and keep the two buffers separate ....
	self.uiTextArea.vec = self[self.blobField].vec
	self.uiTextArea:refreshText()
end

function EditCode:update()
	EditCode.super.update(self)

	-- ui controls

	self:setBlobIndex(self[self.blobIndexField])

	-- but not for text area ...
	self.uiTextArea.pos:set(0, spriteSize.y)
	self.uiTextArea.size:set(self.uiTextArea.parent.size)
	self.uiTextArea.size.y = self.uiTextArea.size.y - spriteSize.y

	self:newUI_update()
end

return EditCode
