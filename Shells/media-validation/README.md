# Kakapos FFmpeg 媒体验收工具

用于在开发机生成短小的回归素材，检查 Kakapos 录制和导出结果。需要带 libx264 的 FFmpeg（含 ffprobe）；导出比较还需要 jq。以下命令从仓库根目录执行。

```bash
work=$(mktemp -d)
Shells/media-validation/make-fixture.sh sync "$work/sync.mov"
Shells/media-validation/probe-media.sh "$work/sync.mov"
Shells/media-validation/probe-media.sh "$work/sync.mov" --cadence
Shells/media-validation/check-export.sh "$work/sync.mov" /path/to/export.mov 0.10
```

| 素材 | 适用场景 |
|---|---|
| `sync` | 视频白闪与音频提示音对齐，可检查导出后的音画事件 |
| `vfr` | 前两秒约 15 fps、后两秒 30 fps，检查变帧率处理 |
| `silent` | 纯视频输入，检查无音轨时的导出 |
| `rotated` | H.264 视频附带 90° 显示矩阵，检查旋转元数据 |
| `multi-audio` | 两路频率不同的 PCM 音轨，检查保留及映射 |
| `offset` | 音轨晚于视频 250 ms，检查起始偏移 |

`probe-media.sh --cadence` 解码首条视频轨，统计显示时间戳和相邻帧间隔。长素材需要完整解码。

`check-export.sh` 用于检查预期保留轨道和显示属性的导出。它比较轨道数量、文件时长、视频尺寸、显示旋转、色彩字段、首条音视频轨的起始偏移及各音轨时间范围。输出 JSON，检查失败返回非零。时间字段缺失时对应检查为 `null`。它没有比较画面或提示音内容，也不会判定变帧率素材是否异常。
