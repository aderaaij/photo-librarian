--[[
Adds what Photo Librarian imported to the catalog.

Photo Librarian keeps a line of the files its imports placed. This asks for it through
photolib, Photo Librarian's command line; adds each file to the catalog where it is, with
catalog:addPhoto, which is what "Add" does in Lightroom's own import; and tells Photo
Librarian how that went. Nothing is moved, copied, renamed or removed, on disk or in the
catalog, and only the catalog the user said yes for is added to.

A file stays in Photo Librarian's line until it's told the file is in the catalog. So a
round cut short loses nothing: the file is offered again, and found in the catalog by then.

catalog:addPhoto makes no import record, so nothing is in Lightroom's own Previous Import.
What came in last is in a collection instead, Photo Librarian > Latest Import, emptied when
the next import's photos start to arrive.

Lightroom says nothing when it finds a plug-in, and lists a new one switched off until it's
enabled in File > Plug-in Manager. So the first time a newly installed copy starts, it says
that it's running, and whether it has reached Photo Librarian.

The log is ~/Library/Logs/Adobe/Lightroom/LrClassicLogs/PhotoLibrarian.log.

Lightroom's Lua has no undeclared globals: every name here is a local.
]]

local LrApplication = import 'LrApplication'
local LrDate = import 'LrDate'
local LrDialogs = import 'LrDialogs'
local LrFileUtils = import 'LrFileUtils'
local LrLogger = import 'LrLogger'
local LrPathUtils = import 'LrPathUtils'
local LrPrefs = import 'LrPrefs'
local LrTasks = import 'LrTasks'

local config = require 'Config'

local logger = LrLogger('PhotoLibrarian')
logger:enable('logfile')

local prefs = LrPrefs.prefsForPlugin()

local Handoff = {}

-- Seconds between asking Photo Librarian, and files asked for at a time.
Handoff.interval = 10
Handoff.batch = 25

-- The collection that holds what came in last, and the set it's in.
Handoff.setName = 'Photo Librarian'
Handoff.collectionName = 'Latest Import'

-- The loop this copy of the plug-in started. Loading the plug-in again starts another, with
-- another token; prefs.loop names the one that goes on.
local token = nil
-- Whether a drain is under way in this copy.
local draining = false
-- So that Photo Librarian not answering is logged once, not every few seconds.
local unreachable = false

-- For /bin/sh: one argument, whatever is in it.
local function quote(text)
    return "'" .. string.gsub(text, "'", "'\\''") .. "'"
end

local function isFile(path)
    return LrFileUtils.exists(path) == 'file'
end

