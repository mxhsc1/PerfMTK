#!/system/bin/sh
# PerfMTK extras service: Increased Touch Response, Max Touch Response and Network tweaks.
#
# The foreground app and the active profile are NOT detected here. They come from the perfmtkd
# telemetry (`perfmtk --stream-json`: "current_app", "active_profile", "screen_on"), which is fed by
# PerfMTK-Hook (LSPosed) or the daemon's own fallback engines.
#
# Increased Touch Response (per profile: [TOUCH] INCREASED_TOUCH, per app: inctouch=on)
#   touchfeature HAL modes 0-7 (INC_TOUCH_MODES) and the touch IC report rate (480 Hz).
#   Baseline (INC_TOUCH_DEFAULTS, IC 240 Hz) is written when the feature goes off.
# Max Touch Response (per profile: [TOUCH] MAX_TOUCH, per app: maxtouch=on)
#   touchfeature HAL switch 10002 (Game Turbo touch switch). Reset when the feature goes off.
# While a touch feature is on, the written values are read back every TOUCH_VERIFY_SEC seconds and
# written again when something else changed them.
# Network tweaks (ext.conf: NETWORK_TWEAKS=on|off)
#   While on, the low-latency "game" sysctl preset is applied in games (performance profile or an app
#   with a touch response directive); the values the phone had before are restored otherwise.
#
# Usage: sh perfmtk-ext.sh          run the service (started by service.sh)
#        sh perfmtk-ext.sh status   print the current touch / network state
#
# !! DO NOT touch /sys/class/touch/touch_dev/touch_doze_analysis
#    Writing 0 there makes the IC run at ~230Hz until reboot, despite returning EXIT:0.
# !! DO NOT unbind goodix_ts.0 at runtime
#    goodix_core is a dependency of mediatek_drm; unbinding crashes the device.

