#!/bin/bash
set -euo pipefail
dir=$(mktemp -d .build/check.XXXXXX)
trap 'rm -rf "$dir"' EXIT
.build/integration "$dir"
for name in silent stereo; do
    for ext in mkv mp4; do
        path="$dir/$name.$ext"
        ffprobe -v error -show_entries stream=codec_name,profile,pix_fmt,width,height,avg_frame_rate:format=duration,size -of compact "$path"
        ffprobe -v error -show_entries format=duration -of csv=p=0 "$path" | awk '{exit !($1>=2.98 && $1<=3.08)}'
        test "$(ffprobe -v error -select_streams v -show_entries stream=codec_name,pix_fmt -of csv=p=0 "$path")" = h264,yuv420p
        if [[ "$name" == stereo ]]; then
            frames=180
            test "$(ffprobe -v error -select_streams a -show_entries stream=codec_name -of csv=p=0 "$path")" = aac
        else
            frames=90
            test -z "$(ffprobe -v error -select_streams a -show_entries stream=codec_name -of csv=p=0 "$path")"
        fi
        test "$(ffprobe -v error -count_packets -select_streams v -show_entries stream=nb_read_packets -of csv=p=0 "$path")" = "$frames"
        ffmpeg -v error -xerror -i "$path" -map 0 -c copy -f streamhash - > "$path.hash"
        ffmpeg -v error -xerror -i "$path" -f null -
    done
    diff "$dir/$name.mkv.hash" "$dir/$name.mp4.hash"
done
