#!/bin/sh
# Installs the PersonaKit OpenCode plugin for every project on this machine, as the current user.
#
# Copies the plugin folder beside this script (`plugin/`, as `make opencode-stage` lays it out) to
# ${XDG_CACHE_HOME:-$HOME/.cache}/opencode/personakit/plugin, then lists that folder in the global OpenCode config with
# `opencode plugin -g --force`. PersonaKit.pkg installs this script at /usr/local/share/personakit/opencode/install.sh;
# `make opencode-install` stages a checkout the same way and runs it. No bun and no package install: OpenCode supplies
# the plugin's runtime imports.
#
# The listed spec must stay exactly what `pluginListed` (Integrations/OpenCode/src/tui/enforcement.ts) and
# `openCodeConfigListsPlugin` (Sources/Features/CLI/CLIEnforceCommand.swift) accept, and what OpenCode stores after it
# re-encodes the spec as a file URL: so the cache directory must be absolute, without `//`, `.` or `..` components, and
# use only characters a file URL keeps as is.
set -u

fail() {
  echo "install.sh: $1" >&2
  exit 1
}

[ "$(id -u)" -ne 0 ] || fail "run this as yourself, not as root: the plugin installs into your own OpenCode cache."
command -v opencode >/dev/null 2>&1 || fail "opencode is not on PATH. Install OpenCode, then run this again."

source_dir="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)/plugin" || fail "cannot locate this script's folder."
[ -f "$source_dir/package.json" ] || fail "the plugin files are missing from $source_dir."

if [ -n "${XDG_CACHE_HOME:-}" ]; then
  cache_home="$XDG_CACHE_HOME"
elif [ -n "${HOME:-}" ]; then
  cache_home="$HOME/.cache"
else
  fail "neither XDG_CACHE_HOME nor HOME is set."
fi
while case "$cache_home" in */) true ;; *) false ;; esac; do cache_home="${cache_home%/}"; done
case "$cache_home" in
  /*) ;;
  *) fail "the cache directory '$cache_home' is not an absolute path." ;;
esac
case "$cache_home" in
  *//* | */./* | */../* | */. | */..) fail "write the cache directory '$cache_home' without '//', '.' or '..'." ;;
  *[!A-Za-z0-9/._+-]*)
    fail "the cache directory '$cache_home' may hold only letters, digits and / . _ + -, so its file:// spec stays exact."
    ;;
esac

dest="$cache_home/opencode/personakit/plugin"
rm -rf "$dest" || exit 1
mkdir -p "$(dirname -- "$dest")" && cp -R "$source_dir" "$dest" || exit 1
for entry in server.ts tui.tsx; do
  [ -f "$dest/Integrations/OpenCode/src/$entry" ] && grep -q "\"./Integrations/OpenCode/src/$entry\"" "$dest/package.json" ||
    fail "entrypoint Integrations/OpenCode/src/$entry is missing from $dest."
done
opencode plugin -g --force "file://$dest" || exit 1
echo "Installed the PersonaKit OpenCode plugin to $dest. Restart OpenCode to load it."