MODDIR=${PERFMTK_MODDIR:-${0%/*}}
CONFDIR=$MODDIR/config
EXT_CONF=$CONFDIR/ext.conf
LOGF=$CONFDIR/ext.log
PROFILES_DIR=$CONFDIR/profiles
APPS_CONF=$CONFDIR/app_profiles.conf
[ -f "$APPS_CONF" ] || APPS_CONF=/data/local/app_profiles.conf
BIN=$MODDIR/system/bin/perfmtk
RUN=${PERFMTK_RUN:-/dev}
FIFO=$RUN/.perfmtk_ext.fifo
STAMP=$RUN/.perfmtk_ext.stamp
MARK=$RUN/.perfmtk_ext.active
PIDF=$RUN/.perfmtk_ext.pid
NET_ORIG=$RUN/.perfmtk_ext.net_orig
SYS=${PERFMTK_SYS:-/proc/sys}
HAL=vendor.xiaomi.hw.touchfeature.ITouchFeature/default

_cr=$(printf '\r')
_nl='
'

# ---------------------------------------------------------------- config

set_defaults() {
  # network
  NETWORK_TWEAKS=off
  # telemetry sample interval in ms
  POLL_MS=1000
  # touchfeature HAL transaction codes: get (display, mode), set (display, mode, value), reset (display, mode)
  TOUCH_GET_CODE=1
  TOUCH_SET_CODE=9
  TOUCH_DISPLAY=0
  # seconds between read-backs while a touch feature is on (0 = write once, never read)
  TOUCH_VERIFY_SEC=3
  # Increased Touch Response
  INC_TOUCH_MODES="0:1 1:1 2:4 3:2 4:2 5:2 6:1 7:2"
  INC_TOUCH_DEFAULTS="0:0 1:0 2:3 3:2 4:2 5:2 6:1 7:2"
  # Goodix GT9916R: the node is an on/off switch, 0 gives 240HZ and any other value gives 480HZ
  INC_TOUCH_IC_NODE=/sys/devices/platform/goodix_ts.0/switch_report_rate
  INC_TOUCH_IC_ON=480
  INC_TOUCH_IC_OFF=240
  # Max Touch Response: Game Turbo touch switch. It can not be read back, so it is sent again every
  # MAX_TOUCH_KEEPALIVE_SEC seconds (0 = never). Reset code 7 is the call Game Turbo sends when the
  # switch goes off (empty = write MAX_TOUCH_DEFAULT instead).
  MAX_TOUCH_ID=10002
  MAX_TOUCH_VALUE=1
  MAX_TOUCH_RESET_CODE=7
  MAX_TOUCH_DEFAULT=0
  MAX_TOUCH_KEEPALIVE_SEC=30
}

num() {
  case $1 in
    ''|*[!0-9]*) echo "$2" ;;
    *) echo "$1" ;;
  esac
}

load_ext_conf() {
  set_defaults
  [ -f "$EXT_CONF" ] && . "$EXT_CONF" 2>/dev/null
  case $NETWORK_TWEAKS in
    on|On|ON|1|true|True|TRUE) NETWORK_TWEAKS=on ;;
    *) NETWORK_TWEAKS=off ;;
  esac
  POLL_MS=$(num "$POLL_MS" 1000)
  [ "$POLL_MS" -ge 250 ] || POLL_MS=250
  TOUCH_GET_CODE=$(num "$TOUCH_GET_CODE" 1)
  TOUCH_SET_CODE=$(num "$TOUCH_SET_CODE" 9)
  TOUCH_DISPLAY=$(num "$TOUCH_DISPLAY" 0)
  TOUCH_VERIFY_SEC=$(num "$TOUCH_VERIFY_SEC" 3)
  INC_TOUCH_IC_ON=$(num "$INC_TOUCH_IC_ON" 480)
  INC_TOUCH_IC_OFF=$(num "$INC_TOUCH_IC_OFF" 240)
  MAX_TOUCH_ID=$(num "$MAX_TOUCH_ID" 10002)
  MAX_TOUCH_VALUE=$(num "$MAX_TOUCH_VALUE" 1)
  MAX_TOUCH_RESET_CODE=$(num "$MAX_TOUCH_RESET_CODE" "")
  MAX_TOUCH_DEFAULT=$(num "$MAX_TOUCH_DEFAULT" 0)
  MAX_TOUCH_KEEPALIVE_SEC=$(num "$MAX_TOUCH_KEEPALIVE_SEC" 30)
  VERIFY_TICKS=$(( (TOUCH_VERIFY_SEC * 1000 + POLL_MS - 1) / POLL_MS ))
  KEEP_TICKS=$(( (MAX_TOUCH_KEEPALIVE_SEC * 1000 + POLL_MS - 1) / POLL_MS ))
}

# ext.conf only holds what you change; the first run writes a commented template
ensure_ext_conf() {
  [ -f "$EXT_CONF" ] && return 0
  mkdir -p "$CONFDIR" 2>/dev/null
  cat > "$EXT_CONF" <<'CFG'
# PerfMTK extras (perfmtk-ext.sh). NETWORK_TWEAKS is switched by PerfMTK Manager (Settings > Networking).
# Everything else is optional; the values below are the built-in defaults for a POCO X6 Pro.
NETWORK_TWEAKS=off
# BOOST_XML=off stops thermalbreakboostconfig.xml from being mounted at boot (boostcfg-setup.sh)
#BOOST_XML=on
#TOUCH_VERIFY_SEC=3
#INC_TOUCH_MODES="0:1 1:1 2:4 3:2 4:2 5:2 6:1 7:2"
#INC_TOUCH_DEFAULTS="0:0 1:0 2:3 3:2 4:2 5:2 6:1 7:2"
#INC_TOUCH_IC_NODE=/sys/devices/platform/goodix_ts.0/switch_report_rate
#INC_TOUCH_IC_ON=480
#INC_TOUCH_IC_OFF=240
#MAX_TOUCH_ID=10002
#MAX_TOUCH_VALUE=1
#MAX_TOUCH_RESET_CODE=7
#MAX_TOUCH_KEEPALIVE_SEC=30
CFG
}

# ---------------------------------------------------------------- log

_LOGN=0
L() {
  _LOGN=$((_LOGN + 1))
  if [ $((_LOGN % 20)) -eq 1 ] && [ -f "$LOGF" ]; then
    _sz=$(( $(wc -c < "$LOGF" 2>/dev/null) + 0 ))
    [ "$_sz" -gt 262144 ] && mv -f "$LOGF" "$LOGF.old"
  fi
  echo "$(date '+%m-%d %H:%M:%S' 2>/dev/null </dev/null) $*" >> "$LOGF"
}

# ---------------------------------------------------------------- parsing helpers

# jget <json text> <key>  ->  JV = value without quotes; returns 1 when the key is missing
jget() {
  JV=""
  _jp="\"$2\":"
  case $1 in *"$_jp"*) ;; *) return 1 ;; esac
  JV=${1#*"$_jp"}
  JV=${JV#"${JV%%[![:space:]]*}"}
  case $JV in
    \"*) JV=${JV#\"}; JV=${JV%%\"*} ;;
    *) JV=${JV%%[,\}]*}; JV=${JV%%[[:space:]]*} ;;
  esac
  return 0
}

is_true() {
  case $1 in
    1|on|On|ON|true|True|TRUE|yes|game) return 0 ;;
  esac
  return 1
}

# app_line <pkg>  ->  AL = "profile;key=value;..." of that package in app_profiles.conf
app_line() {
  AL=""
  [ -n "$1" ] && [ -f "$APPS_CONF" ] || return 1
  _pre="$1="
  while IFS= read -r _l || [ -n "$_l" ]; do
    case $_l in
      "$_pre"*) AL=${_l#*=}; AL=${AL%"$_cr"}; return 0 ;;
    esac
  done < "$APPS_CONF"
  return 1
}

# dir_on "<key> <key> ..."  ->  0 when one of the keys has an "on" value in AL
dir_on() {
  _keys=$1
  _o=$IFS
  IFS=';'
  set -f
  set -- $AL
  set +f
  IFS=$_o
  [ $# -gt 0 ] || return 1
  shift
  for _d in "$@"; do
    _k=${_d%%=*}
    _v=${_d#*=}
    case " $_keys " in
      *" $_k "*) is_true "$_v" && return 0 ;;
    esac
  done
  return 1
}

# profile_touch <profile>  ->  P_INC / P_MAX / PCONF from the [TOUCH] section of the profile file.
# GAME_MODE is the old name of INCREASED_TOUCH and only counts when INCREASED_TOUCH is missing.
profile_touch() {
  P_INC=0
  P_MAX=0
  PCONF=""
  [ -n "$1" ] || return 1
  _f=$PROFILES_DIR/$1.conf
  [ -f "$_f" ] || _f=$CONFDIR/$1.conf
  [ -f "$_f" ] || return 1
  PCONF=$_f
  _sec=""
  _inc_seen=0
  _legacy=0
  while IFS= read -r _l || [ -n "$_l" ]; do
    _l=${_l%"$_cr"}
    case $_l in
      '['*']'*) _sec=${_l%%]*}; _sec=${_sec#[}; continue ;;
    esac
    [ "$_sec" = TOUCH ] || continue
    _v=${_l#*=}
    _v=${_v#\"}
    _v=${_v%\"}
    case $_l in
      INCREASED_TOUCH=*) _inc_seen=1; is_true "$_v" && P_INC=1 ;;
      GAME_MODE=*) is_true "$_v" && _legacy=1 ;;
      MAX_TOUCH=*) is_true "$_v" && P_MAX=1 ;;
    esac
  done < "$_f"
  [ "$_inc_seen" = 0 ] && [ "$_legacy" = 1 ] && P_INC=1
  return 0
}

# ---------------------------------------------------------------- touchfeature HAL

HAL_OK=-1
hal_present() {
  if [ "$HAL_OK" = -1 ]; then
    case $(service check "$HAL" 2>/dev/null </dev/null) in
      *": found"*) HAL_OK=1 ;;
      *) HAL_OK=0; L "touchfeature HAL not found: HAL modes and switch are skipped" ;;
    esac
  fi
  [ "$HAL_OK" = 1 ]
}

# hal_get <id>  ->  HV = current value; returns 1 when it can not be read.
# Reply is "Parcel( [0xOFF:] <status> <value> ... 'ascii')": the first 8-hex word is the status (must
# be 0), the second one the value. -1 (ffffffff) = the HAL has no value for this id.
hal_get() {
  HV=""
  _ho=$(service call "$HAL" "$TOUCH_GET_CODE" i32 "$TOUCH_DISPLAY" i32 "$1" 2>/dev/null </dev/null) || return 1
  _ho=${_ho#*Parcel\(}
  _hq="'"
  _ho=${_ho%%"$_hq"*}
  _hn=0
  for _hw in $_ho; do
    case $_hw in 0x*|*[!0-9a-fA-F]*) continue ;; esac
    [ "${#_hw}" = 8 ] || continue
    if [ "$_hn" = 0 ]; then
      [ "$_hw" = 00000000 ] || return 1
      _hn=1
    else
      HV=$((0x$_hw))
      [ "$HV" -gt 2147483647 ] && HV=$((HV - 4294967296))
      [ "$HV" -ge 0 ] && return 0
      HV=""
      return 1
    fi
  done
  return 1
}

hal_set() {
  service call "$HAL" "$TOUCH_SET_CODE" i32 "$TOUCH_DISPLAY" i32 "$1" i32 "$2" >/dev/null 2>&1 </dev/null
}

hal_reset() {
  [ -n "$MAX_TOUCH_RESET_CODE" ] || return 1
  service call "$HAL" "$MAX_TOUCH_RESET_CODE" i32 "$TOUCH_DISPLAY" i32 "$1" >/dev/null 2>&1 </dev/null
}

# ---------------------------------------------------------------- Increased Touch Response

IC_SNAP=""
ic_write() {
  [ -e "$INC_TOUCH_IC_NODE" ] || return 1
  case $1 in
    240) _w=0 ;;
    *) _w=$1 ;;
  esac
  echo "$_w" > "$INC_TOUCH_IC_NODE" 2>/dev/null
}

ic_snap() {
  IC_SNAP=""
  [ -r "$INC_TOUCH_IC_NODE" ] && read -r IC_SNAP < "$INC_TOUCH_IC_NODE" 2>/dev/null
}

# inc_apply on|off
inc_apply() {
  if [ "$1" = on ]; then
    _modes=$INC_TOUCH_MODES
    _ic=$INC_TOUCH_IC_ON
  else
    _modes=$INC_TOUCH_DEFAULTS
    _ic=$INC_TOUCH_IC_OFF
  fi
  if hal_present; then
    for _p in $_modes; do
      _m=${_p%%:*}
      _v=${_p##*:}
      case $_m in ''|*[!0-9]*) continue ;; esac
      case $_v in ''|*[!0-9]*) continue ;; esac
      hal_set "$_m" "$_v"
    done
  fi
  ic_write "$_ic"
  IC_SNAP=""
  [ "$1" = on ] && ic_snap
}

VERIFY_HAL=1
inc_drift=0
# inc_verify: read the modes and the IC node, write again what changed
inc_verify() {
  _drift=""
  if [ "$VERIFY_HAL" = 1 ] && hal_present; then
    _rd=0
    _bad=""
    for _p in $INC_TOUCH_MODES; do
      _m=${_p%%:*}
      _v=${_p##*:}
      case $_m in ''|*[!0-9]*) continue ;; esac
      case $_v in ''|*[!0-9]*) continue ;; esac
      if hal_get "$_m"; then
        _rd=$((_rd + 1))
        if [ "$HV" != "$_v" ]; then
          _bad="$_bad $_m:$_v"
          _drift="$_drift mode$_m=$HV->$_v"
        fi
      else
        _bad="$_bad $_m:$_v"
        _drift="$_drift mode$_m=unset->$_v"
      fi
    done
    if [ "$_rd" = 0 ]; then
      # nothing readable at all: wrong get code or no such HAL, writing blindly every check would only spam
      VERIFY_HAL=0
      _drift=""
      L "HAL modes can not be read (get code $TOUCH_GET_CODE), read-back check is off for the HAL"
    else
      for _p in $_bad; do hal_set "${_p%%:*}" "${_p##*:}"; done
    fi
  fi
  if [ -n "$IC_SNAP" ] && [ -r "$INC_TOUCH_IC_NODE" ]; then
    _c=""
    read -r _c < "$INC_TOUCH_IC_NODE" 2>/dev/null
    if [ "$_c" != "$IC_SNAP" ]; then
      _drift="$_drift ic=$_c->$IC_SNAP"
      ic_write "$INC_TOUCH_IC_ON"
      ic_snap
    fi
  fi
  if [ -n "$_drift" ]; then
    inc_drift=$((inc_drift + 1))
    if [ "$inc_drift" -le 20 ] || [ $((inc_drift % 100)) -eq 0 ]; then
      L "touch values changed by something else, written again (#$inc_drift):$_drift"
    fi
    # whatever reset the modes probably reset the Game Turbo switch too
    [ "$max_on" = 1 ] && max_apply on
  fi
}

# ---------------------------------------------------------------- Max Touch Response

# max_apply on|off
max_apply() {
  hal_present || return 0
  if [ "$1" = on ]; then
    hal_set "$MAX_TOUCH_ID" "$MAX_TOUCH_VALUE"
  elif [ -n "$MAX_TOUCH_RESET_CODE" ]; then
    hal_reset "$MAX_TOUCH_ID"
  else
    hal_set "$MAX_TOUCH_ID" "$MAX_TOUCH_DEFAULT"
  fi
}

# ---------------------------------------------------------------- Network tweaks

# the 25 sysctl values of the low-latency "game" preset (copied from HyperEnhanced / PingPimp)
NET_GAME_TABLE='net/core/netdev_max_backlog=1000
net/core/netdev_budget=6000
net/core/netdev_budget_usecs=2000
net/core/rmem_default=131072
net/core/rmem_max=524288
net/core/wmem_default=131072
net/core/wmem_max=524288
net/ipv4/tcp_slow_start_after_idle=0
net/ipv4/tcp_moderate_rcvbuf=1
net/ipv4/tcp_mtu_probing=1
net/ipv4/tcp_rfc1337=1
net/ipv4/tcp_fastopen=3
net/ipv4/tcp_reordering=5
net/ipv4/tcp_ecn=0
net/ipv4/tcp_tw_reuse=1
net/ipv4/tcp_syn_retries=2
net/ipv4/tcp_rmem=4096 87380 2097152
net/ipv4/tcp_wmem=4096 16384 1048576
net/ipv4/tcp_mem=8192 16384 24576
net/ipv4/udp_rmem_min=32768
net/ipv4/udp_wmem_min=32768
net/ipv4/tcp_notsent_lowat=131072
net/ipv4/tcp_max_reordering=100
net/ipv4/tcp_adv_win_scale=1
net/ipv4/tcp_fin_timeout=10'

# the kernel prints tcp_rmem and friends with tabs: collapse whitespace so values compare
norm_v() {
  _nv=""
  for _w in $1; do _nv="$_nv $_w"; done
  _nv=${_nv# }
}

# wr <file> <value>: write only when different
wr() {
  [ -w "$1" ] || return 1
  _c=""
  read -r _c < "$1" 2>/dev/null
  norm_v "$_c"
  [ "$_nv" = "$2" ] && return 0
  echo "$2" > "$1" 2>/dev/null
}

# what the phone had before the first write of this boot (the module's own post-fs-data values included)
net_snapshot() {
  [ -f "$NET_ORIG" ] && return 0
  : > "$NET_ORIG.tmp"
  _o=$IFS; IFS=$_nl; set -f
  for _kv in $NET_GAME_TABLE; do
    _k=${_kv%%=*}
    _v=""
    read -r _v < "$SYS/$_k" 2>/dev/null || continue
    norm_v "$_v"
    echo "$_k=$_nv" >> "$NET_ORIG.tmp"
  done
  set +f; IFS=$_o
  mv -f "$NET_ORIG.tmp" "$NET_ORIG"
}

net_apply() {
  net_snapshot
  _o=$IFS; IFS=$_nl; set -f
  for _kv in $NET_GAME_TABLE; do
    wr "$SYS/${_kv%%=*}" "${_kv#*=}"
  done
  set +f; IFS=$_o
}

net_restore() {
  [ -f "$NET_ORIG" ] || return 0
  _o=$IFS; IFS=$_nl; set -f
  for _kv in $(cat "$NET_ORIG" 2>/dev/null </dev/null); do
    wr "$SYS/${_kv%%=*}" "${_kv#*=}"
  done
  set +f; IFS=$_o
  # the next game session takes a fresh snapshot (the profile may have changed values in between)
  rm -f "$NET_ORIG"
}

# two watched values: true while they still hold what net_apply wrote
net_state_ok() {
  _b=""; _r=""
  read -r _b < "$SYS/net/core/netdev_max_backlog" 2>/dev/null
  read -r _r < "$SYS/net/ipv4/tcp_rmem" 2>/dev/null
  norm_v "$_b"; _b=$_nv
  norm_v "$_r"; _r=$_nv
  [ "$_b" = 1000 ] && [ "$_r" = "4096 87380 2097152" ]
}

net_hold=0
net_drift=0
net_verify() {
  net_state_ok && { net_hold=0; return 0; }
  if [ "$net_hold" -gt 0 ]; then
    net_hold=$((net_hold - 1))
    return 0
  fi
  net_drift=$((net_drift + 1))
  [ "$net_drift" -le 10 ] && L "network values changed by something else, written again (#$net_drift)"
  net_apply
  # the values do not stay (clamped by the kernel, or a second writer): wait before the next try
  net_state_ok || net_hold=30
}

# ---------------------------------------------------------------- state machine

NAPP=""
NPROF=""
NSCR=true
W_INC=0
W_MAX=0
W_GAME=0
inc_on=0
max_on=0
net_on=0
LAST_KEY=""
tick=0
SPID=""

decide() {
  W_INC=0
  W_MAX=0
  W_GAME=0
  P_INC=0
  P_MAX=0
  [ "$NSCR" = false ] && return 0
  A_INC=0
  A_MAX=0
  if app_line "$NAPP"; then
    dir_on "inctouch touch touch_boost" && A_INC=1
    dir_on "maxtouch" && A_MAX=1
  fi
  profile_touch "$NPROF"
  if [ "$A_INC" = 1 ] || [ "$P_INC" = 1 ]; then W_INC=1; fi
  if [ "$A_MAX" = 1 ] || [ "$P_MAX" = 1 ]; then W_MAX=1; fi
  case $NPROF in [Pp]erformance) W_GAME=1 ;; esac
  if [ "$A_INC" = 1 ] || [ "$A_MAX" = 1 ]; then W_GAME=1; fi
}

write_mark() {
  if [ "$inc_on" = 1 ] || [ "$max_on" = 1 ] || [ "$net_on" = 1 ]; then
    echo "inc=$inc_on max=$max_on net=$net_on" > "$MARK" 2>/dev/null
  else
    rm -f "$MARK"
  fi
}

reconcile() {
  _ctx="app=${NAPP:-none} profile=${NPROF:-none}"
  if [ "$W_INC" = 1 ] && [ "$inc_on" = 0 ]; then
    inc_apply on
    inc_on=1
    L "Increased Touch Response ON ($_ctx): modes $INC_TOUCH_MODES, IC ${INC_TOUCH_IC_ON}Hz"
  elif [ "$W_INC" = 0 ] && [ "$inc_on" = 1 ]; then
    inc_apply off
    inc_on=0
    L "Increased Touch Response OFF ($_ctx): baseline written"
  fi
  if [ "$W_MAX" = 1 ] && [ "$max_on" = 0 ]; then
    max_apply on
    max_on=1
    L "Max Touch Response ON ($_ctx): switch $MAX_TOUCH_ID=$MAX_TOUCH_VALUE"
  elif [ "$W_MAX" = 0 ] && [ "$max_on" = 1 ]; then
    max_apply off
    max_on=0
    L "Max Touch Response OFF ($_ctx): switch $MAX_TOUCH_ID reset"
  fi
  _want_net=0
  [ "$NETWORK_TWEAKS" = on ] && [ "$W_GAME" = 1 ] && _want_net=1
  if [ "$_want_net" = 1 ] && [ "$net_on" = 0 ]; then
    net_apply
    net_on=1
    net_hold=0
    L "Network tweaks: game preset applied ($_ctx)"
  elif [ "$_want_net" = 0 ] && [ "$net_on" = 1 ]; then
    net_restore
    net_on=0
    L "Network tweaks: original values restored ($_ctx, NETWORK_TWEAKS=$NETWORK_TWEAKS)"
  fi
  write_mark
}

on_sample() {
  jget "$1" current_app && NAPP=$JV
  jget "$1" active_profile && NPROF=$JV
  jget "$1" screen_on && NSCR=$JV
  tick=$((tick + 1))

  _dirty=0
  _key="$NAPP|$NPROF|$NSCR"
  [ "$_key" = "$LAST_KEY" ] || _dirty=1
  [ $((tick % 10)) -eq 0 ] && _dirty=1
  for _cf in "$EXT_CONF" "$APPS_CONF" "$PCONF"; do
    [ -n "$_cf" ] && [ "$_cf" -nt "$STAMP" ] && _dirty=1
  done
  if [ "$_dirty" = 1 ]; then
    : > "$STAMP"
    load_ext_conf
    decide
    reconcile
    # an app switch is when Game Turbo / system_server tend to rewrite the modes: look right away
    if [ "$_key" != "$LAST_KEY" ] && [ "$inc_on" = 1 ] && [ "$TOUCH_VERIFY_SEC" -gt 0 ]; then
      inc_verify
    fi
    LAST_KEY=$_key
  fi

  if [ "$TOUCH_VERIFY_SEC" -gt 0 ] && [ "$inc_on" = 1 ] && [ $((tick % VERIFY_TICKS)) -eq 0 ]; then
    inc_verify
  fi
  if [ "$max_on" = 1 ] && [ "$KEEP_TICKS" -gt 0 ] && [ $((tick % KEEP_TICKS)) -eq 0 ]; then
    max_apply on
  fi
  if [ "$net_on" = 1 ]; then
    net_verify
  fi
}

# ---------------------------------------------------------------- telemetry source

# one long-lived `perfmtk --stream-json` through a FIFO: the loop runs in this shell, so the state
# survives and no process is started per sample
run_stream() {
  rm -f "$FIFO"
  mkfifo "$FIFO" 2>/dev/null || return 1
  "$BIN" --stream-json "$POLL_MS" > "$FIFO" 2>/dev/null &
  SPID=$!
  _got=0
  while IFS= read -r _line; do
    _got=$((_got + 1))
    on_sample "$_line"
  done < "$FIFO"
  kill "$SPID" 2>/dev/null
  wait "$SPID" 2>/dev/null
  SPID=""
  rm -f "$FIFO"
  [ "$_got" -gt 0 ]
}

# fallback for a daemon without --stream-json: one `perfmtk -s --json` per sample
run_poll() {
  _sl=$((POLL_MS / 1000))
  [ "$_sl" -ge 1 ] || _sl=1
  while :; do
    _out=$("$BIN" -s --json 2>/dev/null </dev/null)
    [ -n "$_out" ] && on_sample "$_out"
    sleep "$_sl"
  done
}

cleanup() {
  [ -n "$SPID" ] && kill "$SPID" 2>/dev/null
  if [ "$inc_on" = 1 ] || [ "$max_on" = 1 ] || [ "$net_on" = 1 ]; then
    [ "$inc_on" = 1 ] && inc_apply off
    [ "$max_on" = 1 ] && max_apply off
    [ "$net_on" = 1 ] && net_restore
    L "service stopped: baseline and original network values written"
  fi
  rm -f "$MARK" "$FIFO" "$PIDF"
  exit 0
}

single_instance() {
  _op=""
  [ -f "$PIDF" ] && read -r _op < "$PIDF" 2>/dev/null
  case $_op in ''|*[!0-9]*) _op="" ;; esac
  if [ -n "$_op" ] && [ "$_op" != "$$" ] && [ -r "/proc/$_op/cmdline" ]; then
    if tr '\0' ' ' < "/proc/$_op/cmdline" 2>/dev/null | grep -q "perfmtk-ext"; then
      exit 0
    fi
  fi
  echo $$ > "$PIDF" 2>/dev/null
}

status() {
  load_ext_conf
  echo "== service =="
  _op=""
  [ -f "$PIDF" ] && read -r _op < "$PIDF" 2>/dev/null
  if [ -n "$_op" ] && [ -r "/proc/$_op/cmdline" ]; then echo "running, pid $_op"; else echo "not running"; fi
  [ -f "$MARK" ] && echo "active: $(cat "$MARK")"
  echo "NETWORK_TWEAKS=$NETWORK_TWEAKS"
  echo
  echo "== touchfeature HAL =="
  if hal_present; then
    for _m in 0 1 2 3 4 5 6 7 8; do
      if hal_get "$_m"; then printf ' %s=%s' "$_m" "$HV"; else printf ' %s=?' "$_m"; fi
    done
    echo
    echo "switch $MAX_TOUCH_ID can not be read back"
  else
    echo "HAL not found"
  fi
  echo
  echo "== touch IC =="
  echo "node: $INC_TOUCH_IC_NODE   now: $(cat "$INC_TOUCH_IC_NODE" 2>/dev/null || echo 'node not found')"
  echo
  echo "== network =="
  echo "netdev_max_backlog: $(cat "$SYS/net/core/netdev_max_backlog" 2>/dev/null)  tcp_rmem: $(tr '\t' ' ' < "$SYS/net/ipv4/tcp_rmem" 2>/dev/null)"
  echo
  echo "== log =="
  tail -n 8 "$LOGF" 2>/dev/null
}

main() {
  [ -f "$BIN" ] || exit 0
  single_instance
  trap cleanup TERM INT HUP
  ensure_ext_conf
  load_ext_conf

  # a marker of THIS boot = the service died while a feature was on: write the baseline now.
  # (the next sample switches it on again if it is still wanted)
  if [ -f "$MARK" ]; then
    inc_apply off
    max_apply off
    net_restore
    rm -f "$MARK"
    L "marker of this boot found: baseline and original network values written"
  fi

  # let the daemon come up; nothing is written until a sample says a feature is wanted
  _w=0
  while [ "$_w" -lt 60 ] && ! "$BIN" -s --json >/dev/null 2>&1 </dev/null; do
    sleep 1
    _w=$((_w + 1))
  done
  L "=== service started (telemetry every ${POLL_MS} ms, verify ${TOUCH_VERIFY_SEC}s, network tweaks $NETWORK_TWEAKS) ==="

  _fail=0
  while :; do
    if run_stream; then
      _fail=0
    else
      _fail=$((_fail + 1))
      if [ "$_fail" -ge 3 ]; then
        L "perfmtk --stream-json gave no samples 3 times, polling perfmtk -s --json instead"
        run_poll
      fi
      sleep 2
    fi
  done
}

case $1 in
  status) status ;;
  *) [ -n "$PERFMTK_EXT_SOURCE_ONLY" ] || main ;;
esac
