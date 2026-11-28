#!/bin/bash
set -e

WORKDIR="$HOME/dlna-iso/build"
rm -rf "$WORKDIR"
mkdir -p "$WORKDIR"
cd "$WORKDIR"

echo "=== 1. Configuring live-build ==="
mkdir -p auto config/package-lists config/hooks/live \
  config/includes.chroot/usr/local/bin \
  config/includes.chroot/usr/local/share/dlna-web \
  config/includes.chroot/etc/systemd/system \
  config/includes.chroot/etc/samba \
  config/includes.chroot/etc/profile.d

cat << 'CFG' > auto/config
#!/bin/sh
lb config noauto \
  --architecture amd64 \
  --distribution bookworm \
  --archive-areas "main contrib non-free-firmware" \
  --binary-images iso-hybrid \
  --bootloaders "grub-efi grub-pc" \
  --debian-installer none \
  --apt-recommends false \
  --memtest none \
  --win32-loader false \
  --iso-application "DLNA-BOX Appliance" \
  --iso-volume "DLNA-BOX" \
  "${@}"
CFG
chmod +x auto/config
lb config

echo "=== 2. Defining Minimal Appliance Packages ==="
cat << 'PKGS' > config/package-lists/appliance.list.chroot
linux-image-amd64
firmware-linux-free
firmware-misc-nonfree
firmware-realtek
systemd-sysv
grub-pc-bin
grub-efi-amd64-bin
efibootmgr
parted
gdisk
e2fsprogs
dosfstools
rsync
whiptail
zram-tools
nftables
isc-dhcp-client
avahi-daemon
samba
wsdd
minidlna
quota
python3
python3-minimal
ca-certificates
PKGS

echo "=== 3. Creating LAN-Lock Firewall (nftables) ==="
cat << 'NFT' > config/includes.chroot/etc/nftables.conf
#!/usr/sbin/nft -f
flush ruleset

table inet filter {
    chain input {
        type filter hook input priority 0; policy drop;
        iifname "lo" accept
        ct state established,related accept
        ip saddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } accept
        ip6 saddr { fe80::/10, fc00::/7 } accept
    }
    chain forward {
        type filter hook forward priority 0; policy drop;
    }
    chain output {
        type filter hook output priority 0; policy drop;
        oifname "lo" accept
        ct state established,related accept
        ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255/32 } accept
        ip6 daddr { fe80::/10, fc00::/7, ff00::/8 } accept
    }
}
NFT

echo "=== 4. Creating Zero-Config Samba & MiniDLNA Configs ==="
cat << 'SMB' > config/includes.chroot/etc/samba/smb.conf
[global]
   workgroup = WORKGROUP
   server string = DLNA Media Appliance
   netbios name = DLNA-BOX
   security = user
   map to guest = Bad User
   guest account = nobody
   obey pam restrictions = yes
   server min protocol = SMB2
   load printers = no
   printing = bsd
   printcap name = /dev/null
   disable spoolss = yes

[Media]
   comment = DLNA Media Storage
   path = /srv/media
   browseable = yes
   writable = yes
   guest ok = yes
   force user = nobody
   force group = nogroup
   create mask = 0775
   directory mask = 0775
SMB

cat << 'DLNA' > config/includes.chroot/etc/minidlna.conf
media_dir=/srv/media
db_dir=/var/cache/minidlna
log_dir=/var/log/minidlna
friendly_name=DLNA-BOX
inotify=yes
notify_interval=60
strict_dlna=no
DLNA

echo "=== 5. Creating Dormant Python Web GUI (Port 8080) ==="
cat << 'WEB' > config/includes.chroot/usr/local/share/dlna-web/server.py
#!/usr/bin/env python3
import http.server, socketserver, json, os, subprocess, hashlib, secrets

PORT = 8080
AUTH_FILE = "/etc/dlna-box-admin.json"
TIMEOUT_SECONDS = 300

