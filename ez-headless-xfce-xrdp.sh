#!/bin/bash
# ez-headless-xfce-xrdp.sh
# Headless Debian -> XFCE desktop over xrdp (RDP on 3389).
#
# Works on both current Debian releases (bookworm, trixie, ...) and EOL releases
# that have been moved to archive.debian.org (bullseye on UCGs, buster, ...).
# Also repairs boxes where an earlier version of this script wrongly pointed a
# current release at archive.debian.org.
set -euo pipefail
shopt -s nullglob

CODENAME="$(. /etc/os-release && echo "$VERSION_CODENAME")"
BACKUP_DIR="/root/apt-sources-backup/$(date +%Y%m%d-%H%M%S)"

# ---------------------------------------------------------------------------
# Collect APT source files that actually exist
# ---------------------------------------------------------------------------
SRCS=()
for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
  if [ -f "$f" ]; then SRCS+=("$f"); fi
done
if [ "${#SRCS[@]}" -eq 0 ]; then
  echo "No APT source files found in /etc/apt." >&2
  exit 1
fi

mkdir -p "$BACKUP_DIR"
cp -a --parents "${SRCS[@]}" "$BACKUP_DIR"/
echo "APT sources backed up to $BACKUP_DIR"

# ---------------------------------------------------------------------------
# Is this release still on the live mirrors, or only on the archive?
# Current = main AND security both exist on deb.debian.org.
# ---------------------------------------------------------------------------
url_ok() { curl -fsIL --max-time 20 -o /dev/null "$1"; }

if url_ok "https://deb.debian.org/debian/dists/${CODENAME}/Release" &&
   url_ok "https://deb.debian.org/debian-security/dists/${CODENAME}-security/Release"; then
  MODE=current
elif url_ok "https://archive.debian.org/debian/dists/${CODENAME}/Release"; then
  MODE=archived
else
  echo "Debian '${CODENAME}' not found on deb.debian.org or archive.debian.org." >&2
  echo "Check DNS / outbound HTTPS from this box. Sources were NOT changed." >&2
  exit 1
fi

if [ "$MODE" = current ]; then
  # -------------------------------------------------------------------------
  # Current release: use the normal mirrors. Undo any archive rewrite left by
  # an earlier version of this script.
  # -------------------------------------------------------------------------
  echo "Debian ${CODENAME} is a current release - using deb.debian.org."

  for f in "${SRCS[@]}"; do
    baks=("$f".bak-*)                       # old script's backups, oldest first
    if [ "${#baks[@]}" -gt 0 ] && ! cmp -s "$f" "${baks[0]}"; then
      cp -a "${baks[0]}" "$f"
      echo "Restored $f from ${baks[0]}"
    fi
  done

  # Files with no old backup but still pointing at the archive: reverse the rewrite
  sed -i -E \
    -e 's#https?://archive\.debian\.org/debian-security#https://deb.debian.org/debian-security#g' \
    -e 's#https?://archive\.debian\.org/debian([[:space:]/]|$)#https://deb.debian.org/debian\1#g' \
    "${SRCS[@]}"

  # Move the old script's .bak-* files out of /etc/apt (apt warns about them)
  old_baks=(/etc/apt/sources.list.bak-* /etc/apt/sources.list.d/*.bak-*)
  if [ "${#old_baks[@]}" -gt 0 ]; then
    mkdir -p "$BACKUP_DIR/old-bak-files"
    mv "${old_baks[@]}" "$BACKUP_DIR/old-bak-files/"
  fi

  rm -f /etc/apt/apt.conf.d/99no-check-valid-until

else
  # -------------------------------------------------------------------------
  # EOL release: repoint to archive.debian.org (proven on bullseye UCGs)
  # -------------------------------------------------------------------------
  echo "Debian ${CODENAME} is EOL - repointing APT to archive.debian.org."

  # Main pool -> archive
  sed -i -e 's|https\?://deb\.debian\.org/debian|https://archive.debian.org/debian|g' \
         -e 's|https\?://ftp\.[a-z]*\.debian\.org/debian|https://archive.debian.org/debian|g' \
         "${SRCS[@]}"

  # Security + -updates don't exist on the archive for these releases. Comment them out.
  sed -i -e 's|^\([[:space:]]*deb.*security\.debian\.org.*\)$|# \1|' \
         -e 's|^\([[:space:]]*deb.*debian-security.*\)$|# \1|' \
         -e "s|^\([[:space:]]*deb.*${CODENAME}-updates.*\)$|# \1|" \
         "${SRCS[@]}"

  echo 'Acquire::Check-Valid-Until "false";' > /etc/apt/apt.conf.d/99no-check-valid-until
fi

# ---------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------
rm -rf /var/lib/apt/lists/*
apt-get update

apt_install() {
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
    -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
    xrdp xfce4 sakura firefox-esr dbus-x11
}

# A package's setup step (e.g. xrdp starting its service mid-install) can fail
# once on the first pass and succeed on retry. Finish setup and retry once.
if ! apt_install; then
  echo "Package setup hit an error - finishing configuration and retrying once..."
  DEBIAN_FRONTEND=noninteractive dpkg --configure -a \
    --force-confdef --force-confold
  apt_install
fi

# xrdp needs to read the snakeoil TLS key
if getent group ssl-cert >/dev/null && id xrdp >/dev/null 2>&1; then
  usermod -aG ssl-cert xrdp
fi

# ---------------------------------------------------------------------------
# Session: start XFCE directly. Debian's startwm.sh has TWO Xsession lines
# ("test -x ... && exec /etc/X11/Xsession" and "exec /bin/sh /etc/X11/Xsession");
# comment out both, then make sure "exec startxfce4" is the last line.
# ---------------------------------------------------------------------------
STARTWM=/etc/xrdp/startwm.sh
sed -i -E '/^[^#]*Xsession/ s/^/# /' "$STARTWM"
grep -qx 'exec startxfce4' "$STARTWM" || echo 'exec startxfce4' >> "$STARTWM"

systemctl enable xrdp
systemctl restart xrdp

echo
echo "Setup complete. RDP on 3389 -> $(hostname -I | awk '{print $1}')"
