#!/bin/sh
set -eu

"$(dirname "$0")/check-boundaries.sh"
# The provider corpus is generated from the fetched examples; the checked-in Swift must match them.
python3 -I "$(dirname "$0")/provider-corpus/generate.py" --check
python3 -I "$(dirname "$0")/test_mutation.py"
python3 -I "$(dirname "$0")/test_release.py"
python3 -I "$(dirname "$0")/test_integrations.py"
xcodegen
# Compile Debug and Release builds without requiring a distribution certificate,
# and verify the APFS-safe embedded CLI helper layout in Release.
xcodebuild -scheme Syrup -configuration Debug build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
release_derived=$(mktemp -d "${TMPDIR:-/tmp}/syrup-release-check.XXXXXX")
trap 'rm -rf "$release_derived"' EXIT
xcodebuild -scheme Syrup -configuration Release -derivedDataPath "$release_derived" build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
test -x "$release_derived/Build/Products/Release/Syrup.app/Contents/MacOS/Syrup"
test -x "$release_derived/Build/Products/Release/Syrup.app/Contents/Helpers/syrup"
rm -rf "$release_derived"
trap - EXIT
"$(dirname "$0")/test-isolated.sh"
# Breaks the Swift lines this branch changed, one at a time, and fails if the suite still passes.
python3 -I "$(dirname "$0")/mutation.py"
