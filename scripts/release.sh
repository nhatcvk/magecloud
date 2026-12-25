#!/usr/bin/env bash
# Packages a release: a universal build/MageCloud.app zipped as build/MageCloud.zip, plus its SHA-256.
# Usage: scripts/release.sh 0.2.0      (needs the full Xcode)
# The GitHub workflow runs this when a tag like v0.2.0 is pushed, and attaches the zip to the release.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version>, e.g. 0.2.0}"
VERSION="${VERSION#v}"

UNIVERSAL=1 VERSION="$VERSION" BUILD="${BUILD:-1}" ./scripts/build-app.sh

ZIP="build/MageCloud.zip"
rm -f "$ZIP" "$ZIP.sha256"
# ditto keeps the code signature and extended attributes intact; plain zip does not.
ditto -c -k --keepParent "build/MageCloud.app" "$ZIP"
(cd build && shasum -a 256 MageCloud.zip > MageCloud.zip.sha256)

echo "Version: $VERSION"
echo "Architectures: $(lipo -archs "build/MageCloud.app/Contents/MacOS/MageCloud")"
echo "Packaged: $ZIP"
cat "$ZIP.sha256"
