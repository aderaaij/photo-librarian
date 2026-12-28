-- Library > Plug-in Extras > Add Photo Librarian's Imports Now.
local LrApplication = import 'LrApplication'
local LrDialogs = import 'LrDialogs'
local LrTasks = import 'LrTasks'

local Handoff = require 'Handoff'

LrTasks.startAsyncTask(function()
    local catalog = LrApplication.activeCatalog()
    if Handoff.choice(catalog) ~= true and not Handoff.ask(catalog) then return end
    Handoff.start()
    local total = Handoff.drain(catalog)
    if not total then
        LrDialogs.message(
            "Photo Librarian didn't answer",
            'Is Photo Librarian running? It keeps the list of what it imported.',
            'info'
        )
    elseif total.busy then
        LrDialogs.showBezel("Photo Librarian's imports are being added already")
    elseif total.added + total.already + total.refused == 0 then
        LrDialogs.showBezel('Photo Librarian: nothing new to add')
    end
end, 'Photo Librarian: add now')
