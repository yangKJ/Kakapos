#!/bin/bash
set -euo pipefail

if [[ ${1:-} == --help ]]; then
    printf '用法: %s <媒体文件> [--cadence]\n' "${0##*/}"
    exit 0
fi
if [[ $# -lt 1 || $# -gt 2 || ( $# == 2 && $2 != --cadence ) || ! -f $1 ]]; then
    printf '请提供本地媒体文件，可选 --cadence。\n' >&2
    exit 2
fi
command -v ffprobe >/dev/null || { echo '需要 ffprobe' >&2; exit 2; }
input=$1
[[ $input == /* ]] || input="$PWD/$input"

if [[ ${2:-} != --cadence ]]; then
    exec ffprobe -v error -show_format -show_streams -of json "$input"
fi

# 按解码后的显示时间检查节奏，避免把 B 帧的包顺序当成显示顺序。
ffprobe -v error -select_streams v:0 -show_frames \
    -show_entries frame=best_effort_timestamp_time -of csv=p=0 "$input" |
LC_ALL=C awk -F, '
    $1 ~ /^-?[0-9]+(\.[0-9]+)?$/ {
        now = $1 + 0
        if (count == 0) first = now
        else {
            delta = now - previous
            if (delta <= 0) non_increasing++
            else {
                if (minimum == 0 || delta < minimum) minimum = delta
                if (delta > maximum) maximum = delta
            }
        }
        previous = now
        count++
    }
    END {
        if (!count) { print "没有可用的视频帧时间戳" > "/dev/stderr"; exit 1 }
        printf "{\"frames\":%d,\"firstPTS\":%.6f,\"lastPTS\":%.6f,\"minPositiveInterval\":%s,\"maxPositiveInterval\":%s,\"nonIncreasing\":%d}\n",
            count, first, previous, minimum ? sprintf("%.6f", minimum) : "null",
            maximum ? sprintf("%.6f", maximum) : "null", non_increasing
    }'
