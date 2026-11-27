#!/usr/bin/env python3
"""배포판 바탕 사실표 — 일회용 컨테이너에서 systemd·glibc·OpenSSL·패키지 수와 이미지 빌드일, 날짜 고정(snapshot) 서비스 응답을 **조회 시점 기준으로** 뽑는다.
plan dev-sandbox-pilot §29-121, note sbox-layer-vuln-review §14(보안 지도 칸). 롤링 배포판(Arch·Gentoo)은 매주 바뀌므로 표에는 반드시 조회일·이미지 빌드일이 붙는다.

  sboxctl distro-facts [--targets debian/13,ubuntu/24.04,archlinux,gentoo/systemd] [--compat] [--playwright] [--json] [--dry-run]
    --dry-run      이미지가 있는지·크기·캐시 여부만 보여 주고 아무것도 만들지 않는다(내려받기 전에 먼저 보는 용도)
    --compat       도구 층 호환 시험(distro_compat.sh: Node tarball·Prisma·rustup·울타리 속성)도 돌린다 — 수백 MB 를 내려받는다
    --playwright   --compat 에 Playwright 브라우저(+수백 MB)까지
임시 컨테이너 이름은 zz-df-<번호> 이고, 이 도구가 만든 것만 끝에 지운다(이미 있는 이름이면 거부). 핫스팟(redsocks-hotspot 활성)이면 내려받기 경고를 낸다."""
import argparse, datetime, json, os, subprocess, sys, time, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
PRESET = ["debian/13", "ubuntu/24.04", "ubuntu/26.04", "archlinux", "gentoo/systemd"]
PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
# 날짜 고정 서비스: 배포판 계열 → (이름, URL 템플릿). 응답(HTTP 200)만 확인하고 실제 설치는 하지 않는다.
SNAPSHOT = {
    "debian": ("snapshot.debian.org", "https://snapshot.debian.org/archive/debian/{ymd}T000000Z/dists/{codename}/Release"),
    "ubuntu": ("snapshot.ubuntu.com", "https://snapshot.ubuntu.com/ubuntu/{ymd}T000000Z/dists/{codename}/InRelease"),
    "arch": ("archive.archlinux.org(ALA)", "https://archive.archlinux.org/repos/{y}/{m}/{d}/core/os/x86_64/core.db"),
}
PROBE = r'''. /etc/os-release
echo "ID=$ID"
echo "CODENAME=${VERSION_CODENAME:-}"
echo "OS=$PRETTY_NAME"
echo "SYSTEMD=$(systemctl --version 2>/dev/null | head -1 | cut -d' ' -f2-)"
echo "GLIBC=$(ldd --version 2>&1 | head -1 | awk '{print $NF}')"
o=$(openssl version 2>/dev/null | awk '{print $2}'); [ -n "$o" ] || o="(CLI 없음) $(ls /usr/lib*/libssl.so.* /lib*/libssl.so.* 2>/dev/null | head -1)"
echo "OPENSSL=$o"
if command -v dpkg-query >/dev/null 2>&1; then p=$(dpkg-query -f '.\n' -W | wc -l)
elif command -v pacman >/dev/null 2>&1; then p=$(pacman -Q | wc -l)
else p=$(ls -d /var/db/pkg/*/* 2>/dev/null | wc -l); fi
echo "PKGS=$p"
echo "CC=$(command -v cc >/dev/null 2>&1 && echo yes || echo no)"
echo "GIT=$(command -v git >/dev/null 2>&1 && echo yes || echo no)"
echo "CURL=$(command -v curl >/dev/null 2>&1 && echo yes || echo no)"
'''


def parse_kv(text):
    """KEY=VALUE 줄들 → dict(첫 `=` 에서만 나눔, 그 밖의 줄은 무시)."""
    out = {}
    for line in text.splitlines():
        if "=" in line and line.split("=", 1)[0].isidentifier() and line.split("=", 1)[0].isupper():
            k, v = line.split("=", 1)
            out[k] = v.strip()
    return out


