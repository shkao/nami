#!/usr/bin/env bash
#
# check_streams.sh — verify every Nami radio stream is reachable.
#
# Community FM streams change hosts, expire, or start enforcing new request
# headers without notice (the smartstream CDN began returning 403 to requests
# without an Origin header in 2026). Run this regularly to catch breakage
# before users do. Exits non-zero if any station fails.
#
# Usage:  scripts/check_streams.sh
#
# The station list mirrors Nami/Models/Station.swift. Keep them in sync: each
# entry is  "Name|streamURL"  and any URL on mtist.as.smartstream.ne.jp gets
# the Origin header that host now requires (see Station.streamHTTPHeaders).

set -u

STATIONS=(
  "FM Blue Shonan|https://mtist.as.smartstream.ne.jp/30019/livestream/playlist.m3u8"
  "Shonan Beach FM|https://shonanbeachfm.out.airtime.pro/shonanbeachfm_c"
  "Kamakura FM|https://mtist.as.smartstream.ne.jp/30037/livestream/playlist.m3u8"
  "Chofu FM|https://mtist.as.smartstream.ne.jp/30039/livestream/playlist.m3u8"
  "FM Salus|https://mtist.as.smartstream.ne.jp/30048/livestream/playlist.m3u8"
)

SMARTSTREAM_ORIGIN="https://listenradio.jp"
UA="AppleCoreMedia/1.0.0 (Macintosh; U; Intel Mac OS X 15_5)"
TIMEOUT=12

failures=0
printf '%-18s %-7s %s\n' "STATION" "STATUS" "DETAIL"
printf '%-18s %-7s %s\n' "-------" "------" "------"

# Probe one URL once. Prints "HTTP <code>"; returns non-zero on failure.
probe_once() {
  local url="$1"
  local body_file code healthy
  body_file="$(mktemp)"

  local curl_args=(-s -o "$body_file" -w '%{http_code}' --max-time "$TIMEOUT" -A "$UA")
  if [[ "$url" == *"mtist.as.smartstream.ne.jp"* ]]; then
    curl_args+=(-H "Origin: ${SMARTSTREAM_ORIGIN}")
  fi

  # HLS playlists are small: fetch in full and confirm it parses.
  # Icecast is an endless stream: grab a little and just confirm it opens.
  if [[ "$url" == *.m3u8 ]]; then
    code="$(curl "${curl_args[@]}" "$url" 2>/dev/null)"
    [[ "$code" == "200" ]] && grep -q "#EXTM3U" "$body_file"
  else
    code="$(curl "${curl_args[@]}" -r 0-2047 "$url" 2>/dev/null)"
    [[ "$code" == "200" || "$code" == "206" ]]
  fi
  healthy=$?

  rm -f "$body_file"
  echo "HTTP $code"
  return "$healthy"
}

for entry in "${STATIONS[@]}"; do
  name="${entry%%|*}"
  url="${entry#*|}"

  # One retry absorbs transient CDN blips before declaring a station down.
  status=OK
  if ! detail="$(probe_once "$url")"; then
    sleep 2
    if ! detail="$(probe_once "$url")"; then
      status=FAIL
      failures=$((failures + 1))
    fi
  fi
  printf '%-18s %-7s %s\n' "$name" "$status" "$detail"
done

echo
if [[ "$failures" -gt 0 ]]; then
  echo "$failures station(s) failed."
  exit 1
fi
echo "All streams healthy."
