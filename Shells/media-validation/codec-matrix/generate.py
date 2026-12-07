"""生成 Kakapos 编码回归素材脚本。"""
from itertools import product
from pathlib import Path

ROOT = Path(__file__).resolve().parent
TEMPLATE = r'''#!/bin/bash
set -euo pipefail

# Kakapos 导出回归素材。布局、编码和时钟参数均固定，便于跨次复测。
profile="__PROFILE__"
dimensions="__SIZE__"
rate="__RATE__"
duration="__DURATION__"
kind="__KIND__"
encoder="__ENCODER__"
pixel_format="__PIXEL__"
sample_rate="__SAMPLE__"
audio_offset="__OFFSET__"
container="__CONTAINER__"

usage() {
    printf '%s\n' "用法: ${0##*/} <输出.$container>" \
        "预设: $profile" "视频: $dimensions $rate fps，$encoder / $pixel_format" \
        "时长: $duration 秒，音频: $kind，采样率: $sample_rate，起始偏移: $audio_offset 秒"
}

if [[ ${1:-} == --help ]]; then usage; exit 0; fi
if [[ $# != 1 || $1 != *."$container" ]]; then usage >&2; exit 2; fi
for dependency in ffmpeg ffprobe; do
    command -v "$dependency" >/dev/null || { printf '缺少 %s\n' "$dependency" >&2; exit 2; }
done

output=$1
[[ $output == /* ]] || output="$PWD/$output"
if [[ -e $output || -L $output ]]; then
    printf '输出已存在: %s\n' "$output" >&2
    exit 1
fi
parent=$(dirname -- "$output")
work=$(mktemp -d "$parent/.kakapos-matrix.XXXXXX")
trap 'rm -r "$work"' EXIT

clip="$work/fixture.$container"
inputs=(-f lavfi -i "testsrc2=size=$dimensions:rate=$rate:duration=$duration")
mapping=(-map 0:v:0 -an)
expected_audio=0

case "$kind" in
    silent) ;;
    mono|delayed)
        # 固定频率与 PTS 偏移，便于识别音轨映射和起始时间变动。
        inputs+=(-itsoffset "$audio_offset" -f lavfi -i "sine=frequency=1000:sample_rate=$sample_rate:duration=$duration")
        mapping=(-map 0:v:0 -map 1:a:0 -c:a aac -ac 1)
        expected_audio=1
        ;;
    dual)
        inputs+=(-f lavfi -i "sine=frequency=1000:sample_rate=$sample_rate:duration=$duration")
        inputs+=(-f lavfi -i "sine=frequency=440:sample_rate=$sample_rate:duration=$duration")
        mapping=(-map 0:v:0 -map 1:a:0 -map 2:a:0 -c:a aac -ac 1)
        expected_audio=2
        ;;
esac

# HEVC 使用 hvc1 样本条目，便于作为 Apple 平台素材导入。
codec=(-c:v "$encoder" -preset ultrafast -pix_fmt "$pixel_format" -threads:v 2)
if [[ $encoder == libx265 ]]; then
    codec+=(-tag:v hvc1 -x265-params pools=1:frame-threads=1:log-level=error)
fi
ffmpeg -hide_banner -loglevel error -nostdin "${inputs[@]}" "${mapping[@]}" "${codec[@]}" \
    -metadata "comment=Kakapos fixture: $profile" "$clip"

# 校验生成结果的轨道和显示属性，只有完整产物才发布到目标位置。
video=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height,pix_fmt \
    -of csv=p=0 "$clip")
expected_video="${dimensions/x/,},$pixel_format"
if [[ $video != "$expected_video" ]]; then
    printf '视频属性不一致: 预期 %s，实际 %s\n' "$expected_video" "$video" >&2
    exit 1
fi
audio=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$clip")
audio_count=$(printf '%s\n' "$audio" | awk 'NF {count++} END {print count+0}')
if [[ $audio_count != "$expected_audio" ]]; then
    printf '音轨数不一致: 预期 %s，实际 %s\n' "$expected_audio" "$audio_count" >&2
    exit 1
fi
ln "$clip" "$output"
'''
sizes = {"sd": "320x240", "portrait": "360x640", "hd": "640x360"}
rates = {"film": "24000/1001", "pal": "25", "ntsc": "30000/1001"}
formats = {"avc": ("libx264", "yuv420p"), "hevc": ("libx265", "yuv420p"), "hevc10": ("libx265", "yuv420p10le")}
audio = {"silent": ("48000", "0"), "mono": ("44100", "0"), "delayed": ("48000", "0.25"), "dual": ("48000", "0")}
for size, fps, video, sound, container, duration in product(sizes, rates, formats, audio, ("mov", "mp4"), ("2", "4")):
    profile = f"{size}-{fps}-{video}-{sound}-{container}-{duration}s"
    encoder, pixel = formats[video]
    sample, offset = audio[sound]
    values = dict(PROFILE=profile, SIZE=sizes[size], RATE=rates[fps], ENCODER=encoder,
                  PIXEL=pixel, KIND=sound, SAMPLE=sample, OFFSET=offset,
                  CONTAINER=container, DURATION=duration)
    script = TEMPLATE
    for key, value in values.items():
        script = script.replace(f"__{key}__", value)
    path = ROOT / video / f"{profile}.sh"
    path.parent.mkdir(exist_ok=True)
    path.write_text(script, encoding="utf-8")
    path.chmod(0o755)
