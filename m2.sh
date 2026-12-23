#!/usr/bin/env bash
# ALT Linux | 09.02.06-1-2026 | B2 | module 2
if [[ ${BASH_SOURCE[0]} != "$0" ]]; then echo 'Use bash m2.sh, not source.'; return 2; fi
set -Eeuo pipefail
export LC_ALL=C
umask 077
D=au-team.irpo
S=/root/m2-b2
die(){ printf 'STOP: %s\n' "$*" >&2; exit 1; }
warn(){ printf 'CHECK: %s\n' "$*" >&2; }
ask(){
  local ans
  read -r -p "$1 [${2:-}]: " ans </dev/tty || die "Interactive console required"
  REPLY=${ans:-${2:-}}
  [[ -n $REPLY ]] || die "No answer: $1"
}
secret(){
  read -rs -p "$1: " REPLY </dev/tty || die 'Password required'
  echo >&2
  [[ -n $REPLY ]] || die 'Empty password'
}
confirm(){ ask "$1 (type YES)" no; [[ $REPLY == YES ]] || die Cancelled; }
validip(){
  local n
  [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  for n in ${1//./ }; do [[ $n == 0 || $n != 0* ]] && ((10#$n<=255)) || return 1; done
  [[ $1 != 0.* && $1 != 127.* && ${1%%.*} -lt 224 ]]
}
port(){ [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (($1<=65535)); }
cidr(){
  local a b c d p n m
  [[ $1 == */* ]] && validip "${1%/*}" || return 1
  p=${1#*/}; [[ $p =~ ^[1-9][0-9]?$ ]] && ((p<=30)) || return 1
  IFS=. read -r a b c d <<<"${1%/*}"
  m=$(( (0xffffffff << (32-p)) & 0xffffffff ))
  n=$(( (a<<24 | b<<16 | c<<8 | d) & m ))
  printf '%d.%d.%d.%d/%d\n' $((n>>24)) $((n>>16&255)) $((n>>8&255)) $((n&255)) "$p"
}
dns(){ getent ahostsv4 "$1.$D" | awk 'NR==1{print $1}' || true; }
addr(){
  ask "$1 IPv4 (no mask)" "${2:-}"
  validip "$REPLY" || die "Invalid IPv4"
  ip -4 route get "$REPLY" >&2 || die "No route to $REPLY"
}
num(){ ask "$1" "$2"; port "$REPLY" || die 'Invalid port'; }
login(){ ask "$1" "$2"; [[ $REPLY =~ ^[a-zA-Z_][a-zA-Z0-9_-]{0,30}$ ]] || die "Invalid user"; }
backup(){ if [[ -e $1 || -L $1 ]]; then cp -a --parents "$1" "$B/"; fi; }
pkg(){ if [[ $UPDATED == 0 ]]; then apt-get update; UPDATED=1; fi; (umask 022; apt-get install -y "$@"); }
service_up(){ systemctl enable "$1"; systemctl restart "$1"; systemctl is-active --quiet "$1"; }
pick(){
  local x
  for x; do if apt-cache show "$x" 2>/dev/null | grep '^Package:' >/dev/null; then echo "$x"; return; fi; done
  die "No package available: $*"
}
media(){
  local dev dir
  if [[ -d /mnt/iso/$1 ]] && mountpoint -q /mnt/iso; then ISO=/mnt/iso; return; fi
  dir=/mnt/m2-b2
  mkdir -p "$dir"
  if mountpoint -q "$dir"; then [[ -d $dir/$1 ]] || die "Wrong media on $dir"; ISO=$dir; return; fi
  for dev in /dev/sr*; do
    [[ -b $dev ]] || continue
    if mount -o ro,nosuid,nodev,noexec "$dev" "$dir"; then
      if [[ -d $dir/$1 ]]; then ISO=$dir; return; fi
      umount "$dir"
    fi
  done
  die "Attach Additional.iso containing /$1 or mount it at /mnt/iso"
}
clock(){
  local cf=/etc/chrony.conf
  pkg chrony
  [[ ! -f /etc/chrony/chrony.conf ]] || cf=/etc/chrony/chrony.conf
  backup "$cf"
  {
    echo 'driftfile /var/lib/chrony/drift'
    echo 'makestep 1.0 3'
    echo 'rtcsync'
    if [[ $R == isp ]]; then
      echo 'pool pool.ntp.org iburst minstratum 6'
      echo 'local stratum 7'
      for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16; do echo "allow $net"; done
    else
      echo "server $NTP iburst prefer"
    fi
  } >"$cf"
  chmod 644 "$cf"
  service_up chronyd
  chronyc sources -v
}
proxy(){
  pkg nginx curl
  if ! command -v htpasswd >/dev/null; then pkg "$(pick apache2-htpasswd apache2-utils)"; fi
  local cfg=/etc/nginx/sites-available.d/m2.conf group
  (umask 022; mkdir -p /etc/nginx/{sites-available.d,sites-enabled.d})
  group=$(awk '/^[[:space:]]*user[[:space:]]/{gsub(/;/,"");print ($3?$3:$2);exit}' /etc/nginx/nginx.conf)
  if [[ -z $group ]]; then group=$(getent group _nginx >/dev/null && echo _nginx || echo nginx); fi
  getent group "$group" >/dev/null || die "Check nginx group"
  backup /etc/nginx/.htpasswd
  touch /etc/nginx/.htpasswd
  htpasswd -iB /etc/nginx/.htpasswd "$WEBLOGIN" <<<"$PW"
  chgrp "$group" /etc/nginx/.htpasswd
  chmod 640 /etc/nginx/.htpasswd
  backup "$cfg"
  cat >"$cfg" <<EOF
server {
  listen 80;
  server_name web.$D;
  auth_basic "HQ";
  auth_basic_user_file /etc/nginx/.htpasswd;
  location / {
    proxy_set_header Host \$host;
    proxy_pass http://$HQWAN:8082;
  }
}
server {
  listen 80;
  server_name docker.$D;
  location / {
    proxy_set_header Host \$host;
    proxy_pass http://$BRWAN:8082;
  }
}
EOF
  chmod 644 "$cfg"
  ln -sfn "$cfg" /etc/nginx/sites-enabled.d/m2.conf
  nginx -t
  nginx -T 2>&1 | grep -F 'server_name web.au-team.irpo;' >/dev/null || die 'Check nginx includes'
  service_up nginx
  [[ $(curl -s -o /dev/null -w '%{http_code}' -H "Host: web.$D" http://127.0.0.1/) == 401 ]] || die 'Expected 401'
}
rule(){
  local table=$1 chain=$2
  shift 2
  iptables -w -t "$table" -C "$chain" "$@" 2>/dev/null || iptables -w -t "$table" -I "$chain" 1 "$@"
}
nat(){
  pkg iptables python3
  [[ $(cat /proc/sys/net/ipv4/ip_forward) == 1 ]] || die "Routing disabled"
  iptables-save >"$B/iptables.before"
  local p dst
  for p in 8082 "$SSH"; do
    dst=$p; if [[ $p == 8082 ]]; then dst=$APP; fi
    rule nat PREROUTING -i "$IFACE" -d "$WAN" -p tcp --dport "$p" -j DNAT --to-destination "$SERVER:$dst"
    rule filter FORWARD -i "$IFACE" -p tcp -d "$SERVER" --dport "$dst" -m conntrack --ctstate DNAT -j ACCEPT
    rule filter FORWARD -o "$IFACE" -p tcp -s "$SERVER" --sport "$dst" -m conntrack --ctstate ESTABLISHED -j ACCEPT
  done
  mkdir -p /etc/sysconfig
  backup /etc/sysconfig/iptables
  iptables-save >/etc/sysconfig/iptables
  systemctl enable iptables
  iptables -t nat -nvL PREROUTING
}
fstab(){
  local old
  old=$(awk -v m="$2" '$1 !~ /^#/ && $2==m{print $1}' /etc/fstab)
  if [[ -n $old ]]; then [[ $old == "$1" ]] || die "Conflict in fstab: $old"; else
    backup /etc/fstab
    printf '\n%s %s %s %s 0 %s\n' "$@" >>/etc/fstab
  fi
  systemctl daemon-reload
}
blank(){
  local x=$1 size
  [[ $x =~ ^/dev/((sd|vd|xvd)[a-z]+|nvme[0-9]+n[0-9]+)$ && -b $x ]] || die "Not a whole disk: $x"
  size=$(blockdev --getsize64 "$x")
  ((size>=950000000 && size<=1100000000)) || die "Not 1 GB: $x"
  [[ $(lsblk -nr -o TYPE "$x") == disk && -z $(lsblk -nr -o MOUNTPOINT "$x") ]] || die "Disk in use"
  [[ -z $(ls -A "/sys/class/block/${x##*/}/holders") ]] || die "Disk held"
  local sig
  sig=$(wipefs -n --noheadings -o TYPE "$x")
  [[ -z $sig ]] || die "Existing signature: $sig"
}
raid(){
  pkg mdadm e2fsprogs parted
  local x uuid
  mkdir -p /raid
  if [[ ! -b /dev/md2 ]]; then
    [[ ! -e $S/raid.uuid ]] || die 'Reassemble existing md2 before retry'
    if [[ -n $(ls -A /raid) ]] || mountpoint -q /raid; then die 'Check /raid'; fi
    if grep -Eq '^[^#[:space:]]+[[:space:]]+/raid[[:space:]]' /etc/fstab; then die 'Existing /raid entry'; fi
    lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT
    ask '3 EMPTY 1GB disk names, comma separated, e.g. sdb,sdc,sdd'
    local -a disks
    IFS=, read -ra disks <<<"$REPLY"
    [[ ${#disks[@]} == 3 && ${disks[0]} != "${disks[1]}" && ${disks[1]} != "${disks[2]}" && ${disks[0]} != "${disks[2]}" ]] || die 'Need 3 distinct disks'
    for x in "${disks[@]}"; do blank "/dev/$x"; done
    ask "Confirm data loss. Type RAID5 ${disks[*]}" CANCEL
    [[ $REPLY == "RAID5 ${disks[*]}" ]] || die Cancelled
    for x in "${disks[@]}"; do blank "/dev/$x"; done
    mdadm --create /dev/md2 --metadata=1.2 --level=5 --raid-devices=3 --run "${disks[@]/#//dev/}"
    udevadm settle
    parted -s /dev/md2 mklabel gpt mkpart primary ext4 1MiB 100%
    partprobe /dev/md2
    udevadm settle
    [[ -b /dev/md2p1 ]] || die 'Partition missing'
    mkfs.ext4 /dev/md2p1
    blkid -s UUID -o value /dev/md2p1 >"$S/raid.uuid"
  fi
  [[ -s $S/raid.uuid ]] || die 'Unmanaged md2. Inspect manually, no format'
  uuid=$(blkid -s UUID -o value /dev/md2p1)
  [[ $uuid == "$(<"$S/raid.uuid")" && $(cat /sys/block/md2/md/level) == raid5 && $(cat /sys/block/md2/md/raid_disks) == 3 ]] || die 'Array mismatch'
  local mid
  mid=$(mdadm --detail --export /dev/md2 | sed -n 's/^MD_UUID=//p')
  [[ -n $mid ]] || die 'Missing md UUID'
  backup /etc/mdadm.conf
  grep -Fq "UUID=$mid" /etc/mdadm.conf 2>/dev/null || printf '\nARRAY /dev/md2 UUID=%s\n' "$mid" >>/etc/mdadm.conf
  fstab "UUID=$uuid" /raid ext4 defaults 2
  mountpoint -q /raid || mount /raid
  [[ $(findmnt -no UUID /raid) == "$uuid" ]] || die 'Unexpected mount'
}
nfs(){
  [[ -s $S/raid.uuid && $(findmnt -no UUID /raid) == "$(<"$S/raid.uuid")" ]] || die 'Check /raid first'
  pkg nfs-server rpcbind
  if ! command -v exportfs >/dev/null; then pkg nfs-utils; fi
  chmod 755 /raid
  mkdir -p /raid/nfs
  chmod 1777 /raid/nfs
  backup /etc/exports
  touch /etc/exports
  sed -i '\|^[[:space:]]*/raid/nfs[[:space:]]|d' /etc/exports
  printf '/raid/nfs %s(rw,sync,root_squash,no_subtree_check)\n' "$NET" >>/etc/exports
  if command -v control >/dev/null; then control rpcbind server; fi
  systemctl enable --now rpcbind
  service_up nfs-server
  exportfs -ra
  exportfs -v
}
patchphp(){
  M2PASS=$PW python3 - "$1" "$2" "$DBUSER" <<'PY'
import os,re,sys,pathlib
src,out,user=sys.argv[1:]
text=pathlib.Path(src).read_text()
values={'host':'localhost','user':user,'pass':os.environ['M2PASS'],'name':'webdb'}
found=set()
def sub(m):
    key=m[2].lower().replace('_','')
    for k,names in {'host':'servername host server dbhost dbserver mysqlhost hostname dbhostname','user':'user username dbuser dbusername mysqluser login dblogin','pass':'pass password passwd dbpass dbpassword dbpasswd mysqlpassword','name':'dbname database db dbdatabase mysqldatabase databasename'}.items():
        if key in names.split():
            found.add(k)
            return m[1]+repr(values[k])
    return m[0]
text=re.sub(r'''(\$(\w+)\s*=\s*)(['"])[^'"\n]*\3(?=\s*;)''',sub,text)
args="'localhost', '"+user+"', '"+values['pass']+"', 'webdb'"
text,n=re.subn(r'''(?i)((?:new\s+mysqli|mysqli_connect)\s*\()\s*(?:['"][^'"]*['"]\s*,\s*){3}['"][^'"]*['"]\s*\)''',lambda m:m[1]+args+')',text)
if not n and not {'user','pass'}<=found:
    sys.exit('Unknown index.php format. Inspect the ISO and set DB credentials manually.')
pathlib.Path(out).write_text(text)
PY
}
apache(){
  media web
  local w=$ISO/web root=/var/www/html mod php db count
  [[ -f $w/index.php && -s $w/dump.sql && -d $w/images ]] || die 'Missing web files'
  pkg apache2 mariadb-server python3 curl
  mod=$(pick apache2-mod_php8.2 apache2-mod_php8.3 apache2-mod_php8.4 apache2-mod_php8.1)
  php=${mod#apache2-mod_}
  pkg "$mod" "$(pick "$php-mysqlnd-mysqli" "$php-mysqli")"
  if grep -qi 'PDO' "$w/index.php"; then pkg "$(pick "$php-pdo_mysql" "$php-mysqlnd-pdo_mysql")"; fi
  patchphp "$w/index.php" "$B/index.php.new"
  if command -v php >/dev/null; then php -l "$B/index.php.new"; fi
  if ! command -v mariadb >/dev/null && ! command -v mysql >/dev/null; then pkg "$(pick mariadb-client MySQL-client)"; fi
  db=$(command -v mariadb || command -v mysql)
  systemctl enable --now mysqld || systemctl enable --now mariadb
  count=$("$db" -NBe "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='webdb'")
  if [[ $count != 0 && ! -f $S/web.imported ]]; then die 'Existing webdb. Check before import'; fi
  "$db" <<EOF
CREATE DATABASE IF NOT EXISTS webdb;
CREATE USER IF NOT EXISTS '$DBUSER'@'localhost' IDENTIFIED BY '$PW';
ALTER USER '$DBUSER'@'localhost' IDENTIFIED BY '$PW';
GRANT ALL PRIVILEGES ON webdb.* TO '$DBUSER'@'localhost';
EOF
  if [[ $count == 0 ]]; then
    MYSQL_PWD=$PW "$db" -u "$DBUSER" webdb <"$w/dump.sql"
  fi
  [[ -n $(MYSQL_PWD=$PW "$db" -u "$DBUSER" -NBe 'SHOW TABLES' webdb) ]] || die 'Empty DB'
  touch "$S/web.imported"
  mkdir -p "$root"
  chmod 755 "$root"
  backup "$root/index.php"; backup "$root/images"
  if [[ -f $root/index.html ]]; then mv "$root/index.html" "$B/index.html"; fi
  cp -R "$w/images" "$root/"
  chmod -R a+rX "$root/images"
  local ag
  ag=$(id -gn apache2 2>/dev/null || id -gn apache 2>/dev/null || id -gn _apache2 2>/dev/null || id -gn www-data)
  install -m 640 -g "$ag" "$B/index.php.new" "$root/index.php"
  service_up httpd2
  curl -fsS --max-time 8 http://127.0.0.1/ >"$B/web.response"
  [[ -s $B/web.response ]] || die 'Blank response'
  if grep -Eiq '<\?php|Fatal error|Access denied|Connection failed|SQLSTATE' "$B/web.response"; then die 'Inspect Apache/PHP'; fi
}
compose(){
  cat <<EOF
services:
  db:
    image: '$DBIMG'
    container_name: db
    restart: unless-stopped
    environment:
      MARIADB_DATABASE: testdb2
      MARIADB_USER: '$TUSER'
      MARIADB_PASSWORD: '$PW'
      MARIADB_ROOT_PASSWORD: '$ROOTPW'
    volumes:
      - data:/var/lib/mysql
    healthcheck:
      test: ["CMD-SHELL", "mariadb-admin ping -h localhost --silent || mysqladmin ping -h localhost --silent"]
      interval: 4s
      timeout: 3s
      retries: 30
  site:
    image: '$SITEIMG'
    container_name: site
    restart: unless-stopped
    depends_on:
      db:
        condition: service_healthy
    ports:
      - "8082:$PORT"
    environment:
      DB_TYPE: '$TYPE'
      DB_HOST: db
      DB_PORT: '3306'
      DB_NAME: testdb2
      DB_USER: '$TUSER'
      DB_PASS: '$PW'
      DB_PASSWORD: '$PW'
volumes:
  data: {}
EOF
}
loadimg(){
  local file result name
  file=$(find "$ISO/docker" -type f -iname "$1_latest*" -print -quit)
  [[ -s $file ]] || die "Missing $1_latest archive"
  result=$(docker load -i "$file")
  echo "$result" >&2
  name=$(awk '/Loaded image: /{print $3;exit}' <<<"$result")
  name=${name:-$1:latest}
  [[ $name =~ ^[a-zA-Z0-9._:/-]+$ ]] || die "Invalid image"
  docker image inspect "$name" >/dev/null
  echo "$name"
}
containers(){
  media docker
  pkg docker-engine docker-cli curl
  pkg "$(pick docker-compose docker-compose-v2)"
  docker compose version
  systemctl enable --now docker
  local folder=/root/testapp exp i
  SITEIMG=$(loadimg site); DBIMG=$(loadimg mariadb)
  exp=$(docker image inspect -f '{{range $p, $v := .Config.ExposedPorts}}{{println $p}}{{end}}' "$SITEIMG" | awk -F/ '/tcp/{print $1;exit}')
  num 'Site container port (host always 8082)' "${exp:-8000}"; PORT=$REPLY
  ask 'DB_TYPE for site image' maria; TYPE=$REPLY
  [[ $TYPE =~ ^[a-zA-Z0-9_-]+$ ]] || die "Invalid DB type"
  mkdir -p "$folder"
  if [[ ! -s $S/docker.root ]]; then
    [[ ! -e $folder/compose.yaml ]] || die 'Existing compose.yaml, inspect first'
    head -c24 /dev/urandom | od -An -tx1 | tr -d ' \n' >"$S/docker.root"
  fi
  ROOTPW=$(<"$S/docker.root")
  backup "$folder/compose.yaml"
  compose >"$folder/compose.yaml"
  chmod 600 "$folder/compose.yaml"
  (
    cd "$folder"
    docker compose -p testapp config -q
    docker compose -p testapp up -d --pull never
    docker compose -p testapp ps
  )
  for i in {1..20}; do
    if curl -fsS -m 4 http://127.0.0.1:8082/ >"$B/docker.response" && [[ -s $B/docker.response ]]; then return; fi
    sleep 2
  done
  die 'Inspect docker logs site and docker logs db. Check DB_TYPE and container port'
}
domain(){
  pkg task-samba-dc
  if ! command -v samba-tool >/dev/null; then pkg samba-dc-client; fi
  local u
  [[ $(hostname -s | tr '[:upper:]' '[:lower:]') == br-srv ]] || die 'Expected br-srv host'
  if [[ ! -e /var/lib/samba/private/sam.ldb ]]; then
    if [[ -f /var/lib/samba/private/secrets.ldb || -e /var/lib/samba/private/secrets.tdb ]]; then die 'Existing Samba state, inspect manually'; fi
    if ss -H -lnut 'sport = :53' | grep . >/dev/null; then die 'Port 53 in use. Check DNS service on BR-SRV'; fi
    backup /etc/samba/smb.conf
    if [[ -f /etc/samba/smb.conf ]]; then mv /etc/samba/smb.conf "$B/smb.conf"; fi
    mkdir -p /var/lib/samba/sysvol
    chmod 755 /var/lib/samba/sysvol
    secret 'New Samba Administrator password'; local admin=$REPLY
    (umask 022; samba-tool domain provision --realm=AU-TEAM.IRPO --domain=AU-TEAM --server-role=dc --dns-backend=SAMBA_INTERNAL --use-rfc2307 --adminpass="$admin" --option="dns forwarder = $HQDNS")
    unset admin
    backup /etc/krb5.conf
    install -m644 /var/lib/samba/private/krb5.conf /etc/krb5.conf
  fi
  grep -Eiq '^[[:space:]]*realm[[:space:]]*=[[:space:]]*au-team\.irpo[[:space:]]*$' /etc/samba/smb.conf || die 'Wrong domain'
  service_up samba
  sleep 3
  local groups members
  groups=$(samba-tool group list)
  grep -ixq hq <<<"$groups" || samba-tool group add hq
  secret 'Initial password for NEW hquser1..5'; local up=$REPLY
  members=$(samba-tool group listmembers hq)
  for u in hquser{1..5}; do
    if ! samba-tool user show "$u" >/dev/null 2>&1; then samba-tool user create "$u" "$up"; fi
    grep -ixq "$u" <<<"$members" || samba-tool group addmembers hq "$u"
  done
  unset up
  samba-tool group listmembers hq
  echo "Mirror existing A records to Samba DNS (Administrator password required)"
  local h ip4 old
  local auth=$B/dns.auth
  secret 'Samba Administrator password for DNS'
  [[ $REPLY != *$'\n'* ]] || die Password
  printf 'username = Administrator\npassword = %s\ndomain = AU-TEAM\n' "$REPLY" >"$auth"
  chmod 600 "$auth"
  trap 'rm -f "$B/dns.auth"' EXIT
  for h in hq-srv hq-cli hq-rtr br-rtr web docker; do
    ip4=$(dns "$h")
    if [[ $h == hq-srv ]]; then ip4=$HQDNS; fi
    if ! validip "$ip4"; then addr "$h DNS A"; ip4=$REPLY; fi
    old=$(samba-tool dns query 127.0.0.1 "$D" "$h" A -A "$auth" 2>/dev/null || true)
    if grep -Fq 'A: ' <<<"$old"; then
      grep -Fq "A: $ip4 " <<<"$old" || warn "Confirm $h: $old"
    else
      samba-tool dns add 127.0.0.1 "$D" "$h" A "$ip4" -A "$auth"
    fi
  done
  rm -f "$auth"; trap - EXIT
}
inventory(){
  local i
  for i in 0 1 2 3; do
    printf '%s ansible_host=%s ansible_user=%s ansible_port=%s\n' "${HOSTS[i]}" "${IPS[i]}" "${USERS[i]}" "${PORTS[i]}"
  done
}
automation(){
  pkg ansible openssh-clients
  local key=$S/ansible i
  mkdir -p /etc/ansible
  if [[ ! -f $key ]]; then ssh-keygen -q -t ed25519 -N '' -f "$key"; fi
  for i in 0 1 2 3; do
    echo "Verify fingerprint against ${HOSTS[i]} console"
    ssh-copy-id -i "$key.pub" -p "${PORTS[i]}" "${USERS[i]}@${IPS[i]}"
    ssh -i "$key" -o BatchMode=yes -p "${PORTS[i]}" "${USERS[i]}@${IPS[i]}" 'hostname; python3 -V'
  done
  backup /etc/ansible/hosts; backup /etc/ansible/ansible.cfg
  inventory >/etc/ansible/hosts
  cat >/etc/ansible/ansible.cfg <<EOF
[defaults]
inventory = /etc/ansible/hosts
private_key_file = $key
interpreter_python = /usr/bin/python3
host_key_checking = True
EOF
  (cd /etc/ansible && ansible all -m ping)
}
client(){
  pkg sudo python3 krb5-kinit samba-common-tools
  pkg "$(pick task-auth-ad-sssd task-auth-ad sssd-ad)"
  command -v system-auth >/dev/null || pkg "$(pick system-auth alterator-auth)"
  [[ $(hostname -s | tr '[:upper:]' '[:lower:]') == hq-cli ]] || die 'Expected hq-cli host'
  if ! net ads testjoin >/dev/null 2>&1; then
    backup /etc/resolv.conf
    if [[ -L /etc/resolv.conf ]]; then
      grep -Fxq "nameserver $DC" /etc/resolv.conf || die "Set DNS to $DC in network manager first"
    else
    printf 'search %s\nnameserver %s\n' "$D" "$DC" >/etc/resolv.conf
      chmod 644 /etc/resolv.conf
    fi
    if ! getent hosts "br-srv.$D"; then cp -a "$B/etc/resolv.conf" /etc/resolv.conf; die "Check DNS"; fi
    echo 'Enter the Samba Administrator password at kinit'
    cat >"$B/join.conf" <<EOF
[libdefaults]
 default_realm = AU-TEAM.IRPO
 dns_lookup_kdc = true
[realms]
 AU-TEAM.IRPO = {
  kdc = $DC
 }
EOF
    if ! (
      export KRB5CCNAME="FILE:$B/krb5cc"
      trap 'kdestroy >/dev/null 2>&1 || true' EXIT
      KRB5_CONFIG="$B/join.conf" kinit Administrator@AU-TEAM.IRPO && (umask 022; system-auth write ad "$D" hq-cli AU-TEAM)
    ); then cp -a "$B/etc/resolv.conf" /etc/resolv.conf; die "AD join failed"; fi
  fi
  if grep -q "^hq:" /etc/group; then die "Local hq group conflict"; fi
  local gr=hq u
  if ! getent group hq >/dev/null; then gr=hq@au-team.irpo; fi
  getent group "$gr" || die 'Check AD group resolution after login/reboot'
  for u in hquser{1..5}; do id "$u" || id "$u@$D"; done
  local file=/etc/sudoers.d/70-hq-m2
  mkdir -p /etc/sudoers.d
  printf '%%%s ALL=(root) /bin/cat, /bin/grep, /usr/bin/id\n' "$gr" >"$B/sudoers.new"
  visudo -cf "$B/sudoers.new"
  backup "$file"
  install -m440 "$B/sudoers.new" "$file"
  control sudo public
  visudo -c
  sudo -l -U hquser1 || sudo -l -U "hquser1@$D"
}
mountclient(){
  if [[ $UPDATED == 0 ]]; then apt-get update; UPDATED=1; fi
  pkg "$(pick nfs-clients nfs-utils)"
  if ! command -v mount.nfs >/dev/null; then pkg nfs-clients; fi
  mkdir -p /mnt/nfs
  chmod 755 /mnt/nfs
  fstab "$HQDNS:/raid/nfs" /mnt/nfs nfs rw,_netdev,nofail,x-systemd.automount,x-systemd.mount-timeout=20 0
  systemctl start mnt-nfs.automount || findmnt -t nfs,nfs4 /mnt/nfs
  timeout 25 ls /mnt/nfs
  findmnt -t nfs,nfs4 /mnt/nfs
  local z
  z=$(mktemp /mnt/nfs/.m2-test.XXXXXX)
  rm -- "$z"
}
browser(){
  if [[ $UPDATED == 0 ]]; then apt-get update; UPDATED=1; fi
  pkg "$(pick yandex-browser-stable yandex-browser)"
  rpm -qa | grep '^yandex-browser'
}
check(){
  printf '\n> %s\n' "$*"
  "$@" || { echo "FAILED ($?)"; FAILED=1; }
}
report(){
  local path=$S/reports
  mkdir -p "$path"
  case $R in
    hq-srv)
      {
        echo '3. NFS на HQ-SRV. Экспорт и доступные сети'
        date -Is; hostname -f; check findmnt /raid; check exportfs -v; check systemctl is-active nfs-server
      } >"$path/03-NFS-HQ-SRV.txt" 2>&1
      {
        echo '7. Apache и MariaDB. Приложение webdb на HQ-SRV'
        date -Is; hostname -f; check systemctl is-active httpd2
        check ls -ld /var/www/html/index.php /var/www/html/images
        check curl -fsS -o /dev/null -w 'HTTP %{http_code}\n' http://127.0.0.1/
        local db=mariadb
        command -v mariadb >/dev/null || db=mysql
        check "$db" -e "SHOW TABLES FROM webdb; SELECT User,Host FROM mysql.user WHERE User LIKE 'web%';"
      } >"$path/07-Apache-MariaDB.txt" 2>&1 ;;
    hq-cli)
      {
        echo '3. Сетевой каталог на HQ-CLI'
        date -Is; hostname -f; check timeout 25 ls -ld /mnt/nfs/.
        check findmnt -t nfs,nfs4 /mnt/nfs; check grep /mnt/nfs /etc/fstab
      } >"$path/03-NFS-HQ-CLI.txt" 2>&1
      {
        echo '11. Яндекс Браузер на HQ-CLI'
        date -Is; hostname -f
        rpm -qa | grep '^yandex-browser' || { echo 'FAILED'; FAILED=1; }
      } >"$path/11-Yandex.txt" 2>&1 ;;
  esac
  echo "Reports: $path"
}
verify(){
  local FAILED=0
  case $R in
    isp) check nginx -t; check chronyc tracking; check chronyc sources -v
      check curl -sS -m 5 -H "Host: web.$D" -o /dev/null -w 'Expected 401, got %{http_code}\n' http://127.0.0.1/ ;;
    *-rtr) check iptables -t nat -nvL PREROUTING; check iptables -nvL FORWARD ;;
    hq-srv) check mdadm --detail /dev/md2; check findmnt /raid; check exportfs -v; report ;;
    br-srv) check samba-tool group listmembers hq; check docker ps
      check curl -fsS -m 6 -o /dev/null -w '%{http_code}\n' http://localhost:8082/
      (cd /etc/ansible && ansible all -m ping) || FAILED=1 ;;
    hq-cli) check net ads testjoin; id hquser1 || check id "hquser1@$D"
      sudo -l -U hquser1 || check sudo -l -U "hquser1@$D"
      check getent hosts "web.$D"; check getent hosts "docker.$D"
      check curl -m 6 -sS -o /dev/null -w 'Expected 401, got %{http_code}\n' "http://web.$D/"
      check curl -m 6 -fsS -o /dev/null -w '%{http_code}\n' "http://docker.$D/"
      report ;;
  esac
  if [[ $R != hq-rtr && $R != isp ]]; then check chronyc sources -v; fi
  if ((FAILED)); then die 'One or more checks failed. Read output and reports.'; fi
  echo 'Compare output with assignment. Manual login and page checks required.'
}
collect(){
  local path=$S/reports src dest
  mkdir -p "$path"
  addr HQ-SRV "$(dns hq-srv)"; src=$REPLY
  ask 'Surname for report'
  [[ $REPLY != */* && $REPLY != *..* ]] || die 'Invalid name'
  dest="$path/${REPLY}Модуль2.txt"
  for f in 03-NFS-HQ-SRV.txt 07-Apache-MariaDB.txt; do
    ssh -p 2012 "sshuser@$src" "cat /home/sshuser/m2-reports/$f" >"$B/$f"
    [[ -s $B/$f ]] || die 'Empty report'
    cp "$B/$f" "$path/"
  done
  report
  { echo 'Модуль 2. Организация сетевого администрирования'; date -Is
    for f in "$path"/{03-NFS-HQ-SRV,03-NFS-HQ-CLI,07-Apache-MariaDB,11-Yandex}.txt; do echo; cat "$f"; done
  } >"$dest"
  echo "Review and transfer to workstation: $dest"
  if grep -Fq FAILED "$dest"; then warn 'Incomplete evidence. Fix and collect again.'; fi
  ask 'Copy to local desktop of user (skip to leave under /root)' skip
  if [[ $REPLY != skip ]]; then
    local name=$REPLY home desk
    [[ $name =~ ^[[:alnum:]_][[:alnum:]_.@-]*$ ]] || die 'Invalid name'
    home=$(getent passwd "$name" | cut -d: -f6)
    [[ $home == /home/* ]] || die 'Check home directory'
    desk=$home/Desktop; [[ ! -d $home/Рабочий\ стол ]] || desk=$home/Рабочий\ стол
    runuser -u "$name" -- mkdir -p "$desk"
    runuser -u "$name" -- tee "$desk/${dest##*/}" <"$dest" >/dev/null
  fi
}
publish_reports(){
  local home
  home=$(getent passwd sshuser | cut -d: -f6)
  [[ $home == /home/sshuser ]] || die 'Check sshuser home'
  runuser -u sshuser -- mkdir -p "$home/m2-reports"
  for f in "$S"/reports/{03-NFS-HQ-SRV,07-Apache-MariaDB}.txt; do
    runuser -u sshuser -- tee "$home/m2-reports/${f##*/}" <"$f" >/dev/null
  done
}
plan(){
  echo 'B2 | ALT Linux | 6 nodes | existing IP, DNS, DHCP, routing, SSH'
  echo '1 ISP     chrony stratum 7, nginx :80 -> both WAN :8082'
  echo '2 HQ-RTR  TCP 8082 -> HQ-SRV:80, 2012 -> 2012'
  echo '3 BR-RTR  TCP 8082 -> BR-SRV:8082, 2026 -> 2026'
  echo '4 HQ-SRV  3 x 1 GB RAID5 md2, md2p1 ext4 /raid, NFS, Apache'
  echo '5 BR-SRV  Samba DC, Docker, then Ansible after HQ-CLI'
  echo '6 HQ-CLI  NFS, AD, sudo, browser, report'
}
case ${1:-} in
  --plan|--help) plan; exit 0 ;;
  --self-test)
    validip 172.16.55.1; ! validip 172.16.333.1 || die IP
    [[ $(cidr 192.168.201.45/28) == 192.168.201.32/28 ]] || die CIDR
    port 2012; ! port 65536 || die port
    echo 'PASS: static validation'; exit 0 ;;
esac
[[ $EUID == 0 && -f /etc/altlinux-release ]] || die 'Use su - on an ALT Linux VM. For offline preview: bash m2.sh --plan'
exec </dev/tty
plan
ip -br -4 a
ip route
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,LABEL
ss -lnt
host=$(hostname -s | tr '[:upper:]' '[:lower:]')
ask 'Local role (number or name)' "$host"
case ${REPLY,,} in
  1|isp) R=isp; steps='clock proxy' ;;
  2|hq-rtr) R=hq-rtr; steps='nat' ;;
  3|br-rtr) R=br-rtr; steps='clock nat' ;;
  4|hq-srv) R=hq-srv; steps='clock raid nfs apache' ;;
  5|br-srv) R=br-srv; steps='clock domain containers automation' ;;
  6|hq-cli) R=hq-cli; steps='clock mountclient client browser' ;;
  *) die 'Unknown role' ;;
