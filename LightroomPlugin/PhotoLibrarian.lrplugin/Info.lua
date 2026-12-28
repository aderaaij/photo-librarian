--[[
Photo Librarian's plug-in for Lightroom Classic.

Adds what Photo Librarian imported to the catalog, where the files are, while Lightroom is
open. Photo Librarian (a Mac app) installs this folder and writes Config.lua into it; the
rest is in Handoff.lua.
]]

return {
    LrSdkVersion = 13.0,
    LrSdkMinimumVersion = 6.0,
    LrToolkitIdentifier = 'com.ardennl.photolibrarian.lightroom',
    LrPluginName = 'Photo Librarian',

    -- Start asking as soon as Lightroom has started, not when a menu item is first used.
    LrInitPlugin = 'Start.lua',
    LrForceInitPlugin = true,
    LrEnablePlugin = 'Start.lua',
    LrShutdownPlugin = 'Stop.lua',
    LrDisablePlugin = 'Stop.lua',

    LrLibraryMenuItems = {
        { title = "Add Photo Librarian's Imports Now", file = 'AddNow.lua' },
        { title = "Add Photo Librarian's Imports to This Catalog...", file = 'ThisCatalog.lua' },
    },

    VERSION = { major = 1, minor = 0, revision = 1, build = 2 },
}
