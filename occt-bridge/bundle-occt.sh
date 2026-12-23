#!/bin/bash
# Bundles libocctbridge.dylib and its transitive OpenCascade/Homebrew dylib
# closure into an app bundle's Contents/Frameworks, rewrites absolute
# Homebrew paths to @rpath, and re-signs everything (innermost-first).
#
# usage: [SIGN_IDENTITY=<identity>] bundle-occt.sh <path-to-app-bundle>
#
# SIGN_IDENTITY defaults to "-" (ad-hoc, local dev). Set it to a Developer ID
# Application identity for notarizable builds; that path also applies the
# hardened runtime and a secure timestamp, which notarization requires on
# every Mach-O in the bundle.
set -euo pipefail

APP="$1"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
SIGN_FLAGS=()
if [ "$SIGN_IDENTITY" != "-" ]; then
    SIGN_FLAGS=(--options runtime --timestamp)
fi
BRIDGE_DIR="$(cd "$(dirname "$0")" && pwd)"
OCCT_LIB="${OCCT_PREFIX:-/opt/homebrew/opt/opencascade}/lib"
FRAMEWORKS="$APP/Contents/Frameworks"
mkdir -p "$FRAMEWORKS"

cp -f "$BRIDGE_DIR/libocctbridge.dylib" "$FRAMEWORKS/"

# Breadth-first closure over every non-system dependency. Each bundled dylib
# remembers the directory it was copied from, because Homebrew libraries name
# their siblings relative to themselves (brotli: @rpath/libbrotlicommon with
# LC_RPATH @loader_path/../lib). A dependency that cannot be found is fatal:
# skipping it ships an app whose extensions abort in dyld at launch (2.0.3).
ORIGINS="$(mktemp -d)"
trap 'rm -rf "$ORIGINS"' EXIT
echo "$BRIDGE_DIR" > "$ORIGINS/libocctbridge.dylib"

is_system_lib() {
    case "$1" in /usr/lib/*|/System/*) return 0 ;; *) return 1 ;; esac
}

# Prints the on-disk source of a dependency; non-zero when it cannot be found.
# usage: resolve_dep <dependency> <origin dir of the dependent> <dependent>
resolve_dep() {
    local dep="$1" origin="$2" lib="$3" rest rp
    case "$dep" in
        @loader_path/*)
            rest="${dep#@loader_path/}"
            [ -f "$origin/$rest" ] && { echo "$origin/$rest"; return 0; } ;;
        @rpath/*)
            rest="${dep#@rpath/}"
            while read -r rp; do
                rp="${rp/#@loader_path/$origin}"
                [ -f "$rp/$rest" ] && { echo "$rp/$rest"; return 0; }
            done < <(otool -l "$lib" | awk '/LC_RPATH/{f=1} f&&$1=="path"{print $2; f=0}')
            for rp in "$origin" "$OCCT_LIB"; do
                [ -f "$rp/$rest" ] && { echo "$rp/$rest"; return 0; }
            done ;;
        /*)
            [ -f "$dep" ] && { echo "$dep"; return 0; } ;;
    esac
    return 1
}

queue=("$FRAMEWORKS/libocctbridge.dylib")
while [ ${#queue[@]} -gt 0 ]; do
    lib="${queue[0]}"; queue=("${queue[@]:1}")
    libname="$(basename "$lib")"
    origin="$(cat "$ORIGINS/$libname")"
    while read -r dep; do
        name="$(basename "$dep")"
        if is_system_lib "$dep" || [ "$name" = "$libname" ]; then
            continue   # system library, or the dylib's own id
        fi
        if [ ! -f "$FRAMEWORKS/$name" ]; then
            if ! src="$(resolve_dep "$dep" "$origin" "$lib")"; then
                echo "error: $libname needs $dep, which was not found" >&2
                exit 1
            fi
            cp -f "$src" "$FRAMEWORKS/$name"
            chmod u+w "$FRAMEWORKS/$name"
            (cd "$(dirname "$src")" && pwd -P) > "$ORIGINS/$name"
            queue+=("$FRAMEWORKS/$name")
        fi
        if [ "$dep" != "@rpath/$name" ]; then
            install_name_tool -change "$dep" "@rpath/$name" "$lib" 2>/dev/null
        fi
    done < <(otool -L "$lib" | tail -n +2 | awk '{print $1}')
done

# Prove the closure: every dependency of every bundled dylib is a system
# library or a file in Frameworks reached through @rpath.
unresolved=0
for lib in "$FRAMEWORKS"/*.dylib; do
    while read -r dep; do
        is_system_lib "$dep" && continue
        [ "$(basename "$dep")" = "$(basename "$lib")" ] && continue   # own id
        case "$dep" in
            @rpath/*) [ -f "$FRAMEWORKS/${dep#@rpath/}" ] && continue ;;
        esac
        echo "error: $(basename "$lib") depends on $dep, which is not in the bundle" >&2
        unresolved=1
    done < <(otool -L "$lib" | tail -n +2 | awk '{print $1}')
done
[ "$unresolved" -eq 0 ] || exit 1

# Normalize ids and re-sign every bundled dylib
for lib in "$FRAMEWORKS"/*.dylib; do
    install_name_tool -id "@rpath/$(basename "$lib")" "$lib" 2>/dev/null
    codesign --force --sign "$SIGN_IDENTITY" "${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"}" "$lib"
done

# Bundle the registration script so installers (e.g. the Homebrew cask
# postflight) can invoke it from inside the app
cp -f "$BRIDGE_DIR/../scripts/register-quicklook.sh" "$APP/Contents/Resources/"

# Re-sign inner-out: nested frameworks, then extensions, then the app. QL
# extensions must keep their app-sandbox entitlement or pluginkit refuses to
# launch them.
for framework in "$APP"/Contents/Frameworks/*.framework; do
    [ -d "$framework" ] || continue
    codesign --force --sign "$SIGN_IDENTITY" "${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"}" "$framework"
done
for appex in "$APP"/Contents/PlugIns/*.appex; do
    codesign --force --sign "$SIGN_IDENTITY" "${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"}" --preserve-metadata=entitlements "$appex"
done
codesign --force --sign "$SIGN_IDENTITY" "${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"}" --preserve-metadata=entitlements "$APP"

echo "bundled $(ls "$FRAMEWORKS" | wc -l | tr -d ' ') dylibs into $FRAMEWORKS"
