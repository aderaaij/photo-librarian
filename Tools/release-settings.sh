# What a release is built with and where it's given out. release.sh and publish.sh read it.

# The app's public address. Every released copy asks it for updates for as long as it's on
# anyone's Mac, so it never changes. Where it leads can: Site/public/_redirects.
SITE="https://photolab.ardenlab.dev"

# The GitHub repository whose releases hold the downloads and the feed.
REPOSITORY="aderaaij/photo-librarian"

# Where a released copy looks for updates.
FEED_URL="$SITE/appcast.xml"

# The public half of the key updates are signed with. Sparkle's generate_keys made the pair,
# and prints this half again with -p. The private half is in the login keychain of the Mac
# that makes releases, and nowhere in this repository. A copy installs only what's signed
# with it, so the key outlives every release: lose it and no copy that's out can be updated.
FEED_PUBLIC_KEY="7hI57fSp4SBM/9+sf+MmSK0rg0g9bF+qyZ5ZTW3w388="