esac
if [[ $host != "$R" ]]; then confirm "Hostname $host differs from $R"; fi
echo "Steps: $steps"
echo 'all = install | verify = inspect | or enter one step name'
case $R in
  br-srv) echo 'all runs clock domain containers. Run automation separately after HQ-CLI.'; default='clock domain containers' ;;
  hq-cli) echo 'collect = assemble reports | ssh = prepare Ansible target'; default=$steps ;;
  hq-srv) echo 'reports = refresh and share reports with sshuser'; default=$steps ;;
  *) default=$steps ;;
esac
ask 'Action' all
ACT=$REPLY
case $R:$ACT in
  *:all) JOBS=$default ;;
  *:verify|hq-cli:collect|hq-srv:reports|hq-cli:ssh) JOBS=$ACT ;;
  *) [[ $ACT =~ ^[a-z]+$ && " $steps " == *" $ACT "* ]] || die 'Unknown action'; JOBS=$ACT ;;
esac
has(){ [[ " $JOBS " == *" $1 "* ]]; }
if has clock && [[ $R != isp ]]; then
  candidate=$(dns docker)
  if [[ $R == br-* ]]; then candidate=$(dns web); fi
  if [[ $R == br-rtr ]]; then candidate=$(ip route show default | awk 'NR==1 && $2=="via"{print $3}'); fi
  addr "NTP source: reachable ISP interface, verify DNS hint" "$candidate"; NTP=$REPLY