HTML_PAGE = """<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>DLNA-BOX Settings</title>
<style>
  body { font-family: system-ui, sans-serif; max-width: 720px; margin: 2rem auto; padding: 0 1rem; background: #111827; color: #f3f4f6; }
  .card { background: #1f2937; padding: 1.5rem; border-radius: 8px; margin-bottom: 1.5rem; border: 1px solid #374151; }
  h1, h2 { margin-top: 0; color: #60a5fa; }
  input, button { padding: 0.5rem; margin: 0.25rem 0; border-radius: 4px; border: 1px solid #4b5563; background: #111827; color: #fff; }
  button { background: #2563eb; border: none; cursor: pointer; font-weight: 600; padding: 0.6rem 1rem; }
  button:hover { background: #1d4ed8; }
  .row { display: flex; gap: 0.5rem; flex-wrap: wrap; align-items: center; }
  .badge { background: #065f46; color: #a7f3d0; padding: 0.2rem 0.6rem; border-radius: 999px; font-size: 0.85rem; }
</style>
</head>
<body>
  <h1>DLNA-BOX Appliance <span class="badge">LAN-Locked</span></h1>
  <div id="app">Loading...</div>
<script>
async function api(path, data=null) {
  const opts = data ? { method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(data) } : {};
  const res = await fetch(path, opts);
  return res.json();
}
async function render() {
  const st = await api('/api/status');
  const app = document.getElementById('app');
  if (!st.configured) {
    app.innerHTML = `<div class="card"><h2>Create Master Admin Password</h2>
      <p>Out of the box, guest access is enabled. Set a master password to unlock optional user, quota, and schedule controls.</p>
      <input type="password" id="newpw" placeholder="New Master Password">
      <button onclick="setMaster()">Save Master Password</button></div>`;
    return;
  }
  if (!st.authenticated) {
    app.innerHTML = `<div class="card"><h2>Admin Login</h2>
      <input type="password" id="loginpw" placeholder="Master Password">
      <button onclick="login()">Unlock Settings</button></div>`;
    return;
  }
  app.innerHTML = `
    <div class="card">
      <h2>System & Storage Status</h2>
      <p><strong>Media Storage:</strong> ${st.disk}</p>
      <p><strong>Share Mode:</strong> ${st.guest ? 'Open Guest Mode (Anyone on LAN)' : 'Private User Logins'}</p>
      <div class="row">
        <button onclick="toggleGuest(${!st.guest})">Switch to ${st.guest ? 'Private User Mode' : 'Open Guest Mode'}</button>
        <button onclick="rescan()">Rescan DLNA Media</button>
      </div>
    </div>
    <div class="card">
      <h2>Add User & Storage Quota</h2>
      <div class="row">
        <input id="uname" placeholder="Username">
        <input id="upass" type="password" placeholder="Password">
        <input id="uquota" type="number" placeholder="Quota GB (0=unlimited)" style="width:180px">
        <button onclick="addUser()">Add / Update User</button>
      </div>
    </div>
    <div class="card">
      <h2>Time-of-Day Access Limit (PAM)</h2>
      <div class="row">
        <input id="tuser" placeholder="Username">
        <input id="tdays" placeholder="Days (Wk, SaSu, Al)" value="Al">
        <input id="thours" placeholder="Hours (0800-2100)" value="0800-2200">
        <button onclick="setTime()">Apply Schedule</button>
      </div>
    </div>`;
}
async function setMaster() { await api('/api/set_master', { password: document.getElementById('newpw').value }); render(); }
async function login() { const r = await api('/api/login', { password: document.getElementById('loginpw').value }); if (!r.ok) alert('Invalid password'); render(); }
async function toggleGuest(enable) { await api('/api/toggle_guest', { guest: enable }); render(); }
async function rescan() { await api('/api/rescan', {}); alert('MiniDLNA rescan triggered.'); }
async function addUser() {
  await api('/api/add_user', { username: document.getElementById('uname').value, password: document.getElementById('upass').value, quota_gb: parseInt(document.getElementById('uquota').value || '0') });
  alert('User updated.');
}
async function setTime() {
  await api('/api/set_time', { username: document.getElementById('tuser').value, days: document.getElementById('tdays').value, hours: document.getElementById('thours').value });
  alert('Schedule updated.');
}
render();
</script>
</body>
</html>"""

SESSION_TOKEN = None

