#!/bin/bash
# All test inputs are generated in the scratch directory. HEVC encoding
# requires a logged-in Mac session. Only audio/images need ffmpeg.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() { echo "Usage: Tests/run.sh [localization|catalog|wallpaper|integration|audio|images]"; }
if (( $# > 1 )); then usage >&2; exit 2; fi
case "${1-all}" in
    all) suites=(localization catalog wallpaper integration audio images) ;;
    localization|catalog|wallpaper|integration|audio|images) suites=("$1") ;;
    -h|--help) usage; exit ;;
    *) usage >&2; exit 2 ;;
esac

scratch="$(mktemp -d /private/tmp/Drift-tests.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/{Localization,DesktopPlan,Library,Engine,AerialCatalog,WallpaperSwitch,VideoImport,PreviewAudio,DesktopImageStore}.swift \
    DesktopHelper/PhotoSurface.swift Tests/*.swift -o "$scratch/test"
cp -R Resources/*.lproj "$scratch/"

make_audio() {
    local dir="$1" variant delay codec
    ffmpeg -v error -f lavfi -i color=c=blue:s=320x180:r=24:d=2 -an -c:v libx264 -pix_fmt yuv420p "$dir/silent.mov"
    for variant in aac pcm delayed; do
        delay=0
        codec=aac
        if [[ "$variant" == delayed ]]; then delay=0.5; fi
        if [[ "$variant" == pcm ]]; then codec=pcm_s16le; fi
        ffmpeg -v error -i "$dir/silent.mov" -itsoffset "$delay" -f lavfi \
            -i sine=frequency=440:sample_rate=48000:duration=1.25 \
            -map 0:v:0 -map 1:a:0 -c:v copy -c:a "$codec" "$dir/$variant.mov"
    done
}

make_images() {
    local dir="$1"
    ffmpeg -v error -f lavfi -i color=red:s=3840x2160:r=4:d=0.25 \
        -f lavfi -i color=lime:s=3840x2160:r=4:d=0.25 \
        -f lavfi -i color=blue:s=3840x2160:r=4:d=0.25 \
        -filter_complex '[0:v][1:v][2:v]concat=n=3:v=1:a=0[out]' \
        -map '[out]' -r 4 -pix_fmt yuv420p -c:v libx264 -preset fast -an "$dir/three.mov"
    ffmpeg -v error -display_rotation 90 -i "$dir/three.mov" -c copy "$dir/portrait.mov"
    ffmpeg -v error -f lavfi -i testsrc2=s=480x320:r=1:d=1 -frames:v 1 "$dir/Pattern.PNG"
    if command -v cwebp >/dev/null; then
        cwebp -quiet "$dir/Pattern.PNG" -o "$dir/Pattern.webp"
    fi
}

for suite in "${suites[@]}"; do
    echo "== $suite =="
    dir="$scratch/$suite"
    mkdir "$dir"
    case "$suite" in
        audio) make_audio "$dir" ;;
        images) make_images "$dir" ;;
    esac
    "$scratch/test" "$suite"
done