fi
if has proxy; then
  addr 'HQ-RTR WAN on ISP-HQ'; HQWAN=$REPLY
  addr 'BR-RTR WAN on ISP-BR'; BRWAN=$REPLY
  [[ $HQWAN != "$BRWAN" ]] || die 'WAN addresses must differ'
  for target in "$HQWAN" "$BRWAN"; do
    route=$(ip -4 route get "$target")
    [[ $route != local* && $route != *' via '* ]] || die 'Expected directly connected WAN peer'
  done
  login 'HTTP user (check spelling)' Kozma; WEBLOGIN=$REPLY
  echo "web -> $HQWAN:8082 ($WEBLOGIN) | docker -> $BRWAN:8082"
fi
if has nat; then
  ask 'WAN interface to ISP' "$(ip route show default | awk 'NR==1{for(i=1;i<=NF;i++)if($i=="dev")print $(i+1)}')"
  IFACE=$REPLY
  [[ $IFACE =~ ^[a-zA-Z0-9._:-]+$ ]] || die Interface
  wlist=$(ip -o -4 addr show dev "$IFACE" scope global | awk -F'[ /]+' '{print $4}')
  ask 'Local WAN IPv4' "${wlist%%$'\n'*}"; WAN=$REPLY
  if ! validip "$WAN" || ! grep -Fxq "$WAN" <<<"$wlist"; then die "Not local"; fi
  addr "${R%-rtr}-srv LAN" "$(dns "${R%-rtr}-srv")"; SERVER=$REPLY
  [[ $(ip route get "$SERVER") != *" dev $IFACE "* && $(ip route get "$SERVER") != local* ]] || die 'Check LAN route'
  if [[ $R == hq-rtr ]]; then APP=80; SSH=2012; else APP=8082; SSH=2026; fi
  echo "$IFACE $WAN:8082 -> $SERVER:$APP | TCP $SSH -> $SERVER:$SSH"
