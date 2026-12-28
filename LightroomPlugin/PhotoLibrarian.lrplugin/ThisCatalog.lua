-- Library > Plug-in Extras > Add Photo Librarian's Imports to This Catalog...
local LrApplication = import 'LrApplication'
local LrDialogs = import 'LrDialogs'
local LrTasks = import 'LrTasks'

local Handoff = require 'Handoff'

LrTasks.startAsyncTask(function()
    local catalog = LrApplication.activeCatalog()
    if Handoff.choice(catalog) == true then
        local answer = LrDialogs.confirm(
            'Photo Librarian adds its imports to "' .. Handoff.name(catalog) .. '"',
            'While Lightroom is open, what Photo Librarian imports is added to this catalog, where the files are.',
            'Keep Adding',
            'Cancel',
            'Stop Adding'
        )
        if answer == 'other' then Handoff.choose(catalog, false) end
    elseif Handoff.ask(catalog) then
        Handoff.start()
    end
end, 'Photo Librarian: this catalog')