def parse_checks(text):
    """distro_compat.sh 출력 → ({이름: (PASS|FAIL|SKIP, 상세)}, {FACT 키: 값}). 줄 앞뒤에 다른 출력이 섞여도 `CHECK `·`FACT ` 로 시작한 줄만 쓴다."""
    checks, facts = {}, {}
    for line in text.splitlines():
        if line.startswith("CHECK "):
            parts = line.split(" ", 3)
            if len(parts) >= 3 and parts[2] in ("PASS", "FAIL", "SKIP"):
                checks[parts[1]] = (parts[2], parts[3] if len(parts) > 3 else "")
        elif line.startswith("FACT ") and "=" in line:
            k, v = line[5:].split("=", 1)
            facts[k] = v
    return checks, facts


def snapshot_url(flavor, codename, day):
    """flavor(debian|ubuntu|arch) 의 날짜 고정 URL(없으면 None). day 는 datetime.date."""
    if flavor not in SNAPSHOT:
        return None
    return SNAPSHOT[flavor][1].format(ymd=day.strftime("%Y%m%d"), y=day.strftime("%Y"), m=day.strftime("%m"), d=day.strftime("%d"), codename=codename)


def flavor_of(os_id):
    return {"debian": "debian", "ubuntu": "ubuntu", "arch": "arch"}.get(os_id, os_id)


def render_table(columns, today, host, incus_ver, notes=()):
    """columns: [{alias, image:{serial,size}, facts, snapshot:(이름,상태)|None, checks:{}}] → 마크다운(조회일·호스트가 맨 위)."""
    L = [f"조회일(UTC): {today} · 호스트 {host} · incus {incus_ver} — **조회 시점 값이다**(롤링 배포판은 이미지가 바뀔 때마다 달라진다)", ""]
    head = ["항목"] + [c["alias"] for c in columns]
    L.append("| " + " | ".join(head) + " |")
    L.append("|" + "---|" * len(head))
    def row(name, fn):
        L.append("| " + name + " | " + " | ".join(str(fn(c)) for c in columns) + " |")
    row("이미지 빌드일(serial)", lambda c: c["image"].get("serial", "?"))
    row("OS", lambda c: c["facts"].get("OS", "?"))
    row("systemd", lambda c: c["facts"].get("SYSTEMD", "?"))
    row("glibc", lambda c: c["facts"].get("GLIBC", "?"))
    row("OpenSSL", lambda c: c["facts"].get("OPENSSL", "?"))
    row("설치 패키지 수", lambda c: c["facts"].get("PKGS", "?"))
    row("cc·git·curl 기본 포함", lambda c: "/".join(c["facts"].get(k, "?") for k in ("CC", "GIT", "CURL")))
    row("날짜 고정 서비스 응답", lambda c: (f"{c['snapshot'][0]} {c['snapshot'][1]}" if c.get("snapshot") else "확인된 서비스 없음"))
    names = []
    for c in columns:
        for n in c.get("checks", {}):
            if n not in names:
                names.append(n)
    for n in names:
        row("시험 " + n, lambda c, n=n: c.get("checks", {}).get(n, ("-", ""))[0])
    for n in notes:
        L.append("")
        L.append(n)
    return "\n".join(L) + "\n"


def sh(cmd, check=False, timeout=None):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, check=check)


def image_info(alias):
    r = sh(["incus", "image", "list", "images:", alias, "type=container", "architecture=x86_64", "--format", "json"])
    try:
        items = json.loads(r.stdout)
    except ValueError:
        return {}
    if not items:
        return {}
    it = sorted(items, key=lambda i: i.get("properties", {}).get("serial", ""))[-1]
    p = it.get("properties", {})
    return {"serial": p.get("serial", "?"), "size_mib": round(it.get("size", 0) / 1048576, 1), "fingerprint": it.get("fingerprint", "")[:12], "description": p.get("description", "")}


def http_ok(url, timeout=20):
    try:
        req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "sboxctl-distro-facts"})
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return str(r.status)
    except Exception as e:  # 응답 코드·예외 이름만 — 값이 아닌 상태를 알리는 용도
        return str(getattr(e, "code", type(e).__name__))


