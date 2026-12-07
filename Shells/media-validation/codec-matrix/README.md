# Kakapos 编码回归素材矩阵

这些脚本生成测试素材，供 Kakapos 导入、导出和回归验证。每个脚本可单独复制到其他目录运行，需要 FFmpeg、FFprobe 及相应的 libx264 或 libx265 编码器。生成产物留在指定目录。

组合覆盖横屏和竖屏尺寸、23.976/25/29.97 fps、AVC/HEVC 8 位及 HEVC 10 位、MOV/MP4、2/4 秒，以及纯视频、单音轨、延迟音轨、双音轨四类输入。10 位预设用于像素格式兼容验证。双音轨分别使用 1 kHz 和 440 Hz，便于识别导出后的音轨顺序。

```bash
work=$(mktemp -d)
./avc/sd-film-avc-dual-mov-2s.sh "$work/fixture.mov"
../probe-media.sh "$work/fixture.mov"
```

脚本由 `python3 generate.py` 生成。修改组合后，在空目录生成并对照文件清单更新。每个脚本的 `--help` 会显示素材配置。已有输出不会被覆盖。
