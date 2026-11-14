#!/usr/bin/env bash
# 分段并发下载（Git Bash / Windows）。
#
# 为什么需要它：本机 HTTPS 全走代理，单连接被限到 ~600KB/s；Ghost Downloader 的
# 任务会在几分钟后自动 pause（`ghd start` 能续，但不适合无人值守），所以这里用
# 多段并发 + 段内续传把带宽打满，且任何一段断了只补那一段。
#
# 用法：bash tools/fetch_parallel.sh <url> <outfile> [parts]
# 输出：outfile 完整文件；中间段放 <outfile>.parts/

set -uo pipefail

url=${1:?usage: fetch_parallel.sh <url> <outfile> [parts]}
out=${2:?missing outfile}
parts=${3:-8}

tmp="$out.parts"
mkdir -p "$tmp"

size=$(curl -sSI --ssl-no-revoke -L -m 60 "$url" | tr -d '\r' \
  | awk 'tolower($1)=="content-length:"{v=$2} END{print v+0}')
if [ "${size:-0}" -le 0 ]; then
  echo "无法获取文件大小：$url" >&2
  exit 1
fi
echo "$(basename "$out"): $size bytes, $parts 段"

chunk=$(( (size + parts - 1) / parts ))

fetch_part() {
  local i=$1 s=$2 e=$3 f="$tmp/p$i"
  local expect=$(( e - s + 1 ))
  local tries=0
  while :; do
    local have=0
    [ -f "$f" ] && have=$(stat -c %s "$f" 2>/dev/null || echo 0)
    [ "$have" -ge "$expect" ] && return 0
    tries=$((tries + 1))
    [ "$tries" -gt 200 ] && { echo "p$i 放弃（$have/$expect）" >&2; return 1; }
    curl -sS --ssl-no-revoke --max-time 300 -r $(( s + have ))-"$e" "$url" >> "$f" 2>/dev/null
  done
}

pids=()
for ((i = 0; i < parts; i++)); do
  s=$(( i * chunk ))
  e=$(( s + chunk - 1 ))
  [ "$e" -ge "$size" ] && e=$(( size - 1 ))
  fetch_part "$i" "$s" "$e" &
  pids+=($!)
done

fail=0
for p in "${pids[@]}"; do wait "$p" || fail=1; done
if [ "$fail" -ne 0 ]; then
  echo "有分段未完成，文件保留在 $out.parts/，重跑本脚本即可续传" >&2
  exit 1
fi

: > "$out"
for ((i = 0; i < parts; i++)); do cat "$tmp/p$i" >> "$out"; done
got=$(stat -c %s "$out")
if [ "$got" -ne "$size" ]; then
  echo "大小不符：$got != $size" >&2
  exit 1
fi
rm -rf "$tmp"
echo "$(basename "$out") 完成: $got bytes"