def hash_pw(pw, salt):
    return hashlib.pbkdf2_hmac('sha256', pw.encode(), salt.encode(), 100000).hex()

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, format, *args): pass
    def send_json(self, obj):
        body = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def is_authed(self):
        cookie = self.headers.get("Cookie", "")
        return SESSION_TOKEN is not None and f"dlna_tok={SESSION_TOKEN}" in cookie

    def do_GET(self):
        if self.path == "/":
            body = HTML_PAGE.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif self.path == "/api/status":
            configured = os.path.exists(AUTH_FILE)
            df = subprocess.getoutput("df -h /srv/media | awk 'NR==2 {print $3 \" used of \" $2 \" (\" $5 \")\"}'")
            smb = open("/etc/samba/smb.conf").read()
            self.send_json({"configured": configured, "authenticated": self.is_authed(), "disk": df, "guest": "guest ok = yes" in smb})

    def do_POST(self):
        global SESSION_TOKEN
        length = int(self.headers.get("Content-Length", 0))
        data = json.loads(self.rfile.read(length) or "{}")

        if self.path == "/api/set_master" and not os.path.exists(AUTH_FILE):
            salt = secrets.token_hex(16)
            with open(AUTH_FILE, "w") as f:
                json.dump({"salt": salt, "hash": hash_pw(data["password"], salt)}, f)
            os.chmod(AUTH_FILE, 0o600)
            SESSION_TOKEN = secrets.token_hex(24)
            self.send_response(200)
            self.send_header("Set-Cookie", f"dlna_tok={SESSION_TOKEN}; HttpOnly; Path=/")
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"ok":true}')
            return

        if self.path == "/api/login" and os.path.exists(AUTH_FILE):
            cfg = json.load(open(AUTH_FILE))
            if hash_pw(data.get("password", ""), cfg["salt"]) == cfg["hash"]:
                SESSION_TOKEN = secrets.token_hex(24)
                self.send_response(200)
                self.send_header("Set-Cookie", f"dlna_tok={SESSION_TOKEN}; HttpOnly; Path=/")
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"ok":true}')
            else:
                self.send_json({"ok": False})
            return

        if not self.is_authed():
            self.send_json({"ok": False, "error": "unauthorized"})
            return

        if self.path == "/api/toggle_guest":
            if data["guest"]:
                subprocess.run(["sed", "-i", "s/guest ok = no/guest ok = yes/g; s/#force user = nobody/force user = nobody/g", "/etc/samba/smb.conf"])
                subprocess.run(["chmod", "-R", "0775", "/srv/media"])
                subprocess.run(["chown", "-R", "nobody:nogroup", "/srv/media"])
            else:
                subprocess.run(["sed", "-i", "s/guest ok = yes/guest ok = no/g; s/force user = nobody/#force user = nobody/g", "/etc/samba/smb.conf"])
                subprocess.run(["chmod", "1777", "/srv/media"])
            subprocess.run(["systemctl", "restart", "smbd"])
            self.send_json({"ok": True})

        elif self.path == "/api/rescan":
            subprocess.run(["minidlnad", "-R"])
            subprocess.run(["systemctl", "restart", "minidlna"])
            self.send_json({"ok": True})

        elif self.path == "/api/add_user":
            u = "".join(c for c in data["username"] if c.isalnum())
            p = data["password"]
            q = int(data.get("quota_gb", 0))
            if u and p:
                subprocess.run(["useradd", "-M", "-s", "/usr/sbin/nologin", u], stderr=subprocess.DEVNULL)
                proc = subprocess.Popen(["smbpasswd", "-a", "-s", u], stdin=subprocess.PIPE)
                proc.communicate(f"{p}\n{p}\n".encode())
                if q > 0:
                    kb = q * 1024 * 1024
                    subprocess.run(["setquota", "-u", u, str(kb), str(kb), "0", "0", "/srv/media"], stderr=subprocess.DEVNULL)
            self.send_json({"ok": True})

        elif self.path == "/api/set_time":
            u = "".join(c for c in data["username"] if c.isalnum())
            days = data.get("days", "Al")
            hours = data.get("hours", "0000-2400")
            if u:
                with open("/etc/security/time.conf", "a") as f:
                    f.write(f"*;*;{u};{days}{hours}\n")
                if "pam_time.so" not in open("/etc/pam.d/samba").read():
                    with open("/etc/pam.d/samba", "a") as f:
                        f.write("account required pam_time.so\n")
            self.send_json({"ok": True})