def main(argv=None):
    ap = argparse.ArgumentParser(description="배포판 바탕 사실표(조회 시점 기준)")
    ap.add_argument("--targets", default=",".join(PRESET))
    ap.add_argument("--compat", action="store_true")
    ap.add_argument("--playwright", action="store_true")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args(argv)
    targets = [t.strip() for t in a.targets.split(",") if t.strip()]
    today = datetime.datetime.now(datetime.timezone.utc).date()
    if sh(["systemctl", "is-active", "redsocks-hotspot"]).stdout.strip() == "active":
        print("경고: redsocks-hotspot 활성 — 핫스팟일 수 있다. 이미지·패키지 내려받기가 통신사 제한을 받으니 --dry-run 으로 크기를 먼저 보라.", file=sys.stderr)
    if a.dry_run:
        cached = sh(["incus", "image", "list", "--format", "csv", "-c", "f"]).stdout.split()
        for t in targets:
            i = image_info(t)
            print(f"{t}: serial={i.get('serial','없음')} 크기={i.get('size_mib','?')}MiB 캐시={'예' if i.get('fingerprint','x')[:12] in [c[:12] for c in cached] else '아니오(내려받음)'}")
        print("--compat 는 배포판마다 Node 3개·Prisma·rustup 으로 약 400MB, --playwright 는 +약 300MB 를 더 받는다.")
        return 0
    created, columns = [], []
    try:
        for n, t in enumerate(targets):
            name = f"zz-df-{n}"
            if sh(["incus", "info", name]).returncode == 0:
                print(f"{name} 이 이미 있다 — 거부(내가 만든 것이 아님)", file=sys.stderr)
                return 2
            r = sh(["incus", "launch", f"images:{t}", name, "-c", "limits.memory=3GiB"])
            if r.returncode != 0:
                print(f"{t}: 생성 실패 {r.stderr.strip()[-200:]}", file=sys.stderr)
                columns.append({"alias": t, "image": image_info(t), "facts": {}, "snapshot": None, "checks": {}})
                continue
            created.append(name)
            for _ in range(60):
                if sh(["incus", "exec", name, "--env", f"PATH={PATH}", "--", "true"]).returncode == 0:
                    break
                time.sleep(2)
            facts = parse_kv(sh(["incus", "exec", name, "--env", f"PATH={PATH}", "--", "sh", "-c", PROBE]).stdout)
            snap = None
            fl = flavor_of(facts.get("ID", ""))
            url = snapshot_url(fl, facts.get("CODENAME", ""), today - datetime.timedelta(days=30))
            if url:
                snap = (SNAPSHOT[fl][0], http_ok(url))
            checks = {}
            if a.compat:
                sh(["incus", "file", "push", os.path.join(HERE, "distro_compat.sh"), f"{name}/root/distro_compat.sh"])
                env = ["--env", f"PATH={PATH}", "--env", f"PW={'1' if a.playwright else '0'}"]
                out = sh(["incus", "exec", name, *env, "--", "sh", "/root/distro_compat.sh"]).stdout
                checks, cfacts = parse_checks(out)
                facts.update({k.upper().replace("-", "_"): v for k, v in cfacts.items() if k not in ("os",)})
            columns.append({"alias": t, "image": image_info(t), "facts": facts, "snapshot": snap, "checks": checks})
    finally:
        for name in created:
            sh(["incus", "delete", "-f", name])
    host = sh(["hostname"]).stdout.strip()
    iv = sh(["incus", "version"]).stdout.split("Server version:")[-1].strip() or "?"
    notes = ["날짜 고정 서비스는 30일 전 날짜의 응답(HTTP 200)만 확인했고 실제 설치는 하지 않았다. 이미지 빌드일은 incus `images:` 의 serial 이다."]
    if a.json:
        print(json.dumps({"date": str(today), "host": host, "incus": iv, "columns": columns}, ensure_ascii=False, indent=1))
    else:
        print(render_table(columns, str(today), host, iv, notes))
    return 0


if __name__ == "__main__":
    sys.exit(main())