fi
if has nfs; then
  echo 'Read ip -br -4 a on HQ-CLI. Include the real prefix.'
  ask "HQ-CLI IPv4/prefix (DNS hint: $(dns hq-cli))"
  NET=$(cidr "$REPLY") || die CIDR
  echo "NFS rw only for $NET"
fi
if has apache; then login 'webdb user' web2; DBUSER=$REPLY; echo "Apache :80 webdb $DBUSER"; fi
if has domain || has mountclient; then addr 'HQ-SRV LAN' "$(dns hq-srv)"; HQDNS=$REPLY; fi
if has client; then addr 'BR-SRV LAN' "$(dns br-srv)"; DC=$REPLY; fi
if has containers; then login 'testdb2 user' test2; TUSER=$REPLY; echo "site + db :8082 testdb2 $TUSER"; fi
if has automation; then
  HOSTS=(hq-srv hq-cli hq-rtr br-rtr)
  USERS=(sshuser sshuser net_admin net_admin)
  PORTS=(2012 22 22 22)
  IPS=()
  for i in 0 1 2 3; do
    h=${HOSTS[i]}
    addr "$h reachable management address" "$(dns "$h")"; IPS+=("$REPLY")
    login "$h SSH user" "${USERS[i]}"; USERS[i]=$REPLY
    num "$h SSH port" "${PORTS[i]}"; PORTS[i]=$REPLY
  done
  inventory
