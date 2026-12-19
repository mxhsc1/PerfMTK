#!/system/bin/sh
# Mounts PerfMTK's thermalbreakboostconfig.xml over the stock file in /vendor/etc.
# Same approach as powerhook-setup.sh: stage in /dev, copy the SELinux label of the target,
# mount, verify. Idempotent; safe to run at post-fs-data or live.
#
#   sh boostcfg-setup.sh mount     mount (default)
#   sh boostcfg-setup.sh umount    restore the stock file
#   sh boostcfg-setup.sh status    print whether the module file is active
#
# Opt out: BOOST_XML=off in config/ext.conf (applies on the next boot or next "mount").
MODDIR=${PERFMTK_MODDIR:-${0%/*}}

SRC="$MODDIR/thermalbreakboostconfig.xml"
DST="${PERFMTK_BOOST_DST:-/vendor/etc/thermalbreakboostconfig.xml}"
MOUNTS="${PERFMTK_MOUNTS:-/proc/mounts}"
STAGE_DIR="${PERFMTK_BOOST_STAGE:-/dev/.perfmtk_boost}"
STAGE="$STAGE_DIR/thermalbreakboostconfig.xml"
EXT_CONF="$MODDIR/config/ext.conf"
LOG="$MODDIR/config/boostcfg.log"

ACTION="${1:-mount}"

L() {
  mkdir -p "${LOG%/*}" 2>/dev/null
  echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
}

is_mounted() {
  grep -q " $DST " "$MOUNTS" 2>/dev/null
}

# True when the file at DST is the module's file (whoever mounted it).
is_ours() {
  [ -f "$SRC" ] && cmp -s "$SRC" "$DST" 2>/dev/null
}

boost_enabled() {
  local v=""
  [ -f "$EXT_CONF" ] && v=$(sed -n 's/^[[:space:]]*BOOST_XML=\(.*\)/\1/p' "$EXT_CONF" | tail -n 1 | tr -d '"'"'"' \r' | tr 'A-Z' 'a-z')
  case "$v" in
    off|0|false|no) return 1 ;;
  esac
  return 0
}

read_selinux_ctx() {
  local ctx
  ctx="$(stat -c '%C' "$1" 2>/dev/null)"
  case "$ctx" in
    u:object_r:*) echo "$ctx" ;;
    *) echo "$2" ;;
  esac
}

do_umount() {
  local tries=0
  # only touch mounts we made: our staged copy exists and DST is mounted over
  if [ -f "$STAGE" ]; then
    while is_mounted && [ "$tries" -lt 4 ]; do
      umount "$DST" 2>/dev/null || umount -l "$DST" 2>/dev/null || break
      tries=$((tries + 1))
    done
  fi
  rm -rf "$STAGE_DIR" 2>/dev/null
}

do_mount() {
  [ -f "$MODDIR/disable" ] && return 0
  [ -f "$SRC" ] || return 0
  if ! boost_enabled; then
    L "BOOST_XML=off: not mounting"
    return 0
  fi
  if [ ! -f "$DST" ]; then
    L "stock $DST does not exist, nothing to mount over"
    return 0
  fi
  if is_mounted; then
    if is_ours; then
      L "already active"
      return 0
    fi
    # an older mount of ours (previous version of the file): replace it
    if [ -f "$STAGE" ]; then
      do_umount
    else
      L "$DST is already mounted over by something else, leaving it alone"
      return 0
    fi
  fi

  mkdir -p "$STAGE_DIR" 2>/dev/null || return 1
  chmod 0755 "$STAGE_DIR" 2>/dev/null
  cp -f "$SRC" "$STAGE" || { L "could not stage $SRC"; return 1; }
  chmod 0644 "$STAGE" 2>/dev/null
  # without the stock label vendor daemons may be denied access, so never mount unlabeled
  if ! chcon "$(read_selinux_ctx "$DST" "u:object_r:vendor_configs_file:s0")" "$STAGE" 2>/dev/null; then
    L "could not set the SELinux label, NOT mounting"
    rm -rf "$STAGE_DIR" 2>/dev/null
    return 1
  fi
  if mount --bind "$STAGE" "$DST" 2>/dev/null; then
    if cmp -s "$SRC" "$DST"; then
      L "mounted $SRC -> $DST"
    else
      L "mounted, but $DST does not match the module file"
    fi
  else
    L "bind mount failed"
    rm -rf "$STAGE_DIR" 2>/dev/null
    return 1
  fi
  return 0
}

case "$ACTION" in
  mount) do_mount ;;
  umount|unmount) do_umount ;;
  status)
    if is_ours; then echo "active: $DST is the PerfMTK boost config"
    else echo "not active: $DST is the stock file"; fi
    ;;
  *) echo "usage: $0 mount|umount|status" >&2; exit 2 ;;
esac
exit 0
