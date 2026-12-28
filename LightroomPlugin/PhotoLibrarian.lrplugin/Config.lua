-- Where to ask, and which install this is. Photo Librarian writes this file when it installs the
-- plug-in: the photolib inside the app, a socket only for a test instance, and when the install
-- was made. Nil means the installed app, and a copy nobody installed.
return {
    photolib = nil,
    socket = nil,
    installed = nil,
    version = nil,
}
