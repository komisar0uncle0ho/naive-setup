#!/usr/bin/env bash
# Naive Setup 1.1.2: official klzgrad/forwardproxy stable releases, Ubuntu amd64.
set -Eeuo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
BIN=/usr/local/bin/caddy-naive
CTL=/usr/local/sbin/naivectl
CFG=/etc/naive-setup
STATE=/var/lib/naive-setup
WEB=/var/www/naive-setup
SERVICE=naive-setup.service
UNIT=/etc/systemd/system/$SERVICE
USER_NAME=naive-setup
SERVER_API=https://api.github.com/repos/klzgrad/forwardproxy/releases/latest
CLIENT_API=https://api.github.com/repos/klzgrad/naiveproxy/releases/latest
die(){ printf 'ERROR: %s\n' "$*" >&2; exit 1; }
say(){ printf '%s\n' "$*"; }
usage(){ cat <<'HELP'
sudo bash naive-setup-v1.1.2.sh install example.org [1-500]
sudo naivectl status
sudo naivectl check
sudo naivectl test [all]
sudo naivectl update
sudo naivectl rollback
sudo naivectl credentials
sudo naivectl users list
sudo naivectl users add 10
sudo naivectl users add denis
sudo naivectl users delete denis
sudo naivectl users passwd denis
HELP
}
if [[ ${1:-} == --version ]]; then printf "Naive Setup 1.1.2\n"; exit 0; fi
[[ ${1:-} != --help && ${1:-} != help && $# -gt 0 ]] || { usage; exit 0; }
[[ $EUID -eq 0 ]] || die 'Run with sudo or as root.'
[[ $(uname -m) == x86_64 ]] || die 'Only x86_64/amd64 is supported by this installer.'
action=$1
shift
case "$action" in
  install) [[ $# -ge 1 && $# -le 2 ]] || die 'Usage: install example.org [count]' ;;
  test) [[ $# -eq 0 || ( $# -eq 1 && ${1:-} == all ) ]] || die 'Usage: test [all]' ;;
  users) [[ $# -ge 1 && $# -le 2 ]] || die 'Usage: users list|add|delete|passwd [argument]' ;;
  status|check|update|rollback|credentials) [[ $# -eq 0 ]] || die 'Unexpected arguments.' ;;
  *) usage; exit 2;;
esac
if [[ $action == install ]]; then
  . /etc/os-release
  [[ ${ID:-} == ubuntu && ( ${VERSION_ID:-} == 22.04 || ${VERSION_ID:-} == 24.04 ) ]] || die 'Use Ubuntu 22.04 or 24.04.'
  [[ ! -e $BIN && ! -e $CFG && ! -e $STATE && ! -e $WEB && ! -e $UNIT && ! -e $CTL ]] || die 'Existing installation or files detected; do not overwrite. Use naivectl update/status.'
  count=${2:-1}
  [[ $count =~ ^[1-9][0-9]{0,2}$ ]] && (( count <= 500 )) || die 'Client count must be 1..500.'
  domain=${1,,}
  [[ $domain =~ ^[a-z0-9][a-z0-9.-]*\.[a-z][a-z0-9-]*$ && ${#domain} -le 253 && $domain != *..* ]] || die 'Invalid domain.'
  IFS=. read -ra labels <<< "$domain"
  for label in "${labels[@]}"; do [[ ${#label} -le 63 && $label =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die 'Invalid DNS label.'; done
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends curl ca-certificates python3 openssl iproute2 xz-utils util-linux
  [[ -z $(ss -H -ltn '( sport = :80 or sport = :443 )') && -z $(ss -H -lun 'sport = :443') ]] || die 'TCP 80/443 or UDP 443 already in use.'
else
  [[ -f $CFG/release && -f $CFG/Caddyfile && -f $BIN && -f $UNIT ]] || die 'No managed installation.'
fi
exec 8>/run/lock/naive-setup.lock
flock -n 8 || die 'Another operation is running.'
WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT

fetch_json(){ curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --retry 2 --connect-timeout 15 --max-time 60 "$1" -o "$2"; }
release_tag(){ python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["tag_name"])' "$1"; }
release_meta(){
  fetch_json "$SERVER_API" "$WORK/release.json"
  python3 - "$WORK/release.json" <<'PY'
import json,re,sys
d=json.load(open(sys.argv[1]))
assert not d.get("draft") and not d.get("prerelease"), "Not a stable release"
tag=d["tag_name"]
assert re.fullmatch(r"v[0-9][A-Za-z0-9._-]*",tag)
assets=[a for a in d["assets"] if a["name"].endswith((".tar.xz",".tar.gz")) and not re.search(r"arm|riscv|mips|loong",a["name"],re.I)]
assert len(assets)==1, "Expected exactly one amd64/generic official archive; review release manually"
a=assets[0]; url=a["browser_download_url"]; digest=a.get("digest") or ""
assert url.startswith("https://github.com/klzgrad/forwardproxy/releases/download/"+tag+"/"), "Unexpected asset URL"
assert re.fullmatch(r"sha256:[0-9a-f]{64}",digest), "No published SHA-256 digest; refusing unsigned/unverified download"
print(tag); print(url); print(digest[7:])
PY
}
download_candidate(){
  release_meta > "$WORK/meta"
  mapfile -t meta < "$WORK/meta"
  tag=${meta[0]}
  say "Official server release: $tag"
  curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --retry 2 --connect-timeout 15 --max-time 240 "${meta[1]}" -o "$WORK/archive"
  printf '%s  %s\n' "${meta[2]}" "$WORK/archive" | sha256sum -c -
  # Read just one regular AMD64 ELF from the archive: no archive path extraction.
  python3 - "$WORK/archive" "$WORK/candidate" <<'PY'
import sys,tarfile,struct,shutil
with tarfile.open(sys.argv[1],"r:*") as t:
    found=[]
    for m in t:
        if not m.isfile() or not (64 <= m.size <= 150*1024*1024): continue
        with t.extractfile(m) as f:
            h=f.read(64)
        if h[:6]==b"\x7fELF\x02\x01" and struct.unpack_from("<H",h,18)[0]==62:
            found.append(m)
    if len(found)!=1: raise SystemExit("Expected one amd64 ELF executable")
    with t.extractfile(found[0]) as src, open(sys.argv[2],"wb") as dst:
        shutil.copyfileobj(src,dst)
PY
  chmod 0755 "$WORK/candidate"
  "$WORK/candidate" version
  "$WORK/candidate" list-modules > "$WORK/modules"
  grep -Fxq http.handlers.forward_proxy "$WORK/modules" || die 'Missing forward_proxy module.'
  say 'OK: forward_proxy module present.'
  # Official patched releases may record local build paths rather than the Go fork name.
  # Provenance was checked above using the official release API and SHA-256 digest.
  if "$WORK/candidate" build-info > "$WORK/build-info" 2>&1 && grep -Fq 'github.com/klzgrad/forwardproxy' "$WORK/build-info"; then
    say 'ForwardProxy fork present in Go build metadata.'
  else
    say 'Note: fork name absent from build metadata; official release digest and module verified.'
  fi
}
validate_binary(){
  local binary=$1 config=${2:-$CFG/Caddyfile}
  # Temporary working files are read-only to everyone only while candidate is validated.
  chmod 0755 "$WORK"
  runuser -u "$USER_NAME" -- env HOME="$STATE" XDG_DATA_HOME="$STATE/data" XDG_CONFIG_HOME="$STATE/config" "$binary" validate --config "$config" --adapter caddyfile
}
health(){
  local domain
  domain=$(cat "$CFG/domain")
  local n
  for ((n=0;n<24;n++)); do
    if systemctl is-active --quiet "$SERVICE" &&
      curl --noproxy '*' -fsS --connect-timeout 4 --max-time 8 --resolve "$domain:443:127.0.0.1" "https://$domain/" >/dev/null 2>&1; then return 0; fi
    sleep 5
  done
  return 1
}
write_release(){ printf '%s\n' "$1" > "$CFG/release.new"; mv -f "$CFG/release.new" "$CFG/release"; }
replace_bin(){
  install -m 0755 "$1" "$BIN.new"
  mv -f "$BIN.new" "$BIN"
}
swap_release(){
  local input=$1 newtag=$2 saved="$CFG/previous"
  validate_binary "$input"
  install -d -m 0700 "$saved"
  cp -p "$BIN" "$WORK/old"
  local oldtag
  oldtag=$(cat "$CFG/release")
  # Do not destroy previous rollback point until new service passes the test.
  replace_bin "$input"
  if systemctl restart "$SERVICE" && health; then
    install -m 0755 "$WORK/old" "$saved/caddy"
    printf '%s\n' "$oldtag" > "$saved/release"
    write_release "$newtag"
    say "OK: $newtag (local HTTPS verified)."
  else
    replace_bin "$WORK/old"
    systemctl restart "$SERVICE" || die 'Rollback restart failed; inspect journal.'
    health || die 'Old binary restored but HTTPS still fails; inspect journal.'
    die 'New release failed; old binary restored.'
  fi
}

# Change a marked auth block without touching other Caddy settings. Passwords never
# appear as command arguments. Caddyfile is the single source of truth.
user_config(){
  local input=$1 output=$2 operation=$3 arg=${4:-}
  python3 - "$input" "$output" "$operation" "$arg" "$CFG/domain" <<'PYUSERS'
import pathlib, re, secrets, sys
p, out, op, arg, domain_file = sys.argv[1:]
src = pathlib.Path(p).read_text()
lines = src.splitlines(keepends=True)
begin = [i for i,l in enumerate(lines) if l.strip()=="# BEGIN NAIVE SETUP USERS"]
end = [i for i,l in enumerate(lines) if l.strip()=="# END NAIVE SETUP USERS"]
def fail(msg): raise SystemExit(msg)
if len(begin)!=1 or len(end)!=1 or begin[0]>=end[0]:
    fail("Managed auth block missing or ambiguous; no changes made.")
b,e=begin[0],end[0]
accounts={}
for line in lines[b+1:e]:
    row=line.strip().split()
    if len(row)!=3 or row[0]!="basic_auth" or not re.fullmatch(r"[A-Za-z][A-Za-z0-9._-]{0,63}",row[1]) or not re.fullmatch(r"[a-f0-9]{48}",row[2]) or row[1] in accounts:
        fail("Unexpected account line; no changes made.")
    accounts[row[1]]=row[2]
def valid(name): return bool(re.fullmatch(r"[A-Za-z][A-Za-z0-9._-]{0,63}",name))
def generate_password(): return secrets.token_hex(24)
def create_numbered(n):
    if n<1 or n>500 or len(accounts)+n>500: fail("Total clients must be 1..500.")
    pos=max([int(k[5:]) for k in accounts if re.fullmatch(r"user-[0-9]{1,9}",k)]+[0])+1
    for _ in range(n):
        while f"user-{pos:03d}" in accounts: pos+=1
        accounts[f"user-{pos:03d}"]=generate_password()
        pos+=1
if op=="list":
    if not accounts: fail("No clients configured.")
    domain=pathlib.Path(domain_file).read_text().strip()
    for name,pwd in accounts.items(): print(f"https://{name}:{pwd}@{domain}:443")
    raise SystemExit(0)
if op=="initial":
    if accounts or not re.fullmatch(r"[1-9][0-9]{0,2}",arg): fail("Invalid initial count.")
    create_numbered(int(arg))
elif op=="add":
    if re.fullmatch(r"[0-9]+",arg):
        if not re.fullmatch(r"[1-9][0-9]{0,2}",arg): fail("Invalid count.")
        create_numbered(int(arg))
    else:
        if not valid(arg): fail("Invalid username (start with letter; letters/digits/._- only).")
        if arg in accounts: fail("User already exists.")
        if len(accounts)>=500: fail("Maximum 500 clients.")
        accounts[arg]=generate_password()
elif op=="delete":
    if arg not in accounts: fail("User not found.")
    if len(accounts)==1: fail("Cannot delete the last client.")
    del accounts[arg]
elif op=="passwd":
    if arg not in accounts: fail("User not found.")
    accounts[arg]=generate_password()
else:
    fail("Unknown account command.")
if not 1<=len(accounts)<=500: fail("Invalid account total.")
indent=re.match(r"\s*",lines[b]).group()
block=[f"{indent}basic_auth {n} {pw}\n" for n,pw in accounts.items()]
pathlib.Path(out).write_text("".join(lines[:b+1]+block+lines[e:]))
print(f"Clients: {len(accounts)}")
PYUSERS
}

# Verify an authenticated CONNECT to a real HTTPS destination. Keep the
# generated proxy credentials out of argv and out of displayed diagnostics.
test_proxy(){
  local mode=${1:-first} links uri name result
  local -a opts=() accounts=()
  local good=0 bad=0
  links=$(user_config "$CFG/Caddyfile" /dev/null list) || return 1
  mapfile -t accounts <<< "$links"
  [[ ${#accounts[@]} -gt 0 && -n ${accounts[0]} ]] || return 1
  # Ubuntu 22.04 may have curl older than the --proxy-http2 option.
  local curl_help
  curl_help=$(curl -q --help all) || return 1
  if [[ $curl_help == *--proxy-http2* ]]; then
    opts+=(--proxy-http2)
    say 'Testing authenticated HTTPS proxy (HTTP/2).'
  else
    say 'Testing authenticated HTTPS proxy (HTTP/1.1; curl lacks --proxy-http2).'
  fi
  for uri in "${accounts[@]}"; do
    name=${uri#https://}
    name=${name%%:*}
    if result=$(printf 'proxy = "%s"\n' "$uri" | curl -q --config - "${opts[@]}" --noproxy "" --connect-timeout 10 --max-time 20 -fsS -o /dev/null -w '%{http_code}' https://www.cloudflare.com/cdn-cgi/trace) && [[ $result == 200 ]]; then
      say "$name: PASS (HTTP $result)"
      ((good+=1))
    else
      say "$name: FAIL (HTTP ${result:-000})"
      ((bad+=1))
    fi
    [[ $mode == all ]] || break
  done
  say "Proxy checks: $good passed; $bad failed."
  ((good>0 && bad==0))
}

replace_config(){
  local file=$1
  install -m 0640 -o root -g "$USER_NAME" "$file" "$CFG/Caddyfile.new"
  mv -f "$CFG/Caddyfile.new" "$CFG/Caddyfile"
}
change_users(){
  local op=$1 arg=$2
  user_config "$CFG/Caddyfile" "$WORK/Caddyfile" "$op" "$arg"
  chown root:"$USER_NAME" "$WORK/Caddyfile"
  chmod 0640 "$WORK/Caddyfile"
  validate_binary "$BIN" "$WORK/Caddyfile"
  health || die 'Existing local HTTPS health check failed. Resolve before changing users.'
  # Keep a root-only recovery copy outside temporary storage.
  install -m 0600 "$CFG/Caddyfile" "$CFG/Caddyfile.previous-users"
  replace_config "$WORK/Caddyfile"
  if systemctl restart "$SERVICE" && health; then
    say 'OK: changes applied. Run naivectl users list to view links.'
  else
    replace_config "$CFG/Caddyfile.previous-users"
    systemctl restart "$SERVICE" || die 'Restored old config; restart failed; inspect journal.'
    health || die 'Restored old config; local HTTPS still failing; inspect journal.'
    die 'New config failed; previous users restored.'
  fi
}

case "$action" in
install)
  download_candidate
  getent passwd "$USER_NAME" >/dev/null && die 'Service user already exists.'
  useradd --system --home-dir "$STATE" --shell /usr/sbin/nologin "$USER_NAME"
  install -d -m 0750 -o root -g "$USER_NAME" "$CFG"
  install -d -m 0750 -o "$USER_NAME" -g "$USER_NAME" "$STATE" "$STATE/data" "$STATE/config"
  install -d -m 0755 "$WEB"
  printf '%s\n' "$domain" > "$CFG/domain"
  cat > "$CFG/Caddyfile" <<CADDY
{
    admin off
    order forward_proxy before file_server
    log {
        exclude http.log.error
    }
}
:443, $domain {
    encode gzip zstd
    forward_proxy {
        # BEGIN NAIVE SETUP USERS
        # END NAIVE SETUP USERS
        hide_ip
        hide_via
        probe_resistance
        ports 80 443
        acl {
            deny 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 198.18.0.0/15 224.0.0.0/4 240.0.0.0/4
            deny ::/128 ::1/128 fc00::/7 fe80::/10 ff00::/8
        }
    }
    root * $WEB
    file_server
}
CADDY
  user_config "$CFG/Caddyfile" "$WORK/initial-config" initial "$count"
  replace_config "$WORK/initial-config"
  cat > "$WEB/index.html" <<'HTML'
<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Welcome</title><link rel="stylesheet" href="/style.css"><main><h1>Welcome</h1><p>This web service is online.</p></main></html>
HTML
  printf '%s\n' 'body{font:18px system-ui;margin:4rem auto;max-width:48rem;padding:1rem;color:#243140}' > "$WEB/style.css"
  chmod 0644 "$WEB/index.html" "$WEB/style.css"
  validate_binary "$WORK/candidate"
  replace_bin "$WORK/candidate"
  install -m 0755 "$(readlink -f "$0")" "$CTL"
  write_release "$tag"
  cat > "$UNIT" <<UNITFILE
[Unit]
Description=NaiveProxy Caddy
After=network-online.target
Wants=network-online.target

[Service]
Type=notify
User=$USER_NAME
Group=$USER_NAME
Environment=HOME=$STATE
Environment=XDG_DATA_HOME=$STATE/data
Environment=XDG_CONFIG_HOME=$STATE/config
ExecStart=$BIN run --config $CFG/Caddyfile --adapter caddyfile
Restart=on-failure
RestartSec=5s
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=$STATE

[Install]
WantedBy=multi-user.target
UNITFILE
  chmod 0644 "$UNIT"
  systemctl daemon-reload
  systemctl enable --now "$SERVICE"
  if health; then
    say 'OK: local HTTPS works.'
    if test_proxy first; then
      say 'OK: authenticated proxy verified.'
    else
      say 'WARNING: HTTPS site works but authenticated proxy test failed. Run naivectl test; external test target may also be unavailable.'
    fi
  else
    say 'HTTPS not verified yet: check DNS/firewall/certificate with naivectl status.'
  fi
  say 'Credentials: sudo naivectl credentials'
  say 'Check updates: sudo naivectl check'
  ;;
status)
  say "Installed $(cat "$CFG/release")"
  "$BIN" version
  systemctl status "$SERVICE" --no-pager || true
  ;;
check)
  fetch_json "$SERVER_API" "$WORK/server.json"
  fetch_json "$CLIENT_API" "$WORK/client.json"
  say "Installed server: $(cat "$CFG/release")"
  say "Latest server:    $(release_tag "$WORK/server.json")"
  say "Latest client:    $(release_tag "$WORK/client.json")"
  ;;
update)
  download_candidate
  [[ $tag != "$(cat "$CFG/release")" ]] || { say 'Already current.'; exit 0; }
  health || die 'Current HTTPS health check failed. Resolve before updating.'
  swap_release "$WORK/candidate" "$tag"
  ;;
rollback)
  [[ -f $CFG/previous/caddy && -f $CFG/previous/release ]] || die 'No previous release available.'
  cp "$CFG/previous/caddy" "$WORK/candidate"
  tag=$(cat "$CFG/previous/release")
  swap_release "$WORK/candidate" "$tag"
  ;;
test)
  test_proxy "${1:-first}"
  ;;
credentials)
  user_config "$CFG/Caddyfile" /dev/null list
  ;;
users)
  case "$1" in
    list) [[ $# -eq 1 ]] || die 'Usage: users list'; user_config "$CFG/Caddyfile" /dev/null list ;;
    add|delete|passwd) [[ $# -eq 2 ]] || die "Usage: users $1 argument"; change_users "$1" "$2" ;;
    *) die 'Usage: users list|add|delete|passwd [argument]' ;;
  esac
  ;;
esac
