--[[
Stands in for Lightroom Classic, to run the plug-in without it: mocked Lr* modules, Lightroom's
rule against undeclared globals, and a real photolib. Point it at a plug-in a test instance
installed (photolib --socket ... lightroom install --to <folder>), never at the installed app's.
It needs a Lua 5.1, as Lightroom has; macOS doesn't come with one.

    lua mock.lua <folder>/PhotoLibrarian.lrplugin run=loop answers=ok sleeps=15

run=loop          Lightroom starting: the init script, and the loop for "sleeps" seconds
run=addnow        Library > Plug-in Extras > Add Photo Librarian's Imports Now
run=thiscatalog   ... > Add Photo Librarian's Imports to This Catalog...
run=reload        Plug-in Manager's Reload Plug-in: the old loop has to end
run=enable        Plug-in Manager's Enable, or Add: the init script and the enable script, back to back
answers=ok,other  what each dialog is answered with, in turn: ok, cancel or other
choice=true|false whether the catalog was said yes or no for already
catalog=<path>    the catalog's path
refuse=<text>     a file with this in its path is one Lightroom won't take
have=<path>       a file the catalog has already
busy=1            a catalog that can't be written to in time
state=<file>      keeps the catalog, its collections and the plug-in's preferences between runs,
                  as Lightroom does: one run an import, the next run the import after
trace=1           every command line the plug-in runs

It prints what happened, a line each: confirm, bezel, message, log, photo (added to the catalog),
collection (and what's in it), choice, and a summary. What it can't tell is how Lightroom itself behaves.
]]

local plugin = arg[1]
local options = {}
for i = 2, #arg do
    local k, v = string.match(arg[i], '^([%w]+)=(.*)$')
    if k then options[k] = v end
end

package.path = plugin .. '/?.lua;' .. package.path

local function q(text) return "'" .. string.gsub(text, "'", "'\\''") .. "'" end

local state = {
    catalog = options.catalog or '/tmp/Test Catalog.lrcat',
    photos = {}, order = {},
    answers = {},
    sleeps = 0, maxSleeps = tonumber(options.sleeps or '15'),
    inGate = false, gates = 0, commands = 0,
}
for answer in string.gmatch(options.answers or '', '[^,]+') do state.answers[#state.answers + 1] = answer end
if options.have then state.photos[options.have] = true end

local prefs = {}
-- Collection sets by name, each a table of collections by name, each a list of paths.
local sets = {}
if options.state then
    local saved = io.open(options.state, 'r')
    if saved then
        saved:close()
        local kept = dofile(options.state)
        prefs = kept.prefs or {}
        sets = kept.sets or {}
        for _, path in ipairs(kept.photos or {}) do
            state.photos[path] = true
        end
    end
end
if options.choice == 'true' then prefs['catalog:' .. state.catalog] = true end
if options.choice == 'false' then prefs['catalog:' .. state.catalog] = false end

local function out(kind, ...)
    local parts = { kind }
    for _, value in ipairs({ ... }) do parts[#parts + 1] = (string.gsub(tostring(value), '[\r\n\t]', ' ')) end
    print(table.concat(parts, '\t'))
end

local tasks = {}
local modules = {}

modules.LrTasks = {
    startAsyncTask = function(f, name) tasks[#tasks + 1] = f end,
    sleep = function(seconds)
        state.sleeps = state.sleeps + seconds
        if state.sleeps >= state.maxSleeps then prefs.loop = '' end
    end,
    pcall = pcall,
    yield = function() end,
    execute = function(command)
        state.commands = state.commands + 1
        if options.trace then out('execute', command) end
        return os.execute(command)
    end,
}

modules.LrFileUtils = {
    exists = function(path)
        if os.execute('test -f ' .. q(path)) == 0 then return 'file' end
        if os.execute('test -d ' .. q(path)) == 0 then return 'directory' end
        return false
    end,
    readFile = function(path)
        local f = assert(io.open(path, 'rb'))
        local text = f:read('*a')
        f:close()
        return text
    end,
    delete = function(path) return os.remove(path) end,
}

modules.LrPathUtils = {
    child = function(a, b) return (string.gsub(a, '/$', '')) .. '/' .. b end,
    leafName = function(path) return string.match(path, '[^/]+$') end,
    getStandardFilePath = function(which)
        if which == 'temp' then return (string.gsub(os.getenv('TMPDIR') or '/tmp', '/$', '')) end
        if which == 'home' then return os.getenv('HOME') end
        error('getStandardFilePath: ' .. tostring(which))
    end,
}

modules.LrPrefs = { prefsForPlugin = function() return prefs end }

modules.LrLogger = function(name)
    local logger = {}
    function logger:enable(action) assert(action == 'logfile') end
    for _, level in ipairs({ 'info', 'warn', 'error', 'trace', 'debug' }) do
        logger[level] = function(self, message) out('log', level, message) end
    end
    return logger
end

modules.LrDate = { currentTime = function() return os.time() - 978307200 + 0.25 end }

modules.LrDialogs = {
    confirm = function(message, info, action, cancel, other)
        local answer = table.remove(state.answers, 1) or 'cancel'
        out('confirm', message, info, action, cancel, other or '-', '=> ' .. answer)
        return answer
    end,
    showBezel = function(message, delay) out('bezel', message) end,
    message = function(message, info, style) out('message', message, info, style or '') end,
}

local catalog = {}
function catalog:getPath() return state.catalog end
function catalog:findPhotoByPath(path)
    if state.photos[path] then return { path = path } end
    return nil
end
function catalog:withWriteAccessDo(name, f, params)
    assert(type(name) == 'string' and type(f) == 'function', 'withWriteAccessDo: name and function')
    assert(type(params) == 'table' and type(params.timeout) == 'number', 'withWriteAccessDo without a timeout throws when the catalog is busy')
    assert(not state.inGate, 'withWriteAccessDo called recursively')
    if options.busy then return 'aborted' end
    state.inGate = true
    state.gates = state.gates + 1
    local ok, problem = pcall(f)
    state.inGate = false
    if not ok then error(problem, 0) end
    return 'executed'
end
function catalog:addPhoto(path)
    assert(state.inGate, 'addPhoto outside withWriteAccessDo')
    if options.refuse and string.find(path, options.refuse, 1, true) then
        -- Lightroom Classic 16.1's own words for a file that isn't a photo.
        error('canReadFile: <AgErrorID>dng_error_bad_format</AgErrorID>', 0)
    end
    if os.execute('test -f ' .. q(path)) ~= 0 then error('the path does not exist: ' .. path, 0) end
    if state.photos[path] then error('already in the catalog: ' .. path, 0) end
    state.photos[path] = true
    state.order[#state.order + 1] = path
    return { path = path }
end

-- Collections. What a write makes "is not available for access until that function returns"
-- (Adobe's API reference), so reading one made in the write that's still open is an error here.
local function unreadable(object)
    return state.inGate and object.madeIn == state.gates
end
local objects = {}
local function collectionObject(setName, name, madeIn)
    local key = setName .. '/' .. name
    if not objects[key] then
        local collection = { madeIn = madeIn }
        function collection:getName()
            assert(not unreadable(self), 'a collection read in the write that made it')
            return name
        end
        function collection:getPhotos()
            assert(not unreadable(self), 'a collection read in the write that made it')
            local photos = {}
            for _, path in ipairs(sets[setName][name]) do photos[#photos + 1] = { path = path } end
            return photos
        end
        function collection:addPhotos(photos)
            assert(state.inGate, 'addPhotos outside withWriteAccessDo')
            assert(type(photos) == 'table', 'addPhotos takes an array of photos')
            local paths = sets[setName][name]
            for _, photo in ipairs(photos) do
                assert(type(photo) == 'table' and state.photos[photo.path], 'addPhotos: not a photo of this catalog')
                local there = false
                for _, path in ipairs(paths) do there = there or path == photo.path end
                if not there then paths[#paths + 1] = photo.path end
            end
        end
        function collection:removeAllPhotos()
            assert(state.inGate, 'removeAllPhotos outside withWriteAccessDo')
            sets[setName][name] = {}
        end
        objects[key] = collection
    end
    return objects[key]
end
local function setObject(name, madeIn)
    local key = name .. '/'
    if not objects[key] then
        local set = { isSet = true, name = name, madeIn = madeIn }
        function set:getName()
            assert(not unreadable(self), 'a collection set read in the write that made it')
            return name
        end
        function set:getChildCollections()
            assert(not unreadable(self), 'a collection set read in the write that made it')
            local children = {}
            for child in pairs(sets[name]) do children[#children + 1] = collectionObject(name, child) end
            return children
        end
        objects[key] = set
    end
    return objects[key]
end
function catalog:getChildCollectionSets()
    local found = {}
    for name in pairs(sets) do found[#found + 1] = setObject(name) end
    return found
end
function catalog:createCollectionSet(name, parent, canReturnPrior)
    assert(state.inGate, 'createCollectionSet outside withWriteAccessDo')
    assert(type(name) == 'string' and parent == nil, 'createCollectionSet: a name, at the top level')
    if sets[name] then return canReturnPrior and setObject(name) or nil end
    sets[name] = {}
    return setObject(name, state.gates)
end
function catalog:createCollection(name, parent, canReturnPrior)
    assert(state.inGate, 'createCollection outside withWriteAccessDo')
    assert(type(name) == 'string' and type(parent) == 'table' and parent.isSet, 'createCollection: a name, in a set')
    if sets[parent.name][name] then return canReturnPrior and collectionObject(parent.name, name) or nil end
    sets[parent.name][name] = {}
    return collectionObject(parent.name, name, state.gates)
end
modules.LrApplication = { activeCatalog = function() return catalog end }

-- Lightroom's Lua: a module by name, and no undeclared globals.
rawset(_G, 'import', function(name)
    return modules[name] or error('import: no module ' .. tostring(name))
end)
setmetatable(_G, {
    __index = function(_, k) error('read of an undeclared global: ' .. tostring(k), 2) end,
    __newindex = function(_, k) error('write to an undeclared global: ' .. tostring(k), 2) end,
})

local function runTasks()
    while #tasks > 0 do
        local task = table.remove(tasks, 1)
        local ok, problem = pcall(task)
        if not ok then out('TASK ERROR', problem) end
    end
end

local function script(name)
    local chunk = assert(loadfile(plugin .. '/' .. name))
    local result = chunk()
    runTasks()
    return result
end

local info = script('Info.lua')
out('info', info.LrToolkitIdentifier, info.LrInitPlugin, info.VERSION.major .. '.' .. info.VERSION.minor)
for _, key in ipairs({ 'LrInitPlugin', 'LrEnablePlugin', 'LrShutdownPlugin', 'LrDisablePlugin' }) do
    assert(io.open(plugin .. '/' .. info[key], 'r'), key .. ' names a script that is not there')
end
for _, item in ipairs(info.LrLibraryMenuItems) do
    assert(io.open(plugin .. '/' .. item.file, 'r'), item.title .. ' names a script that is not there')
end

local run = options.run or 'loop'
if run == 'loop' then
    script(info.LrInitPlugin)
elseif run == 'addnow' then
    script('AddNow.lua')
elseif run == 'thiscatalog' then
    script('ThisCatalog.lua')
elseif run == 'enable' then
    -- Lightroom Classic 16.1 runs the init script and then the enable script before either's
    -- loop has had a turn: two starts, of which the second goes on.
    local Handoff = require 'Handoff'
    Handoff.start()
    local first = table.remove(tasks, 1)
    Handoff.start()
    local second = table.remove(tasks, 1)
    local ok, problem = pcall(first)      -- must end at once, and say nothing
    out('first loop', ok and 'ended' or problem, 'sleeps ' .. state.sleeps)
    state.sleeps = 0
    ok, problem = pcall(second)
    out('second loop', ok and 'ended' or problem, 'sleeps ' .. state.sleeps)
elseif run == 'reload' then
    -- Lightroom's "Reload Plug-in": the shutdown script, the modules forgotten, the init script again.
    local Handoff = require 'Handoff'
    Handoff.start()                       -- the first loop, not run yet
    local first = table.remove(tasks, 1)
    script(info.LrShutdownPlugin)
    package.loaded['Handoff'] = nil
    local again = require 'Handoff'
    again.start()                         -- the second loop
    local second = table.remove(tasks, 1)
    state.maxSleeps = 4
    local ok, problem = pcall(first)      -- must end at once: it is no longer the loop that goes on
    out('first loop', ok and 'ended' or problem, 'sleeps ' .. state.sleeps)
    state.sleeps = 0
    ok, problem = pcall(second)
    out('second loop', ok and 'ended' or problem, 'sleeps ' .. state.sleeps)
end

for _, path in ipairs(state.order) do out('photo', path) end
for setName, collections in pairs(sets) do
    for name, paths in pairs(collections) do
        out('collection', setName .. ' > ' .. name, #paths .. ' photos')
        for _, path in ipairs(paths) do out('  in it', path) end
    end
end
if options.state then
    local function written(value)
        if type(value) == 'table' then
            local parts = {}
            for k, v in pairs(value) do parts[#parts + 1] = '[' .. written(k) .. '] = ' .. written(v) end
            table.sort(parts)
            return '{ ' .. table.concat(parts, ', ') .. ' }'
        elseif type(value) == 'string' then
            return string.format('%q', value)
        end
        return tostring(value)
    end
    local photos = {}
    for path in pairs(state.photos) do photos[#photos + 1] = path end
    table.sort(photos)
    local keep = assert(io.open(options.state, 'w'))
    keep:write('return ' .. written({ prefs = prefs, sets = sets, photos = photos }) .. '\n')
    keep:close()
end
local choice = prefs['catalog:' .. state.catalog]
out('choice', choice == nil and 'none' or tostring(choice))
out('summary', 'gates ' .. state.gates, 'commands ' .. state.commands, 'sleeps ' .. state.sleeps)
