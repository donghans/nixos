#!/usr/bin/env bash
# rec — 마이크 녹음 시작/중단 (PipeWire pw-record 래퍼)
#   rec start [이름]   녹음 시작(백그라운드, 터미널을 닫아도 계속, 녹음 중 절전·유휴 잠금 방지)
#   rec stop           녹음 중단(파일을 정상 마감)
#   rec status         녹음 중인지·경과 시간·파일 크기
#   rec test           5초 시험 녹음 후 소리가 들어왔는지(최대 음량) 확인, 파일은 지움
#   rec list           저장된 녹음 목록
# 환경변수: REC_DIR(저장 폴더, 기본 ~/Recordings) REC_RATE(기본 16000) REC_CHANNELS(기본 1) REC_TARGET(입력 장치 이름, 기본 시스템 기본값)
set -euo pipefail

DIR="${REC_DIR:-$HOME/Recordings}"
RATE="${REC_RATE:-16000}"
CH="${REC_CHANNELS:-1}"
STATE="${XDG_RUNTIME_DIR:-/tmp}/rec-current"   # 한 줄: 유닛명<TAB>파일경로<TAB>시작 epoch

die() { echo "rec: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 이(가) 없습니다"; }
need pw-record; need systemd-run; need systemd-inhibit
PW="$(command -v pw-record)"   # 유닛 안에서도 같은 pw-record 를 쓰도록 절대 경로로
INHIBIT="$(command -v systemd-inhibit)"

target_args() { [ -n "${REC_TARGET:-}" ] && printf '%s\n' --target "$REC_TARGET" || true; }

is_running() {
  [ -f "$STATE" ] || return 1
  local unit; unit="$(cut -f1 "$STATE")"
  systemctl --user is-active --quiet "$unit"
}

human() { numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "$1 B"; }
elapsed() { local s=$1; printf '%d:%02d:%02d' $((s/3600)) $((s%3600/60)) $((s%60)); }

cmd_start() {
  if is_running; then cmd_status; die "이미 녹음 중입니다 (먼저 rec stop)"; fi
  rm -f "$STATE"
  mkdir -p "$DIR"
  local name="${1:-}" ts file unit
  ts="$(date +%Y%m%d-%H%M%S)"
  [ -n "$name" ] && name="-${name//[^A-Za-z0-9가-힣_-]/_}"
  file="$DIR/rec-${ts}${name}.wav"
  unit="rec-${ts}"
  local -a targ=(); mapfile -t targ < <(target_args)
  systemd-run --user --quiet --collect --unit="$unit" \
    "$INHIBIT" --what=sleep:idle --who=rec --why="녹음 중" --mode=block \
    "$PW" --rate "$RATE" --channels "$CH" --media-category Capture "${targ[@]}" "$file"
  printf '%s\t%s\t%s\n' "$unit" "$file" "$(date +%s)" > "$STATE"
  sleep 1
  if ! is_running; then
    rm -f "$STATE"
    journalctl --user -u "$unit" --no-pager -n 15 >&2 || true
    die "녹음이 시작되지 않았습니다"
  fi
  echo "녹음 시작: $file  (${RATE}Hz, ${CH}ch)"
  echo "중단: rec stop   상태: rec status"
}

cmd_status() {
  if ! is_running; then
    echo "녹음 중 아님"
    return 0
  fi
  local unit file start now size
  IFS=$'\t' read -r unit file start < "$STATE"
  now="$(date +%s)"; size="$(stat -c %s "$file" 2>/dev/null || echo 0)"
  echo "녹음 중: $(elapsed $((now-start)))  $(human "$size")  $file"
}

cmd_stop() {
  if ! is_running; then
    rm -f "$STATE"; echo "녹음 중 아님"; return 0
  fi
  local unit file start now size
  IFS=$'\t' read -r unit file start < "$STATE"
  systemctl --user stop "$unit"   # SIGTERM → pw-record 가 WAV 헤더를 마감
  rm -f "$STATE"
  now="$(date +%s)"; size="$(stat -c %s "$file" 2>/dev/null || echo 0)"
  echo "녹음 중단: $(elapsed $((now-start)))  $(human "$size")"
  echo "$file"
}

cmd_test() {
  if is_running; then die "녹음 중에는 시험할 수 없습니다"; fi
  local f; f="$(mktemp --suffix=.wav)"
  local -a targ=(); mapfile -t targ < <(target_args)
  echo "5초 동안 말씀해 보세요…"
  timeout -s TERM 5 "$PW" --rate "$RATE" --channels "$CH" --media-category Capture "${targ[@]}" "$f" 2>/dev/null || true
  if command -v python3 >/dev/null; then
    python3 -I - "$f" <<'PY'
import sys, wave, array
try:
    w = wave.open(sys.argv[1], "rb")
    raw = w.readframes(w.getnframes())
except Exception as e:
    print("시험 파일을 읽지 못했습니다:", e); sys.exit(1)
a = array.array("h"); a.frombytes(raw[: len(raw)//2*2])
if not a:
    print("소리 데이터가 없습니다 — 마이크가 입력으로 잡혔는지 확인하세요"); sys.exit(1)
peak = max(max(a), -min(a)) / 32768
print(f"길이 {len(a)/w.getframerate()/w.getnchannels():.1f}초, 최대 음량 {peak*100:.0f}%")
if peak < 0.02:   print("→ 거의 무음입니다. 마이크 음소거·장치 선택을 확인하세요")
elif peak > 0.95: print("→ 너무 커서 소리가 찌그러질 수 있습니다. 입력 볼륨을 낮추세요")
else:             print("→ 정상입니다")
PY
  else
    echo "python3 없음 — 파일 크기만 확인: $(stat -c %s "$f") B"
  fi
  rm -f "$f"
}

cmd_list() {
  [ -d "$DIR" ] || { echo "(없음) $DIR"; return 0; }
  ls -lh --time-style=long-iso "$DIR"/*.wav 2>/dev/null | awk '{print $5, $6, $7, $8}' || echo "(없음)"
}

case "${1:-}" in
  start)  shift; cmd_start "${1:-}" ;;
  stop)   cmd_stop ;;
  status) cmd_status ;;
  test)   cmd_test ;;
  list)   cmd_list ;;
  *) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