class ReusableTCPServer(socketserver.TCPServer):
    allow_reuse_address = True

if __name__ == "__main__":
    with ReusableTCPServer(("0.0.0.0", PORT), Handler) as httpd:
        httpd.timeout = TIMEOUT_SECONDS
        while True:
            httpd.handle_request()
WEB
chmod +x config/includes.chroot/usr/local/share/dlna-web/server.py

cat << 'SOCK' > config/includes.chroot/etc/systemd/system/dlna-web.socket
[Unit]
Description=Dormant Socket for DLNA-BOX Web GUI
[Socket]
ListenStream=8080
Accept=no
[Install]
WantedBy=sockets.target
SOCK

cat << 'SVC' > config/includes.chroot/etc/systemd/system/dlna-web.service
[Unit]
Description=DLNA-BOX Lightweight Web GUI
[Service]
Type=simple
ExecStart=/usr/bin/python3 /usr/local/share/dlna-web/server.py
StandardInput=socket
IdleTimeoutSec=300
SVC

echo "=== 6. Creating Interactive SSD/HDD Hardware Installer ==="
cat << 'INST' > config/includes.chroot/usr/local/bin/dlna-install
#!/bin/bash
set -e
[ "$(id -u)" -ne 0 ] && exec sudo "$0" "$@"

LIVE_DEV=$(lsblk -no PKNAME $(findmnt -n -o SOURCE /run/live/medium 2>/dev/null) 2>/dev/null || true)

MENU_ITEMS=()
while read -r NAME SIZE ROTA MODEL; do
  [ "$NAME" = "$LIVE_DEV" ] && continue
  if [[ "$NAME" == nvme* ]]; then DTYPE="NVMe SSD"
  elif [ "$ROTA" = "0" ]; then DTYPE="SATA SSD"
  else DTYPE="HDD"; fi
  MENU_ITEMS+=("/dev/$NAME" "$SIZE | $DTYPE | ${MODEL:-Generic Drive}")
done < <(lsblk -d -n -o NAME,SIZE,ROTA,MODEL -e 1,7,11)

