#!/bin/sh
# Installs the Events Planning Plus server on a rented computer with Ubuntu 24.04 or Debian 13.
#   sh install-server.sh app.example.com
# The web address must already point here. Run it again at any time: it repairs the installation and keeps the data.
set -eu
umask 022
VERSION='2.3.0'
SHA256='fdf7830b8f7b7f3ff11a705fb5e2b3620913f590eccc3531eaab5f59c1d0f7ad'
FROM="${EPP_FROM:-https://raw.githubusercontent.com/DoLittleSirius/epp-updates/main}"
APP=/opt/events-planning-plus
DATA=/var/lib/events-planning-plus
MEMORY=/run/events-planning-plus
say() { printf '\n%s\n' "$*"; }
stop() { printf '\n%s\n' "$*" >&2; exit 1; }

HOST=$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')
case "$HOST" in ''|*[!a-z0-9.-]*|.*|*.|*..*|-*) stop 'Name the web address, for example: sh install-server.sh app.example.com' ;; *.*) ;; *) stop 'The web address needs a dot, for example app.example.com' ;; esac
[ "$(id -u)" = 0 ] || stop 'Run this as root, or put sudo in front.'
[ "$(uname -m)" = x86_64 ] || stop 'This needs a computer with an Intel or AMD processor (x86-64).'
command -v apt-get >/dev/null && command -v systemctl >/dev/null || stop 'This needs Ubuntu or Debian.'

say 'Installing the web server, the firewall and automatic security updates...'
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -qy ca-certificates curl caddy ufw unattended-upgrades
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades

say "Installing Events Planning Plus $VERSION..."
id epp >/dev/null 2>&1 || useradd --system --home-dir "$DATA" --shell /usr/sbin/nologin epp
install -d -o epp -g epp -m 750 "$APP"
install -d -o epp -g epp -m 700 "$DATA"
# An installation that has updated itself keeps its newer version.
have=$("$APP/epp-server" version 2>/dev/null || echo 0)
if [ "$(printf '%s\n%s\n' "$have" "$VERSION" | sort -V | tail -n 1)" != "$have" ]; then
  new=$(mktemp -d)
  curl -fsSL --retry 3 -o "$new/server.gz" "$FROM/epp-server-$VERSION.linux.gz"
  printf '%s  %s\n' "$SHA256" "$new/server.gz" | sha256sum -c - >/dev/null || stop 'The download is damaged or is not the right file. Nothing was installed.'
  gunzip -c "$new/server.gz" > "$new/server"
  install -o epp -g epp -m 750 "$new/server" "$APP/epp-server.new"
  mv -f "$APP/epp-server.new" "$APP/epp-server"
  rm -f "$new/server.gz" "$new/server"; rmdir "$new"
fi

# The key and the working memory never go to the disk.
if [ -n "$(swapon --noheadings --show 2>/dev/null || true)" ]; then
  swapoff -a
  sed -i.before-epp -E 's/^([^#].*[[:space:]]swap[[:space:]].*)$/# \1/' /etc/fstab
fi

cat > /etc/systemd/system/events-planning-plus.service <<EOF
[Unit]
Description=Events Planning Plus server
After=network-online.target
Wants=network-online.target

[Service]
User=epp
Group=epp
Environment=EPP_DATA=$DATA EPP_MEMORY=$MEMORY
ExecStart=$APP/epp-server run
Restart=always
RestartSec=5
RuntimeDirectory=events-planning-plus
RuntimeDirectoryMode=0700
RuntimeDirectoryPreserve=yes
UMask=0077
LimitCORE=0
LimitNOFILE=16384
MemorySwapMax=0
NoNewPrivileges=yes
CapabilityBoundingSet=
ProtectSystem=strict
ReadWritePaths=$DATA $APP
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectProc=invisible
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service

[Install]
WantedBy=multi-user.target
EOF

# Caddy gets and renews the certificate, and answers only for this one address. It keeps no list of visits.
[ -f /etc/caddy/Caddyfile ] && ! grep -q 'Events Planning Plus' /etc/caddy/Caddyfile && cp /etc/caddy/Caddyfile /etc/caddy/Caddyfile.before-epp
cat > /etc/caddy/Caddyfile <<EOF
# Events Planning Plus
{
	admin off
	servers {
		protocols h1 h2
	}
${EPP_TEST_CADDY:-}
}
$HOST {
	@files path *.wasm *.js *.css
	encode @files gzip
	header -Server
	header -Via
	reverse_proxy 127.0.0.1:8744
}
EOF

cat > /usr/local/sbin/epp <<EOF
#!/bin/sh
# Runs one of the server's own commands: epp new-phone <login>, epp new-unlock-password, epp restore <backup file>, epp version
cd /
exec runuser -u epp -- env EPP_DATA=$DATA EPP_MEMORY=$MEMORY $APP/epp-server "\$@"
EOF
chmod 755 /usr/local/sbin/epp

say 'Closing every door except the ones in use...'
for p in $(sshd -T 2>/dev/null | sed -n 's/^port //p'); do ufw allow "$p/tcp" >/dev/null; done
ufw allow OpenSSH >/dev/null 2>&1 || ufw allow 22/tcp >/dev/null
for p in 80 443 8743; do ufw allow "$p/tcp" >/dev/null; done
ufw --force enable >/dev/null

systemctl daemon-reload
systemctl enable -q events-planning-plus caddy
systemctl restart events-planning-plus caddy
sleep 2
systemctl is-active -q events-planning-plus || stop 'The server did not start. See: journalctl -u events-planning-plus'
systemctl is-active -q caddy || stop 'The web server did not start. See: journalctl -u caddy'
say "Ready. Open https://$HOST in your browser. If this is a new installation, have the server install password at hand."
