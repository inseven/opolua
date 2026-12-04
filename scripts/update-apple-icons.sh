#!/bin/bash

# Copyright (c) 2026 Jason Morley
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.

# Update the iOS and macOS Qt icons with the contents of assets/icons/AppIcon.icon.
#
# This script needs to be run manually whenever the icon changes. It uses `xcrun actool` to compile the new .icon format
# file into a legacy .icns file, and modern .car file for the Qt build, and simply copies the .icon bundle into the iOS
# app source.

set -e
set -o pipefail
set -x
set -u

ROOT_DIRECTORY="$( cd "$( dirname "${BASH_SOURCE[0]}" )/.." &> /dev/null && pwd )"
QT_DIRECTORY="$ROOT_DIRECTORY/qt"
OUTPUT_DIRECTORY="$ROOT_DIRECTORY/icon-build"

ICON_PATH="$ROOT_DIRECTORY/assets/icons/Icon.icon"

TEMPORARY_DIRECTORY=`mktemp -d`
function cleanup {
    rm -rf "$TEMPORARY_DIRECTORY"
}
trap cleanup EXIT

# Copy the iOS icon.
rm -r "$ROOT_DIRECTORY/ios/OpoLua/Resources/Icon.icon"
cp -R "$ICON_PATH" "$ROOT_DIRECTORY/ios/OpoLua/Resources/Icon.icon"

# Create and copy the Qt icon.
xcrun actool "$ICON_PATH" \
    --compile "$TEMPORARY_DIRECTORY" \
    --app-icon Icon \
    --include-all-app-icons \
    --enable-on-demand-resources NO \
    --development-region en \
    --target-device mac \
    --platform macosx \
    --minimum-deployment-target 11.0 \
    --output-partial-info-plist /dev/null
cp "$TEMPORARY_DIRECTORY/Assets.car" "$QT_DIRECTORY"
cp "$TEMPORARY_DIRECTORY/Icon.icns" "$QT_DIRECTORY"
