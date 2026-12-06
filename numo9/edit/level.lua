local EditLevel = require 'numo9.ui':subclass()

local UITextField = require 'numo9.ui.textfield'

function EditLevel:init(args)
	EditLevel.super.init(self, args)

	-- undo?

	self:newUI_setup()
	self:newUI_addEditTabs()

	local app = self.app

	self.codeTextField = UITextField{
		owner = self,
		pos = {0, 8},
		width = 256,
		events = {
			change = function(target, e)
				local modname = target.value
				local fn = modname:gsub('%.', '/')
				self.codeBlob = app.codeBlobForFilename[fn..'.lua']
					or app.codeBlobForFilename[fn..'.rua']
				-- or if it's just a number (and no 'require #' exists) then just use that blob #
				if not self.codeBlob then
					local index = tonumber(target.value)
					if index then
						self.codeBlob = app.blobs.code[1+index]
					end
				end
				self:refreshCodeBlob()
			end,
		},
	}
	self:addChild(self.codeTextField)

	self:onCartLoad()
end

function EditLevel:onCartLoad()
	local app = self.app
	self.codeTextField.value = ''
	self.codeBlob = nil
	self:refreshCodeBlob()
end

function EditLevel:refreshCodeBlob()
	if not self.codeBlob then
		self.levelData = nil
	else
		self.levelData = assert(load(self.codeBlob:toBinStr()))()
	end
end

function EditLevel:update()
	local app = self.app

	EditLevel.super.update(self)

	if not self.codeBlob then
		app:drawMenuText("specify a code blob: number or require path", 4, 128)
	else

		if not self.levelData then
			app:drawMenuText("got nil level data", 4,128)
		else
			app:drawMenuText("got level with "..#self.levelData.." entries", 4,128)
		end
	end

	self:newUI_update()
end

return EditLevel