[ ${#MENU_ITEMS[@]} -eq 0 ] && whiptail --msgbox "No internal target drives detected!" 10 50 && exit 1

OS_DISK=$(whiptail --title "Step 1: Select OS Drive" --menu "Choose the drive for the DLNA-BOX Operating System (SSD recommended):" 16 74 6 "${MENU_ITEMS[@]}" 3>&1 1>&2 2>&3) || exit 0

MEDIA_MENU=("SAME" "Use remaining space on $OS_DISK (Single-drive mode)")
for ((i=0; i<${#MENU_ITEMS[@]}; i+=2)); do
  [ "${MENU_ITEMS[$i]}" != "$OS_DISK" ] && MEDIA_MENU+=("${MENU_ITEMS[$i]}" "${MENU_ITEMS[$i+1]}")
done

MEDIA_DISK=$(whiptail --title "Step 2: Select Media Storage Drive" --menu "Choose the drive for your video/media library:" 16 74 6 "${MEDIA_MENU[@]}" 3>&1 1>&2 2>&3) || exit 0

CREATE_FOLDERS="yes"
whiptail --title "Step 3: Default Media Folders" --yesno "Pre-create standard folders (Movies, TV Shows, Music, Photos) on the media volume?" 10 65 || CREATE_FOLDERS="no"

whiptail --title "Confirm Installation" --yesno "OS Drive: $OS_DISK\nMedia Drive: $MEDIA_DISK\nPre-create Folders: $CREATE_FOLDERS\n\nWARNING: All data on selected target drive(s) will be erased!" 14 68 || exit 0

clear
echo "=== Partitioning & Installing DLNA-BOX ==="
OS_BASE=$(basename "$OS_DISK")
OS_ROTA=$(cat "/sys/block/$OS_BASE/queue/rotational")

wipefs -a "$OS_DISK"
parted -s "$OS_DISK" mklabel gpt
parted -s "$OS_DISK" mkpart ESP fat32 1MiB 257MiB
parted -s "$OS_DISK" set 1 esp on

if [ "$MEDIA_DISK" = "SAME" ]; then
  parted -s "$OS_DISK" mkpart primary ext4 257MiB 8257MiB
  parted -s "$OS_DISK" mkpart primary ext4 8257MiB 100%
  partprobe "$OS_DISK"; sleep 2
  [[ "$OS_DISK" == *nvme* ]] && P="p" || P=""
  EFI_PART="${OS_DISK}${P}1"; ROOT_PART="${OS_DISK}${P}2"; MEDIA_PART="${OS_DISK}${P}3"
else
  parted -s "$OS_DISK" mkpart primary ext4 257MiB 100%
  partprobe "$OS_DISK"
  [[ "$OS_DISK" == *nvme* ]] && P="p" || P=""
  EFI_PART="${OS_DISK}${P}1"; ROOT_PART="${OS_DISK}${P}2"

  MEDIA_BASE=$(basename "$MEDIA_DISK")
  MEDIA_ROTA=$(cat "/sys/block/$MEDIA_BASE/queue/rotational")
  wipefs -a "$MEDIA_DISK"
  parted -s "$MEDIA_DISK" mklabel gpt

  if [ "$OS_ROTA" = "0" ] && [ "$MEDIA_ROTA" = "1" ]; then
    parted -s "$MEDIA_DISK" mkpart primary linux-swap 1MiB 4097MiB
    parted -s "$MEDIA_DISK" mkpart primary ext4 4097MiB 100%
    partprobe "$MEDIA_DISK"; sleep 2
    [[ "$MEDIA_DISK" == *nvme* ]] && MP="p" || MP=""
    SWAP_PART="${MEDIA_DISK}${MP}1"; MEDIA_PART="${MEDIA_DISK}${MP}2"
    mkswap "$SWAP_PART"
  else
    parted -s "$MEDIA_DISK" mkpart primary ext4 1MiB 100%
    partprobe "$MEDIA_DISK"; sleep 2
    [[ "$MEDIA_DISK" == *nvme* ]] && MP="p" || MP=""
    MEDIA_PART="${MEDIA_DISK}${MP}1"
  fi
fi

mkfs.vfat -F32 "$EFI_PART"
mkfs.ext4 -F "$ROOT_PART"
mkfs.ext4 -F -O quota "$MEDIA_PART"

mkdir -p /mnt/target
mount "$ROOT_PART" /mnt/target
mkdir -p /mnt/target/boot/efi /mnt/target/srv/media
mount "$EFI_PART" /mnt/target/boot/efi
mount "$MEDIA_PART" /mnt/target/srv/media

echo "Copying appliance system files..."
rsync -aAX --exclude={"/dev/*","/proc/*","/sys/*","/tmp/*","/run/*","/mnt/*","/media/*","/lost+found","/lib/live/*"} / /mnt/target/

ROOT_UUID=$(blkid -s UUID -o value "$ROOT_PART")
EFI_UUID=$(blkid -s UUID -o value "$EFI_PART")
MEDIA_UUID=$(blkid -s UUID -o value "$MEDIA_PART")
ROOT_OPTS="defaults,noatime,nodiratime"
[ "$OS_ROTA" = "0" ] && ROOT_OPTS="${ROOT_OPTS},discard=async"

cat << FSTAB > /mnt/target/etc/fstab
UUID=$ROOT_UUID / ext4 $ROOT_OPTS 0 1
UUID=$EFI_UUID /boot/efi vfat umask=0077 0 1
UUID=$MEDIA_UUID /srv/media ext4 defaults,noatime,usrquota 0 2
tmpfs /tmp tmpfs defaults,noatime,nosuid,size=256M 0 0
tmpfs /var/log tmpfs defaults,noatime,nosuid,size=128M 0 0
FSTAB

[ -n "${SWAP_PART:-}" ] && echo "UUID=$(blkid -s UUID -o value "$SWAP_PART") none swap sw 0 0" >> /mnt/target/etc/fstab

if [ "$CREATE_FOLDERS" = "yes" ]; then
  mkdir -p "/mnt/target/srv/media/Movies" "/mnt/target/srv/media/TV Shows" "/mnt/target/srv/media/Music" "/mnt/target/srv/media/Photos"
fi
chown -R nobody:nogroup /mnt/target/srv/media
chmod -R 0775 /mnt/target/srv/media

for dir in /dev /dev/pts /proc /sys /run; do mount --bind "$dir" "/mnt/target$dir"; done
chroot /mnt/target grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=DLNA-BOX --removable || true
chroot /mnt/target grub-install --target=i386-pc "$OS_DISK" || true
chroot /mnt/target update-grub
for dir in /run /sys /proc /dev/pts /dev; do umount "/mnt/target$dir"; done

umount /mnt/target/srv/media /mnt/target/boot/efi /mnt/target
whiptail --msgbox "Installation Complete!\n\nRemove the USB drive and press OK to reboot into your DLNA-BOX appliance." 12 60
reboot
INST
chmod +x config/includes.chroot/usr/local/bin/dlna-install

echo "=== 7. Creating Live Boot Menu & Status Banner ==="
cat << 'PROF' > config/includes.chroot/etc/profile.d/dlna-welcome.sh
if [ -d /run/live/medium ] && [ "$(tty)" = "/dev/tty1" ]; then
  CHOICE=$(whiptail --title "DLNA-BOX Live & Installer" --menu "Welcome to DLNA-BOX. Choose an action:" 14 68 2 \
    "1" "Install DLNA-BOX to Internal SSD / HDD" \
    "2" "Run Live in RAM (Test Mode - No Disk Changes)" 3>&1 1>&2 2>&3) || true
  [ "$CHOICE" = "1" ] && sudo /usr/local/bin/dlna-install
fi

if [ "$(tty)" = "/dev/tty1" ]; then
  clear
  IP_ADDR=$(hostname -I | awk '{print $1}')
  echo "======================================================="
  echo "  DLNA-BOX APPLIANCE READY (LAN-LOCKED)"
  echo "======================================================="
  echo "  Network Share : \\\\DLNA-BOX\\Media (or \\\\${IP_ADDR:-169.254.x.x}\\Media)"
  echo "  DLNA Server   : DLNA-BOX"
  echo "  Optional GUI  : http://${IP_ADDR:-dlna-box.local}:8080"
  echo "  Internet/WAN  : BLOCKED (Local Subnet Only)"
  echo "======================================================="
fi
PROF

echo "=== 8. Configuring Chroot Build Hook ==="
cat << 'HOOK' > config/hooks/live/0100-appliance-setup.hook.chroot
#!/bin/bash
set -e
echo "DLNA-BOX" > /etc/hostname
sed -i 's/127.0.1.1.*/127.0.1.1\tDLNA-BOX/' /etc/hosts || echo "127.0.1.1 DLNA-BOX" >> /etc/hosts

systemctl enable nftables avahi-daemon smbd nmbd wsdd minidlna dlna-web.socket
echo -e "ALGO=zstd\nPERCENT=25" > /etc/default/zramswap
systemctl enable zramswap || true

cat << 'DHCP' > /etc/dhcp/dhclient-enter-hooks.d/no-default-route
unset new_routers
DHCP
chmod +x /etc/dhcp/dhclient-enter-hooks.d/no-default-route

mkdir -p /etc/systemd/system/getty@tty1.service.d
cat << 'AUTO' > /etc/systemd/system/getty@tty1.service.d/autologin.conf
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin root --noclear %I $TERM
AUTO

mkdir -p /srv/media
chown -R nobody:nogroup /srv/media
chmod -R 0775 /srv/media
HOOK
chmod +x config/hooks/live/0100-appliance-setup.hook.chroot

echo "=== 9. Building Hybrid ISO (This will take 5-10 minutes) ==="
sudo lb build

if [ -f live-image-amd64.hybrid.iso ]; then
  echo "SUCCESS! ISO built at: $WORKDIR/live-image-amd64.hybrid.iso"
else
  echo "Build failed. Check the output above."
  exit 1
fi
