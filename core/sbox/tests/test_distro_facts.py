#!/usr/bin/env python3
"""sbox 배포판 사실표 시험(plan dev-sandbox-pilot §29-121): 표가 **조용히 틀리지 않게** 지킨다 — 조회일·「조회 시점 값」 표기가 항상 붙고, 실패(FAIL)가 통과로 보이지 않으며,
없는 사실은 「?」로 보이고(빈칸·다른 칸 값으로 새지 않음), 날짜 고정 URL 이 날짜·코드네임을 맞게 담고, 호환 시험 스크립트의 모든 판정이 출력 패턴을 요구한다(종료 코드만 믿는 판정 금지 —
2026-11-27 파이프가 종료 코드를 가려 Arch 의 Prisma 5.22 실패가 통과로 보인 사고).
LLM·네트워크·incus 없이 고정 입력으로만 돈다.
실행: python3 -I core/sbox/tests/test_distro_facts.py  (mods/_tools/run-tests.sh 의 sbox-distro-facts)"""
import datetime, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import distro_facts as df  # noqa: E402

n = {"ok": 0, "bad": 0}


def check(name, cond, extra=""):
    n["ok" if cond else "bad"] += 1
    if not cond:
        print("  FAIL", name, str(extra)[:300])


PROBE_OUT = """ID=debian
CODENAME=trixie
OS=Debian GNU/Linux 13 (trixie)
SYSTEMD=257 (257.13-1~deb13u1)
GLIBC=2.41
OPENSSL=3.5.7
PKGS=182
CC=no
GIT=no
CURL=yes
이상한 줄 = 무시
lower=case
"""
f = df.parse_kv(PROBE_OUT)
check("parse_kv: 값 안의 괄호·공백·슬래시를 보존", f["OS"] == "Debian GNU/Linux 13 (trixie)" and f["SYSTEMD"] == "257 (257.13-1~deb13u1)", f)
check("parse_kv: 소문자 키·키가 아닌 줄은 무시", "lower" not in f and len(f) == 10, f)

COMPAT = """FACT os=Arch Linux
FACT prisma522-binaryTarget=prisma:warn failed to detect the libssl
CHECK prereq PASS ok
CHECK node22 PASS v22.23.5
CHECK prisma522-schema-engine FAIL rc=1 Error in Schema engine. Reason:
CHECK playwright-libs SKIP 이 배포판의 라이브러리 목록 없음
CHECK weird MAYBE nope
[   11.5] 콘솔 잡음 CHECK 가 줄 중간에 있음
ALL-DONE
"""
ck, cf = df.parse_checks(COMPAT)
check("parse_checks: PASS·FAIL·SKIP 을 구분", ck["node22"][0] == "PASS" and ck["prisma522-schema-engine"][0] == "FAIL" and ck["playwright-libs"][0] == "SKIP", ck)
check("parse_checks: FAIL 의 상세(실패 이유)를 보존", "Schema engine" in ck["prisma522-schema-engine"][1], ck)
check("parse_checks: 알 수 없는 상태·줄 중간의 CHECK 는 버림", "weird" not in ck and len(ck) == 4, ck)
check("parse_checks: FACT 줄", cf.get("prisma522-binaryTarget", "").startswith("prisma:warn"), cf)

d = datetime.date(2026, 11, 1)
u = df.snapshot_url("debian", "trixie", d)
check("snapshot_url: debian 은 날짜·코드네임", "20261101T000000Z" in u and u.endswith("/dists/trixie/Release"), u)
check("snapshot_url: ubuntu 는 InRelease", df.snapshot_url("ubuntu", "noble", d).endswith("/dists/noble/InRelease"))
check("snapshot_url: arch 는 연/월/일 경로", "/repos/2026/11/01/core/" in df.snapshot_url("arch", "", d))
check("snapshot_url: gentoo 처럼 서비스가 없으면 None", df.snapshot_url("gentoo", "", d) is None)
check("flavor_of: os-release ID → 계열", df.flavor_of("arch") == "arch" and df.flavor_of("gentoo") == "gentoo")

cols = [
    {"alias": "debian/13", "image": {"serial": "20261118_05:24"}, "facts": f, "snapshot": ("snapshot.debian.org", "200"), "checks": {"node22": ("PASS", "v22")}},
    {"alias": "archlinux", "image": {}, "facts": {"OS": "Arch Linux"}, "snapshot": None, "checks": {"node22": ("PASS", "v22"), "prisma522-schema-engine": ("FAIL", "rc=1")}},
]
t = df.render_table(cols, "2026-11-27", "host1", "7.0.0", ["메모"])
check("표: 조회일·호스트·「조회 시점 값」 고지가 맨 위", t.splitlines()[0].startswith("조회일(UTC): 2026-11-27") and "조회 시점 값" in t.splitlines()[0], t.splitlines()[0])
row = {l.split("|")[1].strip(): [c.strip() for c in l.split("|")[2:-1]] for l in t.splitlines() if l.startswith("| ") and not l.startswith("| 항목")}
check("표: systemd 가 칸별로 맞게(없는 칸은 ?)", row["systemd"] == ["257 (257.13-1~deb13u1)", "?"], row.get("systemd"))
check("표: 이미지 빌드일 없으면 ?", row["이미지 빌드일(serial)"] == ["20261118_05:24", "?"], row.get("이미지 빌드일(serial)"))
check("표: 날짜 고정 응답과 「서비스 없음」", row["날짜 고정 서비스 응답"][0] == "snapshot.debian.org 200" and row["날짜 고정 서비스 응답"][1] == "확인된 서비스 없음", row.get("날짜 고정 서비스 응답"))
check("표: FAIL 이 PASS 로 보이지 않고, 없는 시험은 -", row["시험 prisma522-schema-engine"] == ["-", "FAIL"], row.get("시험 prisma522-schema-engine"))
check("표: 덧붙임 메모가 끝에", t.rstrip().endswith("메모"))

# 호환 시험 스크립트: 모든 check 호출이 따옴표 친 출력 패턴을 두 번째 인자로 요구해야 한다(종료 코드만 믿는 판정 금지)
src = open(os.path.join(os.path.dirname(HERE), "distro_compat.sh"), encoding="utf-8").read()
calls = re.findall(r"(?:^|[;&|]\s*|\)\s+)check\s+(\S+)\s+(\S*)", src, re.M)
calls = [c for c in calls if c[0] not in ("NAME",)]
check("호환 스크립트: check 호출이 여러 개 있다", len(calls) >= 12, len(calls))
bad = [c for c in calls if not (c[1].startswith("'") or c[1].startswith('"'))]
check("호환 스크립트: 모든 check 가 따옴표 친 패턴 인자를 가진다", not bad, bad)
check("호환 스크립트: 판정이 출력 패턴 검사(grep -Eq)를 쓴다", 'grep -Eq "$pat"' in src)

print(f"sbox-distro-facts {n['ok']} 통과 / {n['bad']} 실패")
sys.exit(1 if n["bad"] else 0)
