local EditLevel = require 'numo9.ui':subclass()

function EditLevel:init(args)
	EditLevel.super.init(self, args)

	-- undo?

	self:newUI_setup()
	self:newUI_addEditTabs()

	self:onCartLoad()
end

function EditLevel:onCartLoad()
end

function EditLevel:update()
	EditLevel.super.update(self)

	---------------- TOOLTIP ----------------
	self:guiSetClipRect(-1000, 0, 3000, 256)
	self:newUI_update()
end

return EditLevel
