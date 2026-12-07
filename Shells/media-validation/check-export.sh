#!/bin/bash
set -euo pipefail

usage() {
    printf '用法: %s <基准文件> <导出文件> [时间容差秒，默认 0.10]\n' "${0##*/}"
}
if [[ ${1:-} == --help ]]; then usage; exit 0; fi
if [[ $# -lt 2 || $# -gt 3 ]]; then usage >&2; exit 2; fi
command -v jq >/dev/null || { echo '需要 jq' >&2; exit 2; }
tolerance=${3:-0.10}
[[ $tolerance =~ ^[0-9]+([.][0-9]+)?$ ]] || { usage >&2; exit 2; }

tools_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
reference=$("$tools_dir/probe-media.sh" "$1")
exported=$("$tools_dir/probe-media.sh" "$2")
report=$(jq -n --argjson a "$reference" --argjson b "$exported" --argjson tol "$tolerance" '
    def number: try tonumber catch null;
    def measured($x; $y):
        if $x == null or $y == null then null else (($x - $y) | fabs) <= $tol end;
    def rotation: ([.side_data_list[]? | .rotation | select(. != null)][0] // 0) | ((. % 360) + 360) % 360;
    def streams($document; $kind): [$document.streams[] | select(.codec_type == $kind)];
    def timing($stream): [$stream.start_time, $stream.duration] | map(number);
    def skew($document):
        (streams($document; "video")[0].start_time | number) as $v |
        (streams($document; "audio")[0].start_time | number) as $a |
        if $a == null or $v == null then null else $a - $v end;
    streams($a; "video") as $av | streams($b; "video") as $bv |
    streams($a; "audio") as $aa | streams($b; "audio") as $ba |
    {
        videoTrackCount: (($av | length) == ($bv | length)),
        audioTrackCount: (($aa | length) == ($ba | length)),
        duration: measured(($a.format.duration | number); ($b.format.duration | number)),
        audioVideoStartOffset: measured(skew($a); skew($b)),
        videoDisplayMetadata: ([$av[] | {width, height, rotation: rotation, color_range, color_space, color_transfer, color_primaries}]
            == [$bv[] | {width, height, rotation: rotation, color_range, color_space, color_transfer, color_primaries}]),
        audioTrackTiming: [range(0; [($aa | length), ($ba | length)] | min) as $i |
            timing($aa[$i]) as $x | timing($ba[$i]) as $y |
            {start: measured($x[0]; $y[0]), duration: measured($x[1]; $y[1])}]
    }
')
printf '%s\n' "$report"
jq -e '[.. | booleans] | all' >/dev/null <<< "$report"