fi
if has ssh; then login 'Local HQ-CLI Ansible account' sshuser; CLIUSER=$REPLY; fi
echo "Host $host | role $R | jobs $JOBS"
if [[ $ACT != verify ]]; then confirm 'Apply on this VM?'; fi
mkdir -p "$S"
B=$(mktemp -d "$S/run.XXXXXXXX")
UPDATED=0
FAILED=0
trap 'echo "Failed at line $LINENO. Inspect current step. Backup: $B" >&2' ERR
if has proxy || has apache || has containers; then
  secret 'Assignment password for this application (hidden)'; PW=$REPLY
  [[ $PW =~ ^[a-zA-Z0-9@._+-]+$ ]] || die 'Unsupported application password characters'
fi
for job in $JOBS; do
  echo "== $R / $job =="
  case $job in
    ssh)
      pkg openssh-server python3
      if ! id "$CLIUSER" >/dev/null 2>&1; then useradd -m -s /bin/bash "$CLIUSER"; passwd "$CLIUSER"; fi
      systemctl enable --now sshd
      ss -lntp ;;
    reports) report; publish_reports ;;
    *) "$job" ;;
  esac
  echo "Completed: $job"
done
if [[ $ACT == all && ( $R == hq-srv || $R == hq-cli ) ]]; then
  report
  if [[ $R == hq-srv ]]; then publish_reports; fi
fi
if ((FAILED)); then die 'Incomplete reports. Read FAILED entries.'; fi
echo "Backup: $B | run again with action verify. No automatic reboot."