-- Photo Librarian's command line: the one this plug-in was installed with, else the app's
-- usual places.
local function photolib()
    local candidates = {}
    if config.photolib then candidates[#candidates + 1] = config.photolib end
    candidates[#candidates + 1] = '/Applications/Photo Librarian.app/Contents/Helpers/photolib'
    candidates[#candidates + 1] = LrPathUtils.child(
        LrPathUtils.getStandardFilePath('home'), 'Applications/Photo Librarian.app/Contents/Helpers/photolib'
    )
    for _, path in ipairs(candidates) do
        if isFile(path) then return path end
    end
    return nil
end

local runs = 0

-- Runs photolib with arguments that are already quoted where they need it. Returns its exit
-- status and what it printed; nil when photolib isn't there. It never starts Photo Librarian.
local function run(arguments)
    local path = photolib()
    if not path then return nil, '' end
    local parts = { quote(path) }
    if config.socket then
        parts[#parts + 1] = '--socket'
        parts[#parts + 1] = quote(config.socket)
    end
    parts[#parts + 1] = '--quiet'
    parts[#parts + 1] = '--no-launch'
    for _, argument in ipairs(arguments) do parts[#parts + 1] = argument end

    runs = runs + 1
    local output = LrPathUtils.child(
        LrPathUtils.getStandardFilePath('temp'),
        string.format('photolibrarian-lightroom-%d-%d.txt', math.floor(LrDate.currentTime()), runs)
    )
    local status = LrTasks.execute(table.concat(parts, ' ') .. ' > ' .. quote(output) .. ' 2>/dev/null')
    local text = ''
    if isFile(output) then
        text = LrFileUtils.readFile(output) or ''
        LrFileUtils.delete(output)
    end
    return status, text
end

-- The catalog's name, as Lightroom's title bar has it.
function Handoff.name(catalog)
    local leaf = LrPathUtils.leafName(catalog:getPath())
    return (string.gsub(leaf, '%.lrcat$', ''))
end

-- Whether this catalog takes Photo Librarian's imports: true, false, or nil when the user
-- hasn't been asked.
local function key(catalog)
    return 'catalog:' .. catalog:getPath()
end

function Handoff.choice(catalog)
    return prefs[key(catalog)]
end

function Handoff.choose(catalog, value)
    prefs[key(catalog)] = value
    logger:info((value and 'Adding to ' or 'Not adding to ') .. catalog:getPath())
end

-- Asks whether this catalog takes Photo Librarian's imports, and keeps the answer.
function Handoff.ask(catalog, waiting)
    local who = 'Photo Librarian'
    if waiting and waiting > 0 then
        who = string.format('Photo Librarian has %d new %s. It', waiting, waiting == 1 and 'file' or 'files')
    end
    local about = who .. " can add what it imports to this catalog while Lightroom is open: "
        .. "each new photo where it is, as Add does in Lightroom's own import. Nothing is moved or copied. "
        .. "What came in last is in the collection " .. Handoff.setName .. " > " .. Handoff.collectionName .. ". "
        .. "Library > Plug-in Extras changes this later."
    local answer = LrDialogs.confirm(
        'Add Photo Librarian\'s imports to "' .. Handoff.name(catalog) .. '"?',
        about,
        'Add to This Catalog',
        'Not This Catalog'
    )
    Handoff.choose(catalog, answer == 'ok')
    return answer == 'ok'
end

-- What Photo Librarian has for Lightroom now: a list of { id, session, path }, the session
-- being the import that placed the file, and how many wait in all. Nil when it can't be asked: not running, or not installed.
function Handoff.pending(catalog)
    local arguments = {
        'lightroom', 'pending', '--plain',
        '--limit', tostring(Handoff.batch),
        '--catalog', quote(catalog:getPath()),
    }
    -- Which install this copy is: Lightroom reads a plug-in when it starts, so Photo Librarian
    -- can't otherwise tell whether the one asking is the one it last installed.
    if config.installed then
        arguments[#arguments + 1] = '--plug-in'
        arguments[#arguments + 1] = quote(config.installed)
    end
    local status, text = run(arguments)
    if status ~= 0 then
        if not unreachable then logger:info('Photo Librarian is not answering (' .. tostring(status) .. ')') end
        unreachable = true
        return nil
    end
    if unreachable then logger:info('Photo Librarian is answering again') end
    unreachable = false
    local files, waiting = {}, 0
    for line in string.gmatch(text, '[^\r\n]+') do
        local count = string.match(line, '^#waiting\t(%d+)$')
        if count then
            waiting = tonumber(count)
        elseif string.sub(line, 1, 1) ~= '#' then
            local id, session, path = string.match(line, '^(%d+)\t([^\t]*)\t(.+)$')
            if id then files[#files + 1] = { id = id, session = session, path = path } end
        end
    end
    return files, waiting
end

-- Tells Photo Librarian which files are in the catalog now, or which Lightroom wouldn't take.
local function report(kind, ids, reason)
    if #ids == 0 then return true end
    local arguments = { 'lightroom', kind }
    if reason then
        arguments[#arguments + 1] = '--reason'
        arguments[#arguments + 1] = quote(string.sub(reason, 1, 300))
    end
    for _, id in ipairs(ids) do arguments[#arguments + 1] = id end
    local status = run(arguments)
    if status ~= 0 then logger:warn('Could not tell Photo Librarian: ' .. kind .. ' ' .. table.concat(ids, ' ')) end
    return status == 0
end

-- Why Lightroom wouldn't take a file, for a person to read. What it gives a file that isn't a
-- photo is "canReadFile: <AgErrorID>dng_error_bad_format</AgErrorID>" (Lightroom Classic 16.1).
function Handoff.plain(problem)
    local text = tostring(problem)
    local id = string.match(text, '<AgErrorID>(.-)</AgErrorID>')
    if id == 'dng_error_bad_format' then
        return "Lightroom can't read it: damaged, or not a photo (" .. id .. ')'
    end
    return (string.gsub(text, '</?AgErrorID>', ''))
end

-- Adds one file. Returns 'added'; 'already', when the catalog has it; 'busy', when the
-- catalog couldn't be written to in time, which is no fault of the file's; or 'refused' and why.
local function add(catalog, path)
    if not isFile(path) then
        return 'refused', "Lightroom can't find the file. Is its drive connected?"
    end
    if catalog:findPhotoByPath(path) then return 'already' end
    local outcome = nil
    local ok, problem = LrTasks.pcall(function()
        outcome = catalog:withWriteAccessDo('Add from Photo Librarian', function()
            catalog:addPhoto(path)
        end, { timeout = 30 })
    end)
    if not ok then
        -- Something else added it meanwhile: that's what was wanted.
        if catalog:findPhotoByPath(path) then return 'already' end
        return 'refused', Handoff.plain(problem)
    end
    if outcome == 'aborted' or outcome == 'queued' then return 'busy' end
    return 'added'
end

-- A write to the catalog that waits its turn. False when the catalog stayed busy.
local function write(catalog, action, work)
    local outcome = catalog:withWriteAccessDo(action, work, { timeout = 30 })
    return outcome ~= 'aborted' and outcome ~= 'queued'
end

local function named(items, name)
    for _, item in ipairs(items or {}) do
        if item:getName() == name then return item end
    end
    return nil
end

-- The Latest Import collection, made the first time it's needed. It's looked for by name, so
-- one the user renamed or removed is made again. What a write makes can't be read until the
-- write has ended, so each is made in a write of its own and then looked for.
local function latest(catalog)
    local set = named(catalog:getChildCollectionSets(), Handoff.setName)
    if not set then
        write(catalog, 'Photo Librarian: collection set', function()
            catalog:createCollectionSet(Handoff.setName, nil, true)
        end)
        set = named(catalog:getChildCollectionSets(), Handoff.setName)
        if not set then return nil end
    end
    local collection = named(set:getChildCollections(), Handoff.collectionName)
    if not collection then
        write(catalog, 'Photo Librarian: ' .. Handoff.collectionName, function()
            catalog:createCollection(Handoff.collectionName, set, true)
        end)
        collection = named(set:getChildCollections(), Handoff.collectionName)
    end
    return collection
end

-- Which imports the collection holds, and whether Photo Librarian's line has run empty since
-- a photo last went in: both kept by the catalog's path, as flat values, which is what a
-- plug-in's preferences keep for certain.
local function sessionsKey(catalog) return 'latest:' .. catalog:getPath() end
local function emptiedKey(catalog) return 'emptied:' .. catalog:getPath() end

local function ranEmpty(catalog)
    if prefs[emptiedKey(catalog)] ~= true then prefs[emptiedKey(catalog)] = true end
end

-- Puts photos that are in the catalog now in Latest Import, and returns how many.
--
-- The collection holds what came in last: one import, or several that were waiting together
-- (a weekend's cards, with Lightroom closed). So a photo of an import it doesn't hold yet
-- empties it first when the line has run empty since the last photo went in, and joins what's
-- there when it hasn't. An import that trickles in while it's being copied stays one lot:
-- the collection holds its import already.
--
-- Photos only ever leave the collection, never the catalog. And a collection that can't be
-- made or written is no reason to hold up the catalog: it's logged, and the photos are in
-- their folders.
local function collect(catalog, arrived)
    if #arrived == 0 then return 0 end
    local put = 0
    local ok, problem = LrTasks.pcall(function()
        local held = {}
        for session in string.gmatch(prefs[sessionsKey(catalog)] or '', '[^,]+') do held[session] = true end
        local emptied = prefs[emptiedKey(catalog)] ~= false
        local fresh = false
        local photos = {}
        for _, item in ipairs(arrived) do
            -- With Lightroom set to take a JPEG beside a RAW for the RAW's sidecar, the JPEG
            -- is no photo of its own, and there's none to find.
            local photo = catalog:findPhotoByPath(item.path)
            if photo then
                local session = item.session ~= '' and item.session or '-'
                if not held[session] then
                    if emptied then
                        held = {}
                        fresh = true
                    end
                    held[session] = true
                end
                emptied = false
                photos[#photos + 1] = photo
            end
        end
        if #photos == 0 then return end
        local collection = latest(catalog)
        if not collection then
            logger:warn('No ' .. Handoff.collectionName .. ' collection could be made')
            return
        end
        local written = write(catalog, 'Photo Librarian: ' .. Handoff.collectionName, function()
            if fresh then collection:removeAllPhotos() end
            collection:addPhotos(photos)
        end)
        if not written then
            logger:info('The catalog is busy: ' .. tostring(#photos) .. ' photos are not in ' .. Handoff.collectionName)
            return
        end
        local list = {}
        for session in pairs(held) do list[#list + 1] = session end
        table.sort(list)
        prefs[sessionsKey(catalog)] = table.concat(list, ',')
        prefs[emptiedKey(catalog)] = false
        put = #photos
        if fresh then logger:info(Handoff.collectionName .. ' emptied for a new import') end
    end)
    if not ok then logger:warn(Handoff.collectionName .. ': ' .. tostring(problem)) end
    return put
end

-- One round: asks, adds what's offered, and says how it went. Returns counts, with how many
-- were offered and how many wait in all; nil when Photo Librarian couldn't be asked.
function Handoff.round(catalog)
    local files, waiting = Handoff.pending(catalog)
    if not files then return nil end
    local count = { offered = #files, waiting = waiting, added = 0, already = 0, refused = 0, collected = 0, stopped = false, refusals = {} }
    local done, arrived = {}, {}
    -- Into the collection first, then Photo Librarian is told: told and not collected, a photo
    -- would never get there, and collected twice is collected once.
    local function settle()
        count.collected = count.collected + collect(catalog, arrived)
        report('added', done)
        done, arrived = {}, {}
    end
    for _, file in ipairs(files) do
        if token and prefs.loop ~= token then
            count.stopped = true
            break
        end
        local outcome, problem = add(catalog, file.path)
        if outcome == 'added' or outcome == 'already' then
            done[#done + 1] = file.id
            arrived[#arrived + 1] = { path = file.path, session = file.session }
            count[outcome] = count[outcome] + 1
            logger:info(outcome .. ': ' .. file.path)
        elseif outcome == 'refused' then
            count.refused = count.refused + 1
            count.refusals[#count.refusals + 1] = { path = file.path, reason = tostring(problem) }
            logger:warn('refused: ' .. file.path .. ': ' .. tostring(problem))
            report('refused', { file.id }, problem)
        else
            logger:info('The catalog is busy: the rest waits')
            count.stopped = true
            break
        end
        if #done >= 10 then settle() end
        LrTasks.yield()
    end
    settle()
    return count
end

-- Says which files Lightroom wouldn't take, in a dialog that stays until it's answered: a bezel
-- is gone in three seconds, and a photo that isn't in the catalog is something to know about.
-- Once a file: Photo Librarian doesn't offer it again until it's asked to.
function Handoff.tell(refusals)
    local lines = {}
    for index, refusal in ipairs(refusals) do
        if index > 8 then
            lines[#lines + 1] = string.format('and %d more', #refusals - 8)
            break
        end
        lines[#lines + 1] = LrPathUtils.leafName(refusal.path) .. ': ' .. refusal.reason
    end
    local title = "Lightroom wouldn't take 1 of Photo Librarian's files"
    if #refusals ~= 1 then
        title = string.format("Lightroom wouldn't take %d of Photo Librarian's files", #refusals)
    end
    LrDialogs.message(
        title,
        table.concat(lines, '\n') .. '\n\n'
            .. (#refusals == 1 and "It's where Photo Librarian put it, and isn't in this catalog. " or "They're where Photo Librarian put them, and aren't in this catalog. ")
            .. "Photo Librarian's Settings list what Lightroom wouldn't take, and can offer it again.",
        'warning'
    )
end

-- Rounds until the line is empty, then says once what was added. Returns the totals; nil
-- when Photo Librarian couldn't be asked; { busy = true } when a drain is under way already.
function Handoff.drain(catalog)
    if draining then return { busy = true, added = 0, already = 0, refused = 0 } end
    draining = true
    local total = { added = 0, already = 0, refused = 0, collected = 0 }
    local refusals = {}
    local asked = false
    local ok, problem = LrTasks.pcall(function()
        while true do
            local count = Handoff.round(catalog)
            if not count then break end
            asked = true
            total.added = total.added + count.added
            total.already = total.already + count.already
            total.refused = total.refused + count.refused
            total.collected = total.collected + count.collected
            if count.offered == 0 then ranEmpty(catalog) end
            for _, refusal in ipairs(count.refusals) do refusals[#refusals + 1] = refusal end
            -- Nothing offered: done, or the rest is on a drive that isn't connected.
            if count.offered == 0 or count.stopped then break end
        end
    end)
    draining = false
    if not ok then
        logger:error('Adding stopped: ' .. tostring(problem))
        return nil
    end
    if total.added > 0 then
        local message = string.format('Photo Librarian: %d %s added', total.added, total.added == 1 and 'photo' or 'photos')
        if total.collected > 0 then message = message .. ', in ' .. Handoff.collectionName end
        LrDialogs.showBezel(message, 3)
    end
    if #refusals > 0 then Handoff.tell(refusals) end
    if not asked then return nil end
    return total
end

-- Says that the plug-in is running, once an install. Lightroom says nothing when it finds a
-- plug-in, and lists a new one switched off until it's enabled in Plug-in Manager: this is the
-- first sign in Lightroom that it's on. The first time in a dialog, with how this catalog
-- stands; after an update in a bezel.
local function greet()
    local stamp = config.installed
    if not stamp or prefs.greeted == stamp then return end
    local first = prefs.greeted == nil
    prefs.greeted = stamp
    local title = "Photo Librarian's plug-in" .. (config.version and (' ' .. config.version) or '') .. ' is running'
    logger:info(title)
    if not first then
        LrDialogs.showBezel(title, 3)
        return
    end
    local catalog = LrApplication.activeCatalog()
    local lines = {}
    if Handoff.pending(catalog) then
        lines[#lines + 1] = 'It has reached Photo Librarian, and asks it every ten seconds for what it has imported.'
    else
        lines[#lines + 1] = "Photo Librarian isn't answering yet. Is it open? It's asked again every ten seconds, "
            .. 'and what it imports meanwhile waits.'
    end
    local choice = Handoff.choice(catalog)
    local name = '"' .. Handoff.name(catalog) .. '"'
    if choice == true then
        lines[#lines + 1] = 'New photos are added to this catalog, ' .. name .. ', where they are. What came in last is in the collection '
            .. Handoff.setName .. ' > ' .. Handoff.collectionName .. '. Library > Plug-in Extras changes that.'
    elseif choice == false then
        lines[#lines + 1] = 'This catalog, ' .. name .. ", doesn't take Photo Librarian's imports. Library > Plug-in Extras changes that."
    else
        lines[#lines + 1] = "The first time it has new photos, you're asked whether this catalog, " .. name .. ', takes them.'
    end
    LrDialogs.message(title, table.concat(lines, '\n\n'), 'info')
end

-- What the loop does every few seconds.
local function tick()
    local catalog = LrApplication.activeCatalog()
    local choice = Handoff.choice(catalog)
    if choice == false then return end
    if choice == nil then
        -- Not asked yet for this catalog. Ask once, and only when there's something to add.
        local files, waiting = Handoff.pending(catalog)
        if not files or waiting == 0 then return end
        if not Handoff.ask(catalog, waiting) then return end
    end
    Handoff.drain(catalog)
end

-- Starts asking. Safe to call again: the newest loop is the one that goes on.
function Handoff.start()
    token = string.format('%d-%d', math.floor(LrDate.currentTime()), math.random(1, 1000000))
    local mine = token
    prefs.loop = mine
    LrTasks.startAsyncTask(function()
        -- Let Lightroom finish opening its catalog.
        LrTasks.sleep(3)
        logger:info('Asking Photo Librarian every ' .. tostring(Handoff.interval) .. ' seconds')
        -- Only the loop that goes on greets: switching the plug-in on starts two, and a
        -- greeting under a question of the other's would be two dialogs at once.
        if prefs.loop == mine then
            local greeted, trouble = LrTasks.pcall(greet)
            if not greeted then logger:error('Could not say the plug-in is running: ' .. tostring(trouble)) end
        end
        while prefs.loop == mine do
            local ok, problem = LrTasks.pcall(tick)
            if not ok then logger:error('A round failed: ' .. tostring(problem)) end
            local waited = 0
            while waited < Handoff.interval and prefs.loop == mine do
                LrTasks.sleep(1)
                waited = waited + 1
            end
        end
        logger:info('Stopped asking')
    end, 'Photo Librarian')
end

function Handoff.stop()
    prefs.loop = ''
end

return Handoff
