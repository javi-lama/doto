# The macOS 27 SDK makes @State a macro whose plugin ships only with full Xcode.
# With the Command Line Tools alone, build against the 26.x SDK instead.
if ! xcodebuild -version >/dev/null 2>&1; then
  sdk=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1)
  [ -n "$sdk" ] && export SDKROOT="$sdk"
fi
