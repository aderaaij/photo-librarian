# What a release is built with and where it's given out. release.sh and publish.sh read it.

# The app's public address. Every released copy asks the address it was built with for
# updates, for as long as it's on anyone's Mac, so one that's been given out is never taken
# away: copies up to 0.2.1 ask photolab.ardenlab.dev, which Site/wrangler.jsonc keeps beside
# this one. Where an address leads can change: Site/public/_redirects.
SITE="https://photolib.ardenlab.dev"

# The GitHub repository whose releases hold the downloads and the feed.
REPOSITORY="aderaaij/photo-librarian"

# Where a released copy looks for updates.
FEED_URL="$SITE/appcast.xml"

# The public half of the key updates are signed with. Sparkle's generate_keys made the pair,
# and prints this half again with -p. The private half is in the login keychain of the Mac
# that makes releases, and nowhere in this repository. A copy installs what's signed with it,
# or what carries the Developer ID signature the copy has itself, so a lost key is replaced
# by a release that brings a new one. Keep it safe all the same: whoever has it, and the
# address above, can give every copy an update.
FEED_PUBLIC_KEY="7hI57fSp4SBM/9+sf+MmSK0rg0g9bF+qyZ5ZTW3w388="
