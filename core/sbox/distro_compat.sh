#!/bin/sh
# 배포판 호환 시험(컨테이너 안에서 실행) — `sboxctl distro-facts --compat` 가 밀어 넣어 돌린다. plan dev-sandbox-pilot §29-121.
# 원칙: 배포판 패키지는 curl·xz·git 같은 선행 도구에만 쓰고, Node·Prisma·rustup·Playwright 는 공식 경로(Other Linux)로 받는다.
# 판정은 종료 코드가 아니라 **출력 내용**(PATTERN)으로 한다 — 파이프 때문에 종료 코드가 실패를 가린 적이 있다(2026-11-27, Arch 의 Prisma 5.22).
# 출력 형식: `CHECK <이름> PASS|FAIL <상세>` 한 줄씩 + 첫 줄들의 `FACT <키>=<값>`. PW=1 이면 Playwright(수백 MB 다운로드)도 한다.
export PATH=/opt/node/bin:/root/.cargo/bin:$PATH
. /etc/os-release
PW=${PW:-0}

check() { # check NAME PATTERN CMD... — 통과 = 종료 코드 0 이고 출력에 PATTERN(정규식)이 있음
  n=$1; pat=$2; shift 2
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -Eq "$pat"; then
    echo "CHECK $n PASS $(printf '%s' "$out" | grep -E "$pat" | head -1 | cut -c1-100)"
  else
    echo "CHECK $n FAIL rc=$rc $(printf '%s' "$out" | tail -2 | tr '\n' ' ' | cut -c1-200)"
  fi
}

echo "FACT os=$PRETTY_NAME"
case $ID in
  debian|ubuntu) check prereq 'Setting up|Reading|^$|.' sh -c 'export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq curl ca-certificates xz-utils git >/dev/null && echo ok' ;;
  arch) check prereq 'ok' sh -c 'pacman -Sy --noconfirm --needed curl xz git >/dev/null && echo ok' ;;
  gentoo) check prereq 'ok' sh -c 'command -v curl >/dev/null && command -v xz >/dev/null && echo ok' ;;
esac

for v in 20 22 24; do
  f=$(curl -s "https://nodejs.org/dist/latest-v$v.x/SHASUMS256.txt" | grep 'linux-x64.tar.xz$')
  name=${f##* }; sum=${f%% *}
  check "node$v" "^v$v\." sh -c "curl -sSfLo /tmp/$name https://nodejs.org/dist/latest-v$v.x/$name && echo '$sum  /tmp/$name' | sha256sum -c - >/dev/null && mkdir -p /opt/node$v && tar -xJf /tmp/$name -C /opt/node$v --strip-components=1 && /opt/node$v/bin/node -v"
done
ln -sfn /opt/node22 /opt/node

mkdir -p /root/pr && cd /root/pr || exit 1
cat > schema.prisma <<'S'
datasource db {
  provider = "sqlite"
  url      = "file:./d.db"
}
generator client {
  provider = "prisma-client-js"
}
model U {
  id Int @id @default(autoincrement())
  n  String
}
S
npm init -y >/dev/null 2>&1
check prisma522-install 'prisma@5.22.0|added|up to date' npm i prisma@5.22.0 @prisma/client@5.22.0
check prisma522-generate 'Generated Prisma Client' npx prisma generate
# schema engine(바이너리)을 실제로 실행해 CREATE TABLE 을 만들어 낸다 — libssl 감지가 틀리면 여기서 실패한다
check prisma522-schema-engine 'CREATE TABLE' npx prisma migrate diff --from-empty --to-schema-datamodel schema.prisma --script
echo "FACT prisma522-binaryTarget=$(npx prisma -v 2>&1 | grep -E 'binaryTarget|failed to detect' | head -1 | sed 's/^ *//' | cut -c1-100)"

mkdir -p /root/pr6 && cd /root/pr6 && cp /root/pr/schema.prisma . && npm init -y >/dev/null 2>&1
check prisma6-install 'added|up to date' npm i prisma@6 @prisma/client@6
check prisma6-generate 'Generated Prisma Client' npx prisma generate
check prisma6-schema-engine 'CREATE TABLE' npx prisma migrate diff --from-empty --to-schema-datamodel schema.prisma --script

check rustup 'rustc [0-9]' sh -c 'curl --proto =https --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal >/dev/null 2>&1; /root/.cargo/bin/rustc -V'

if [ "$PW" = 1 ]; then
  mkdir -p /root/pw && cd /root/pw || exit 1
  cat > t.js <<'J'
const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();console.log('CHROMIUM-OK',await b.version());await b.close()})()
.catch(e=>{console.log('LAUNCH-FAIL',String(e.message).split('\n').filter(l=>/error while loading|cannot open shared|missing|Host system/i.test(l)).slice(0,4).join(' | '));process.exit(1)})
J
  npm init -y >/dev/null 2>&1
  check playwright-install 'chromium|added|up to date|downloaded' sh -c 'npm i playwright@latest 2>&1 | tail -1 && npx playwright install chromium 2>&1 | tail -2'
  # 라이브러리를 넣기 전·후를 나눠 본다(배포판이 맡는 몫은 이 라이브러리뿐)
  check playwright-launch-before-libs 'CHROMIUM-OK' node t.js
  case $ID in
    debian|ubuntu) check playwright-libs 'ok' sh -c 'npx playwright install-deps chromium >/dev/null 2>&1 && echo ok' ;;
    arch) check playwright-libs 'ok' sh -c 'pacman -S --noconfirm --needed nss nspr atk at-spi2-core cups libdrm libxkbcommon libxcomposite libxdamage libxfixes libxrandr mesa pango cairo alsa-lib libx11 libxext libxcb dbus ttf-liberation >/dev/null 2>&1 && echo ok' ;;
    *) echo "CHECK playwright-libs SKIP 이 배포판의 라이브러리 목록 없음(pilot §27 의 Gentoo 바이너리 전용 구성 참조)" ;;
  esac
  check playwright-launch 'CHROMIUM-OK' node t.js
fi

# S3 울타리가 기대는 systemd 속성이 이 배포판의 systemd 에서 동작하는지: 네임스페이스 생성이 막혀야 한다(unshare 실패 = 통과)
out=$(systemd-run --wait --pipe -p RestrictNamespaces=yes unshare -U true 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then echo "CHECK fence-RestrictNamespaces PASS unshare 가 막힘(rc=$rc)"; else echo "CHECK fence-RestrictNamespaces FAIL 막히지 않음"; fi
echo ALL-DONE
