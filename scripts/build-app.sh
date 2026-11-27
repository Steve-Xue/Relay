#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${CONFIGURATION:-release}"
swift build --build-system native -c "$configuration"
bin_dir="$(swift build --build-system native -c "$configuration" --show-bin-path)"
staging="$(mktemp -d "${TMPDIR:-/tmp}/relay-build.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/RelayWorkbench.app"
destination="$PWD/dist/RelayWorkbench.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/bin" "$app/Contents/Resources/Licenses"
chmod -R u+w "$app/Contents/Resources"
cp "$bin_dir/RelayWorkbench" "$app/Contents/MacOS/RelayWorkbench"
cp "$bin_dir/RelayDelegation" "$app/Contents/Resources/bin/RelayDelegation"
tmux_binary="${RELAY_TMUX:-$PWD/.tools/bin/tmux}"
if [[ ! -x "$tmux_binary" ]]; then
  tmux_binary="$(command -v tmux || true)"
fi
if [[ ! -x "$tmux_binary" ]]; then
  echo "tmux unavailable. Run scripts/bootstrap-backend.sh first." >&2
  exit 1
fi
cp "$tmux_binary" "$app/Contents/Resources/bin/tmux"
iconset="$staging/RelayIcon.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    pixels=$((size * scale))
    suffix=""
    if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
    sips -z "$pixels" "$pixels" Assets/RelayIcon.png --out "$iconset/icon_${size}x${size}$suffix.png" >/dev/null
  done
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/RelayIcon.icns"
cp LICENSE "$app/Contents/Resources/Licenses/Relay-LICENSE.txt"
cp docs/licenses/* "$app/Contents/Resources/Licenses/"
for resource in "$bin_dir"/*.bundle; do
  [[ -e "$resource" ]] && cp -R "$resource" "$app/Contents/Resources/"
done
export RELAY_BUILD_APP="$app"
python3 - <<'PY'
import os, plistlib
from pathlib import Path
contents = Path(os.environ['RELAY_BUILD_APP']) / 'Contents'
with (contents / 'Info.plist').open('wb') as f:
    plistlib.dump({'CFBundleExecutable':'RelayWorkbench', 'CFBundleIdentifier':'local.relay.workbench',
        'CFBundleName':'RelayWorkbench', 'CFBundleDisplayName':'Relay', 'CFBundleIconFile':'RelayIcon.icns', 'CFBundlePackageType':'APPL',
        'CFBundleShortVersionString':'0.0.2', 'CFBundleVersion':'2', 'LSMinimumSystemVersion':'14.0',
        'NSHighResolutionCapable':True}, f)
PY
# Finder may attach metadata when the built app is opened during local QA.
# Remove only Finder/resource-fork metadata from our generated app before signing.
xattr -dr com.apple.FinderInfo "$app" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$app" 2>/dev/null || true
if [[ "$configuration" == release ]]; then
  strip -S "$app/Contents/MacOS/RelayWorkbench" "$app/Contents/Resources/bin/RelayDelegation" "$app/Contents/Resources/bin/tmux"
fi
architecture="$(uname -m)"
for executable in "$app/Contents/MacOS/RelayWorkbench" "$app/Contents/Resources/bin/"*; do
  lipo -verify_arch "$architecture" "$executable"
done
codesign --force --sign - "$app/Contents/Resources/bin/tmux"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
mkdir -p "$PWD/dist"
# The ZIP is created before cloud-backed Documents folders can add Finder metadata.
ditto -c -k --keepParent --norsrc --noextattr "$app" "$PWD/dist/RelayWorkbench-0.0.2-macOS-$architecture.zip"
# Retire the old loose export: cloud file providers can mutate bundle metadata.
if [[ -e "$destination" ]]; then mv "$destination" "$staging/previous.app"; fi
if [[ -n "${RELAY_INSTALL_DIR:-}" ]]; then
  mkdir -p "$RELAY_INSTALL_DIR"
  installed="$RELAY_INSTALL_DIR/RelayWorkbench.app"
  if [[ -e "$installed" ]]; then mv "$installed" "$staging/previous-installed.app"; fi
  ditto --norsrc --noextattr "$app" "$installed"
  codesign --verify --deep --strict "$installed"
  "$installed/Contents/Resources/bin/tmux" -V
fi
echo "$PWD/dist/RelayWorkbench-0.0.2-macOS-$architecture.zip"
