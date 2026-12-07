#!/bin/bash
set -euo pipefail

usage() {
    printf '用法: %s <sync|vfr|silent|rotated|multi-audio|offset> <输出.mov>\n' "${0##*/}"
}

if [[ ${1:-} == --help ]]; then usage; exit 0; fi
if [[ $# != 2 || $2 != *.mov ]]; then usage >&2; exit 2; fi
command -v ffmpeg >/dev/null || { echo '需要 ffmpeg' >&2; exit 2; }

output=$2
[[ $output == /* ]] || output="$PWD/$output"
if [[ -e $output || -L $output ]]; then
    printf '输出已存在: %s\n' "$output" >&2
    exit 1
fi
work=$(mktemp -d "$(dirname "$output")/.kakapos-fixture.XXXXXX")
trap 'rm -r "$work"' EXIT
video='testsrc2=size=320x240:rate=30:duration=4'
tone='sine=frequency=1000:sample_rate=48000:duration=4'
inputs=(-f lavfi -i "$video")
options=(-map 0:v:0 -an)
case $1 in
    sync)
        # 每秒第 0.5 秒同时出现白闪和 40 毫秒提示音。
        inputs=(-f lavfi -i "$video" -f lavfi -i 'aevalsrc=if(between(mod(t\,1)\,0.5\,0.54)\,0.6*sin(2*PI*1000*t)\,0):s=48000:d=4')
        options=(-map 0:v:0 -map 1:a:0 -vf "drawbox=color=white:t=fill:enable='between(mod(t,1),0.5,0.54)'" -c:a pcm_s16le)
        ;;
    vfr)
        options+=(-vf "select='not(mod(n,2))*lt(t,2)+gte(t,2)'" -fps_mode vfr)
        ;;
    silent|rotated) ;;
    multi-audio)
        inputs+=(-f lavfi -i "$tone" -f lavfi -i 'sine=frequency=440:sample_rate=48000:duration=4')
        options=(-map 0:v:0 -map 1:a:0 -map 2:a:0 -c:a pcm_s16le -metadata:s:a:0 language=eng -metadata:s:a:1 language=fra)
        ;;
    offset)
        inputs+=(-itsoffset 0.25 -f lavfi -i "$tone")
        options=(-map 0:v:0 -map 1:a:0 -c:a pcm_s16le)
        ;;
    *) usage >&2; exit 2 ;;
esac

ffmpeg -hide_banner -loglevel error -nostdin "${inputs[@]}" "${options[@]}" \
    -c:v libx264 -pix_fmt yuv420p "$work/encoded.mov"
result="$work/encoded.mov"
if [[ $1 == rotated ]]; then
    result="$work/rotated.mov"
    ffmpeg -hide_banner -loglevel error -nostdin -display_rotation:v:0 90 \
        -i "$work/encoded.mov" -map 0 -c copy "$result"
fi
# 在同一文件系统内发布完整产物，并保留已经存在的目标。
ln "$result" "$output"
