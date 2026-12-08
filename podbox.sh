#!/bin/bash

set -e

function show_usage_message() {
  echo "Usage: "
  echo "  podbox command"
  echo "Available Commands:"
  echo "  create Name [OPTIONS]                   Create a new container"
  echo "    Available Options:"
  echo "      --gui                                 Add X11 permission to run programs with a GUI"
  echo "      --ipc                                 Share the host IPC namespace (only needed by legacy X11 apps using SysV-shm MIT-SHM)"
  echo "      --audio                               Add PulseAudio permission to play audio"
  echo "      --net                                 Add network permission"
  echo "      --security on|off|strict|unconfined   SELinux for the container: podman default, none (default for GUI and audio), the podbox_gui module, none and no seccomp"
  echo "      --map-user                            Map the host user to the guest user"
  echo "      --nested                              Allow running rootless podman inside the container"
  echo "      --dbus private|filtered|off           Session bus of a GUI container: its own bus, the host bus through xdg-dbus-proxy, none (default: private)"
  echo "      --namespaces                          Allow creating user namespaces and mounts inside the container"
  echo "      --volume /host/path[:/cont/path]      Mount a path into the container"
  echo "      --port port:port/tcp                  Publish a container port to the host"
  echo "  bash Name [--root]                      Run a shell inside the container"
  echo "  exec Name command                       Run a command inside the container"
  echo "  remove Name                             Remove the container"
  echo "  volume add Name /host/path [OPTIONS]    Add a volume to the container"
  echo "    Available Options:"
  echo "      --to [/container/path]                Set the container path"
  echo "      --type ro|rsync                       Mount type"
  echo "  volume rm Name /host/path               Remove a volume from the container"
  echo "  read-only Name on|off                   Set the container as read-only. All changes in the container's file system will be cleared on stop"
  echo "  net Name on|off|host|admin              Add/Remove network permission"
  echo "  ipc Name on|off                         Share the host IPC namespace on/off (only needed by legacy X11 apps using SysV-shm MIT-SHM)"
  echo "  audio Name on|off                       Add/Remove PulseAudio permission to play audio"
  echo "  gui Name on|off                         Add/Remove X11 permission to run programs with a GUI"
  echo "  security Name on|off|strict|unconfined  SELinux for the container: podman default, none (default for GUI and audio), the podbox_gui module, none and no seccomp"
  echo "  map-user Name on|off                    Map/Unmap the host user to the guest user"
  echo "  nested Name on|off                      Allow/Disallow running rootless podman inside the container"
  echo "  dbus Name private|filtered|off          Session bus of a GUI container: its own bus, the host bus through xdg-dbus-proxy, none"
  echo "  dbus-name add Name talk|own bus.name    Allow the container to call or own a name on the filtered host bus"
  echo "  dbus-name rm Name talk|own bus.name     Remove an allowed bus name"
  echo "  namespaces Name on|off                  Allow/Disallow creating user namespaces and mounts inside the container (bubblewrap, browser sandboxes)"
  echo "  desktop create Name AppCmd AppName      Create a desktop entry for a container program"
  echo "    Available Options:"
  echo "      --icon /path/to/icon                  Set an icon for the desktop entry"
  echo "      --cont_icon /path/to/icon             Set an icon from the container for the desktop entry"
  echo "      --categories Category1;Category2      Set categories for the desktop entry"
  echo "      --wmclass WMClass                     Set StartupWMClass for the desktop entry"
  echo "  desktop rm Name AppCmd                  Remove a desktop entry"
  echo "  port add Name port:port/tcp             Publish a port to the host and other containers"
  echo "  port rm Name port[:port/tcp]            Remove a published port"
  echo "  install tar Name Url AppName [OPTIONS]  Download a tar archive and unpack it into /opt inside the container"
  echo "    Available Options:"
  echo "      --strip                               Strip the top-level directory from the archive"
  echo "      --bin path/in/app                     Symlink a binary from the app directory into /usr/bin"
}

container_prefix=""
host_runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -ru)}"
declare -A container_volumes
declare -A container_params
declare -A container_desktop_entries
declare -A container_port_list
declare -A container_dbus_names
sandbox_version="4"
dbus_default_talk=(org.freedesktop.Notifications org.kde.StatusNotifierWatcher org.freedesktop.ScreenSaver)
selinux_gui_type="podbox_gui_t"
seccomp_profile=""
seccomp_problem=""
sandbox_warnings=()
sandbox_hints=()
in_exec="false"

function update_xauthority_link() {
  if [ -n "$XAUTHORITY" ]; then
    rm -f "$host_runtime_dir/xauthmnbv"
    ln -s "$XAUTHORITY" "$host_runtime_dir/xauthmnbv"
  fi
}

function read_settings_file() {
  local box_name="$1"
  local config_file="$HOME/.config/podbox/$box_name"
  mkdir -p "$(dirname "$config_file")"

  local line_list=()
  if [ -f "$config_file" ]; then
    readarray -d $'\n' -t line_list < "$config_file"
  fi

  local parse_block=""
  for line in "${line_list[@]}"; do
    if [ "$line" = "" ]; then
      continue
    elif [[ ${line:0:1} == "#" ]]; then
      parse_block="$line"
    elif [ "$parse_block" = "#volumes" ]; then
      container_volumes["${line}"]="${line}"
    elif [ "$parse_block" = "#params" ]; then
      container_params["${line%%=*}"]="${line#*=}"
    elif [ "$parse_block" = "#desktop" ]; then
      container_desktop_entries["${line}"]="${line}"
    elif [ "$parse_block" = "#port" ]; then
      container_port_list["${line}"]="${line}"
    elif [ "$parse_block" = "#dbus" ]; then
      container_dbus_names["${line}"]="${line}"
    fi
  done
}

function write_settings_file() {
  local box_name="$1"
  local config_file="$HOME/.config/podbox/$box_name"
  mkdir -p "$(dirname "$config_file")"

  echo '#volumes' >"$config_file"
  for volume in "${container_volumes[@]}"; do
    echo "$volume" >>"$config_file"
  done
  echo '#end' >>"$config_file"

  echo '#params' >>"$config_file"
  for key in "${!container_params[@]}"; do
    echo "${key}=${container_params[$key]}" >>"$config_file"
  done
  echo '#end' >>"$config_file"

  echo '#desktop' >>"$config_file"
  for entry in "${container_desktop_entries[@]}"; do
    echo "$entry" >>"$config_file"
  done
  echo '#end' >>"$config_file"

  echo '#port' >>"$config_file"
  for entry in "${container_port_list[@]}"; do
    echo "$entry" >>"$config_file"
  done
  echo '#end' >>"$config_file"

  echo '#dbus' >>"$config_file"
  for entry in "${container_dbus_names[@]}"; do
    echo "$entry" >>"$config_file"
  done
  echo '#end' >>"$config_file"
}

function delete_settings_file() {
  local box_name="$1"
  local config_file="$HOME/.config/podbox/$box_name"

  rm -f "$config_file"
}

function checkIfNoBoxExist() {
  local box_name="$1"

  set +e
  podman container inspect "$box_name" &> /dev/null
  local status_c=$?
  podman image exists "$box_name"
  local status_i=$?
  set -e

  if [ $status_c -eq 0 ] || [ $status_i -eq 0 ]; then
    echo "Error: box named $box_name already exists"
    exit 1
  fi
}

function checkIfBoxExist() {
  local box_name="$1"

  set +e
  podman container inspect "$box_name" &> /dev/null
  local status_c=$?
  podman image exists "$box_name"
  local status_i=$?
  set -e

  if [ $status_c -ne 0 ] && [ $status_i -ne 0 ]; then
    echo "Error: box named $box_name not found"
    exit 1
  fi
}

function parse_config_params() {
  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      "--gui"|"--x11"|"--X11") container_params["gui"]="on";;
      "--audio") container_params["audio"]="on";;
      "--ipc") container_params["ipc"]="on";;
      "--map-user") container_params["map-user"]="on";;
      "--nested") container_params["nested"]="on";;
      "--namespaces") container_params["namespaces"]="on";;
      "--dbus")
        if [ "$2" = "private" ] || [ "$2" = "filtered" ] || [ "$2" = "off" ]; then
          container_params["dbus"]="$2"
        else
          echo "Error: Illegal value $2"
          show_usage_message
          exit 1
        fi
        shift;;
      "--net") container_params["net"]="on";;
      "--security")
        if [ "$2" = "on" ] || [ "$2" = "off" ] || [ "$2" = "strict" ] || [ "$2" = "unconfined" ]; then
          container_params["security"]="$2"
        else
          echo "Error: Illegal value $2"
          show_usage_message
          exit 1
        fi
        shift;;
      "--volume")
        container_volumes["$2"]="$2"
        shift;;
      "--port")
        container_port_list["$2"]="$2"
        shift;;
      -*)
        echo "Error: unknown flag: $1"
        show_usage_message
        exit 1;;
      *)break;;
    esac
    shift
  done

  parse_params=("$@")
}

function rootless_network_backend() {
  local podman_version
  podman_version=$(podman version --format '{{.Client.Version}}' 2> /dev/null || true)

  if command -v pasta > /dev/null && [ "$(printf '%s\n' 4.4 "$podman_version" | sort -V | head -n 1)" = "4.4" ]; then
    echo pasta
  elif command -v slirp4netns > /dev/null; then
    echo slirp4netns
  else
    echo "Error: no rootless network backend found: install passt (podman 4.4+) or slirp4netns" >&2
    return 1
  fi
}

function gui_shm_size() {
  local mem_kb
  mem_kb=$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo 2> /dev/null)
  echo "$(( ${mem_kb:-4194304} / 2 ))k"
}

function namespaces_allowed() {
  [ "${container_params["namespaces"]}" = "on" ] || [ "${container_params["nested"]}" = "on" ]
}

function uses_strict_seccomp() {
  [ "${container_params["security"]}" != "unconfined" ] && ! namespaces_allowed
}

function resolve_seccomp_profile() {
  seccomp_profile=""
  seccomp_problem=""

  local base="$PODBOX_SECCOMP_BASE"
  local candidate
  if [ -z "$base" ]; then
    for candidate in /etc/containers/seccomp.json /usr/share/containers/seccomp.json; do
      if [ -f "$candidate" ]; then
        base="$candidate"
        break
      fi
    done
  fi
  if [ ! -f "$base" ]; then
    seccomp_problem="the default seccomp profile of podman was not found (containers-common)"
    return
  fi
  if ! command -v python3 > /dev/null; then
    seccomp_problem="python3 was not found on the host"
    return
  fi

  local profile="$HOME/.config/podbox/.seccomp.json"
  if [ ! -f "$profile" ] || [ "$base" -nt "$profile" ] || [ "${BASH_SOURCE[0]}" -nt "$profile" ]; then
    local tmp_profile
    if ! mkdir -p "$(dirname "$profile")" || ! tmp_profile=$(mktemp "$profile.XXXXXX"); then
      seccomp_problem="the seccomp profile could not be written to $profile"
      return
    fi
    if ! python3 -I - "$base" "$tmp_profile" > /dev/null 2>&1 << 'EOT'
import json
import sys

CLONE_NEWUSER = 0x10000000
ERRNO = {"EPERM": 1, "ENOSYS": 38}
S390 = ["s390", "s390x"]
BLOCKED = {
    "unshare", "setns", "mount", "umount", "umount2", "pivot_root",
    "open_tree", "open_tree_attr", "move_mount", "mount_setattr",
    "fsopen", "fsconfig", "fsmount", "fspick", "clone", "clone3",
}


def rule(names, action, args=(), includes=None, excludes=None, errno=None):
    result = {
        "names": names,
        "action": action,
        "args": list(args),
        "comment": "",
        "includes": includes or {},
        "excludes": excludes or {},
    }
    if errno:
        result["errnoRet"], result["errno"] = errno
    return result


def clone_flags(index, expected):
    return [{"index": index, "value": CLONE_NEWUSER, "valueTwo": expected, "op": "SCMP_CMP_MASKED_EQ"}]


with open(sys.argv[1]) as source:
    profile = json.load(source)

known = set()
rules = []
for entry in profile["syscalls"]:
    names = entry.get("names") or [entry["name"]]
    known.update(names)
    kept = [name for name in names if name not in BLOCKED]
    if kept:
        entry = {key: value for key, value in entry.items() if key != "name"}
        entry["names"] = kept
        rules.append(entry)

default_errno = None
if profile.get("defaultAction") == "SCMP_ACT_ERRNO":
    default_errno = profile.get("defaultErrnoRet")
    if default_errno is None:
        default_errno = ERRNO.get(profile.get("defaultErrno"), 1)


# libseccomp rejects a rule whose action equals the default action
def deny(names, errno, args=(), **scope):
    if names and ERRNO[errno] != default_errno:
        rules.append(rule(names, "SCMP_ACT_ERRNO", args, errno=(ERRNO[errno], errno), **scope))


deny(sorted((BLOCKED - {"clone", "clone3"}) & known), "EPERM")
deny(sorted({"clone3"} & known), "ENOSYS")
for index, scope in ((0, {"excludes": {"arches": S390}}), (1, {"includes": {"arches": S390}})):
    rules.append(rule(["clone"], "SCMP_ACT_ALLOW", clone_flags(index, 0), **scope))
    deny(["clone"], "EPERM", clone_flags(index, CLONE_NEWUSER), **scope)

profile["syscalls"] = rules
with open(sys.argv[2], "w") as target:
    json.dump(profile, target, indent=1)
EOT
    then
      rm -f "$tmp_profile"
      seccomp_problem="the seccomp profile could not be built from $base"
      return
    fi
    if ! mv "$tmp_profile" "$profile"; then
      seccomp_problem="the seccomp profile could not be written to $profile"
      return
    fi
  fi
  seccomp_profile="$profile"
}

function security_mode() {
  local mode="${container_params["security"]}"
  if [ -z "$mode" ] && { [ "${container_params["gui"]}" = "on" ] || [ "${container_params["audio"]}" = "on" ]; }; then
    mode="off"
  fi
  echo "$mode"
}

function selinux_enabled() {
  [ -e /sys/fs/selinux/context ]
}

# the kernel accepts the context only when the type exists in the loaded policy
function selinux_type_loaded() {
  { printf '%s' "system_u:system_r:$selinux_gui_type:s0" > /sys/fs/selinux/context; } 2> /dev/null
}

function selinux_module_path() {
  local script_dir
  script_dir=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
  if [ -f "$script_dir/podbox_gui.cil" ]; then
    echo "$script_dir/podbox_gui.cil"
  elif [ -f /usr/share/podbox/podbox_gui.cil ]; then
    echo "/usr/share/podbox/podbox_gui.cil"
  else
    echo "podbox_gui.cil"
  fi
}

function label_mode() {
  case "$(security_mode)" in
    "off"|"unconfined")
      echo "disable";;
    "strict")
      if ! selinux_enabled; then
        echo "default"
      elif [ "${container_params["ipc"]}" = "on" ]; then
        echo "disable-ipc"
      elif ! selinux_type_loaded; then
        echo "disable-module"
      else
        echo "type"
      fi;;
    *)
      echo "default";;
  esac
}

function current_sandbox_id() {
  local seccomp_part="off"
  if uses_strict_seccomp; then
    resolve_seccomp_profile
    if [ -n "$seccomp_profile" ]; then
      seccomp_part=$(cksum < "$seccomp_profile" | cut -d ' ' -f 1)
    else
      seccomp_part="missing"
    fi
  fi
  echo "$sandbox_version:$seccomp_part:$(label_mode):$(dbus_mode)"
}

function print_sandbox_messages() {
  local box_name="$1"
  local with_hints="$2"
  local message

  for message in "${sandbox_warnings[@]}"; do
    echo "Warning: $box_name: $message" >&2
  done
  if [ "$with_hints" = "hints" ]; then
    for message in "${sandbox_hints[@]}"; do
      echo "Note: $box_name: $message" >&2
    done
  fi
}

function container_running() {
  [ "$(podman container inspect --format '{{.State.Running}}' "$1" 2> /dev/null)" = "true" ]
}

function dbus_mode() {
  if [ "${container_params["gui"]}" != "on" ]; then
    echo "off"
  elif [ "${container_params["dbus"]}" = "filtered" ] && ! command -v xdg-dbus-proxy > /dev/null; then
    echo "private"
  else
    echo "${container_params["dbus"]:-private}"
  fi
}

function start_private_bus() {
  local container_name="$1"

  podman exec --user user "$container_name" sh -c '
    command -v dbus-daemon > /dev/null || exit 0
    dir=/run/user/tmp
    pid=$(cat "$dir/dbus.pid" 2> /dev/null)
    if [ -n "$pid" ] && { tr "\0" " " < "/proc/$pid/cmdline"; } 2> /dev/null | grep -q "dbus-daemon"; then
      exit 0
    fi
    rm -f "$dir/bus"
    if ! dbus-daemon --session --address="unix:path=$dir/bus" --nopidfile --fork --print-pid > "$dir/dbus.pid" < /dev/null; then
      echo "Warning: dbus-daemon did not start, the box has no session bus" >&2
    fi
  '
}

function dbus_proxy_pid() {
  local proxy_dir="$1"
  local pid
  pid=$(cat "$proxy_dir/pid" 2> /dev/null) || return 1
  { tr '\0' ' ' < "/proc/$pid/cmdline"; } 2> /dev/null | grep -qF "xdg-dbus-proxy" || return 1
  echo "$pid"
}

function start_dbus_proxy() {
  local box_name="$1"
  local proxy_dir="$host_runtime_dir/podbox/$box_name"

  mkdir -p "$proxy_dir"
  if [ -z "$PODBOX_DBUS_LOG" ] && [ -S "$proxy_dir/bus" ] && dbus_proxy_pid "$proxy_dir" > /dev/null; then
    return
  fi

  local proxy_args=(--filter)
  local name
  for name in "${dbus_default_talk[@]}"; do
    proxy_args+=("--talk=$name")
  done
  for name in "${container_dbus_names[@]}"; do
    proxy_args+=("--${name%%=*}=${name#*=}")
  done

  stop_dbus_proxy "$box_name"
  local host_bus="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$host_runtime_dir/bus}"
  if [ -n "$PODBOX_DBUS_LOG" ]; then
    echo "Note: $box_name: the bus proxy log is written to $PODBOX_DBUS_LOG" >&2
    local line_buffered=()
    if command -v stdbuf > /dev/null; then
      line_buffered=(stdbuf -oL)
    fi
    nohup "${line_buffered[@]}" xdg-dbus-proxy "$host_bus" "$proxy_dir/bus" "${proxy_args[@]}" --log < /dev/null > >(while IFS= read -r line; do printf '%(%T)T %s\n' -1 "$line"; done > "$PODBOX_DBUS_LOG") 2>&1 &
  else
    nohup xdg-dbus-proxy "$host_bus" "$proxy_dir/bus" "${proxy_args[@]}" < /dev/null > "$proxy_dir/log" 2>&1 &
  fi
  echo $! > "$proxy_dir/pid"

  local attempt
  for attempt in $(seq 1 50); do
    if [ -S "$proxy_dir/bus" ]; then
      return
    fi
    sleep 0.1
  done
  echo "Error: xdg-dbus-proxy did not start:" >&2
  cat "${PODBOX_DBUS_LOG:-$proxy_dir/log}" >&2
  exit 1
}

function stop_dbus_proxy() {
  local box_name="$1"
  local proxy_dir="$host_runtime_dir/podbox/$box_name"
  local pid

  if pid=$(dbus_proxy_pid "$proxy_dir"); then
    kill "$pid" 2> /dev/null || true
  fi
  rm -f "$proxy_dir/bus" "$proxy_dir/pid" "$proxy_dir/log"
}

function gen_podman_options() {
  local box_name="$1"
  local container_name="$container_prefix$box_name"

  local session_type="$XDG_SESSION_TYPE"

  sandbox_warnings=()
  sandbox_hints=()
  podman_options=()
  podman_options+=(--name "$container_name")
  if [ "${container_params["gui"]}" = "on" ]; then
    # GUI boxes must use the host's hostname (like Flatpak does): toolkits put
    # the hostname into WM_CLIENT_MACHINE on X11 windows, and KWin resolves it
    # via DNS. An unresolvable box hostname blocks the compositor main thread
    # in KWin::ClientMachine when short-lived windows (tooltips, popups) are
    # destroyed, freezing the whole desktop for the 2-3s DNS timeout.
    podman_options+=(--hostname "$(uname -n)")
  else
    podman_options+=(--hostname "$box_name")
  fi
  podman_options+=(--interactive)
  podman_options+=(--tty)
  podman_options+=(--userns=keep-id)
  podman_options+=(--env LANG=C.UTF-8)
  podman_options+=(--env "TERM=${TERM}")

  if [ "${container_params["read-only"]}" = "on" ]; then
    podman_options+=(--rm)
  fi

  local network_backend=""
  if [ "${container_params["net"]}" = "on" ] || [ "${container_params["net"]}" = "admin" ]; then
    network_backend=$(rootless_network_backend) || exit 1
  fi

  if [ "${container_params["net"]}" = "on" ]; then
    podman_options+=(--network "$network_backend")
  elif [ "${container_params["net"]}" = "admin" ]; then
    podman_options+=(--network "$network_backend")
    podman_options+=(--cap-add=NET_ADMIN)
  elif [ "${container_params["net"]}" = "host" ]; then
    podman_options+=(--network host)
  elif [ "${container_params["net"]}" = "off" ]; then
    podman_options+=(--network none)
  elif [ "${container_params["net"]}" != "" ]; then
    podman_options+=(--network "${container_params["net"]}")
  fi

  if [ "${container_params["ipc"]}" = "on" ]; then
    podman_options+=(--ipc host)
  elif [ "${container_params["gui"]}" = "on" ]; then
    # podman's default of 64 MB is too small for browsers and Steam
    podman_options+=(--shm-size "$(gui_shm_size)")
  fi

  # X11 mapping
  if [ "${container_params["gui"]}" == "on" ]; then
    podman_options+=(--env DISPLAY)
    podman_options+=(--volume /tmp/.X11-unix:/tmp/.X11-unix:ro)
    podman_options+=(--device /dev/dri)

    podman_options+=(--env "XDG_SESSION_TYPE=$XDG_SESSION_TYPE")

    if [ -n "$XDG_CURRENT_DESKTOP" ]; then
      podman_options+=(--env "XDG_CURRENT_DESKTOP=$XDG_CURRENT_DESKTOP")
    fi

    if [ -n "$XAUTHORITY" ]; then
      podman_options+=(--volume "$host_runtime_dir/xauthmnbv:$XAUTHORITY:ro")
      podman_options+=(--env XAUTHORITY)
    fi

    podman_options+=(--env "XDG_RUNTIME_DIR=/run/user/tmp")
    if [ "$(dbus_mode)" = "filtered" ]; then
      mkdir -p "$host_runtime_dir/podbox/$box_name"
      podman_options+=(--volume "$host_runtime_dir/podbox/$box_name:/run/user/tmp/dbus-proxy:ro")
      podman_options+=(--env "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/tmp/dbus-proxy/bus")
    elif [ "$(dbus_mode)" = "private" ]; then
      # Steam looks for the bus under /run/user/<uid> unless the address is set
      podman_options+=(--env "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/tmp/bus")
    fi
    if [ "${container_params["dbus"]}" = "filtered" ] && [ "$(dbus_mode)" != "filtered" ]; then
      sandbox_warnings+=("xdg-dbus-proxy was not found on the host, so the box uses its own session bus instead of the filtered host bus")
    fi
#    podman_options+=(--security-opt label=disable)
#    podman_options+=(--shm-size=10g)
#    podman_options+=(--cpus 1)

    if [ "$session_type" = "wayland" ]; then
      podman_options+=(--env "WAYLAND_DISPLAY=$WAYLAND_DISPLAY")
      podman_options+=(--volume "$host_runtime_dir/$WAYLAND_DISPLAY:/run/user/tmp/$WAYLAND_DISPLAY:ro")
      # Prefer Wayland but fall back to X11 if the toolkit's Wayland plugin is missing
      podman_options+=(--env "QT_QPA_PLATFORM=wayland;xcb")
      podman_options+=(--env "GDK_BACKEND=wayland,x11")
      podman_options+=(--env MOZ_ENABLE_WAYLAND=1)
      podman_options+=(--env ELECTRON_OZONE_PLATFORM_HINT=auto)
    fi

    container_params["map-user"]="on"
    if [ "${container_params["security"]}" = "" ]; then
      container_params["security"]="off"
    fi
  fi

  # PulseAudio
  if [ "${container_params["audio"]}" = "on" ]; then
    podman_options+=(--volume /etc/machine-id:/etc/machine-id:ro)
    podman_options+=(--volume "$host_runtime_dir/pulse/native:/run/user/tmp/pulse/native:ro")

    container_params["map-user"]="on"
    if [ "${container_params["security"]}" = "" ]; then
      container_params["security"]="off"
    fi
  fi

  if [ "${container_params["security"]}" = "off" ] || [ "${container_params["security"]}" = "strict" ]; then
    podman_options+=(--security-opt=no-new-privileges)
  elif [ "${container_params["security"]}" = "unconfined" ]; then
    podman_options+=(--cap-drop=ALL --security-opt=no-new-privileges)
    podman_options+=(--security-opt seccomp=unconfined)
  fi

  local label
  label=$(label_mode)
  if [ "$label" = "type" ]; then
    podman_options+=(--security-opt "label=type:$selinux_gui_type")
  elif [ "$label" != "default" ]; then
    podman_options+=(--security-opt label=disable)
  fi

  if [ "${container_params["security"]}" = "strict" ] && ! selinux_enabled; then
    sandbox_warnings+=("SELinux is not enabled on this host, so security strict has no effect")
  elif [ "$label" = "disable-ipc" ]; then
    sandbox_warnings+=("security strict does not work with ipc on, so the box runs without SELinux confinement")
  elif [ "$label" = "disable-module" ]; then
    sandbox_warnings+=("the podbox SELinux module is not loaded, so the box runs without SELinux confinement. Load it: sudo semodule -i $(selinux_module_path)")
  elif [ "$label" = "disable" ] && [ "${container_params["security"]}" = "off" ] && [ "${container_params["ipc"]}" != "on" ] && ! namespaces_allowed && selinux_enabled; then
    if selinux_type_loaded; then
      sandbox_hints+=("the box runs without SELinux confinement. To confine it: podbox security $box_name strict")
    else
      sandbox_hints+=("the box runs without SELinux confinement. To confine it: sudo semodule -i $(selinux_module_path) && podbox security $box_name strict")
    fi
  fi

  if uses_strict_seccomp; then
    resolve_seccomp_profile
    if [ -n "$seccomp_profile" ]; then
      podman_options+=(--security-opt "seccomp=$seccomp_profile")
    else
      sandbox_warnings+=("$seccomp_problem, so namespaces are not blocked")
    fi
  fi

  if [ "${container_params["nested"]}" = "on" ]; then
    # nested podman can only mount procfs while the box /proc has no masked paths
    podman_options+=(--security-opt "unmask=/proc/*")
    if [ "${container_params["gui"]}" != "on" ]; then
      podman_options+=(--env "XDG_RUNTIME_DIR=/run/user/tmp")
    fi
    podman_options+=(--env "DOCKER_HOST=unix:///run/user/tmp/podman/podman.sock")
  fi

  for volume in "${container_volumes[@]}"; do
    podman_options+=(--volume "${volume}")
  done

  for port in "${container_port_list[@]}"; do
    podman_options+=(--publish "${port}")
  done
}

# config goes to /etc inside the box: the home directory may be a host mount
function configure_nested_podman() {
  local container_name="$1"
  local value="$2"

  if [ "$value" != "on" ]; then
    podman exec --user root "$container_name" rm -f /etc/containers/containers.conf.d/podbox-nested.conf
    return
  fi

  podman exec --user root "$container_name" sh -c '
    set -e

    # no usable sub-id range inside the box: force the single-UID mapping
    for f in /etc/subuid /etc/subgid; do
      if [ -f "$f" ]; then sed -i "/^user:/d" "$f"; fi
    done

    conf=/etc/containers/storage.conf
    if [ ! -f "$conf" ]; then
      if [ -f /usr/share/containers/storage.conf ]; then
        cp /usr/share/containers/storage.conf "$conf"
      else
        printf "[storage]\ndriver = \"overlay\"\n\n[storage.options]\n" > "$conf"
      fi
    fi
    if grep -q "^[# ]*ignore_chown_errors *=" "$conf"; then
      sed -i "s/^[# ]*ignore_chown_errors *=.*/ignore_chown_errors = \"true\"/" "$conf"
    elif grep -q "^\[storage.options\]" "$conf"; then
      sed -i "/^\[storage.options\]/a ignore_chown_errors = \"true\"" "$conf"
    else
      printf "\n[storage.options]\nignore_chown_errors = \"true\"\n" >> "$conf"
    fi

    mkdir -p /etc/containers/containers.conf.d
    cat > /etc/containers/containers.conf.d/podbox-nested.conf <<EOF
# written by podbox for nested mode
[containers]
netns = "host"
utsns = "host"
cgroups = "disabled"

[engine]
cgroup_manager = "cgroupfs"
EOF
  '
}

function default_image_tag() {
  local tag=""
  if [ -r /etc/os-release ]; then
    tag=$(. /etc/os-release && [ "$ID" = "fedora" ] && echo "$VERSION_ID" || true)
  fi
  echo "${tag:-latest}"
}

# the box has no systemd, so the podman API service is started on demand
function start_nested_podman_service() {
  local container_name="$1"

  podman exec --user user "$container_name" sh -c '
    command -v podman > /dev/null || exit 0
    dir=/run/user/tmp/podman
    mkdir -p "$dir"
    pid=$(cat "$dir/service.pid" 2> /dev/null)
    if [ -n "$pid" ] && { tr "\0" " " < "/proc/$pid/cmdline"; } 2> /dev/null | grep -q "podman system service"; then
      exit 0
    fi
    nohup podman system service --time=0 "unix://$dir/podman.sock" < /dev/null > /dev/null 2>&1 &
    echo $! > "$dir/service.pid"
  '
}

function action_create() {
  local image_name="registry.fedoraproject.org/fedora:$(default_image_tag)"
  local box_name="$1"
  shift

  parse_config_params "$@"
  set -- "${parse_params[@]}"
  
  if [ "$#" -ne "0" ]; then
    image_name="$1"
    shift
  fi
  
  if [ "$#" -ne "0" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi
  
  checkIfNoBoxExist "$box_name"

  local user_id=$(id -ru)
  gen_podman_options "$box_name"

  update_xauthority_link

  local container_name="$container_prefix$box_name"
  podman create --stop-signal SIGABRT --interactive --tty --name "$container_name" "$image_name"
  podman start "$container_name"
  podman exec --user root "$container_name" sh -c \
    'if command -v useradd > /dev/null; then useradd -m --uid "$1" user; else adduser -D -u "$1" user; fi' sh "$user_id"
  podman exec --user root "$container_name" mkdir -p "/run/user/tmp/pulse"
  podman exec --user root "$container_name" chown -R "$user_id:$user_id" "/run/user/tmp"
  if [ "${container_params["nested"]}" = "on" ]; then
    configure_nested_podman "$container_name" on
  fi
  podman stop "$container_name"
  podman commit "$container_name" "$container_name"
  podman rm "$container_name"
  podman create --stop-signal SIGABRT "${podman_options[@]}" --user user "$container_name"

  container_params["sandbox_id"]=$(current_sandbox_id)
  write_settings_file "$box_name"
  print_sandbox_messages "$box_name" hints
}

function reset_container_params() {
  local box_name="$1"
  local container_name="$container_prefix$box_name"
  gen_podman_options "$box_name"

  update_xauthority_link

  set +e
  podman stop --timeout 2 "$container_name" 2> /dev/null
  podman rm "$container_name" 2> /dev/null
  set -e

  podman create --stop-signal SIGABRT "${podman_options[@]}" --user user "$container_name"
}


function override_container_params() {
  local box_name="$1"
  local container_name="$container_prefix$box_name"
  gen_podman_options "$box_name"
  container_params["sandbox_id"]=$(current_sandbox_id)

  if [ "${container_params["XAUTHORITY"]}" != "$XAUTHORITY" ]; then
    container_params["XAUTHORITY"]="$XAUTHORITY"

    update_xauthority_link
    write_settings_file "$box_name"
  fi

  set +e
  podman stop --timeout 2 "$container_name" 2> /dev/null
  podman commit "$container_name" "$container_name" 2> /dev/null
  podman rm "$container_name" 2> /dev/null
  set -e

  podman create --stop-signal SIGABRT "${podman_options[@]}" --user user "$container_name"

  if [ "$in_exec" != "true" ]; then
    print_sandbox_messages "$box_name" hints
  fi
}

function action_remove() {
  local box_name="$1"
  shift

  if [ "$#" -ne "0" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  desktop_remove_all "$box_name"

  delete_settings_file "$box_name"

  stop_dbus_proxy "$box_name"
  rmdir "$host_runtime_dir/podbox/$box_name" 2> /dev/null || true

  local container_name="$container_prefix$box_name"

  set +e
  podman stop --timeout 2 "$container_name" 2> /dev/null
  podman rm "$container_name" 2> /dev/null
  podman rmi "$container_name" 2> /dev/null
  set -e
}

function exec_in_container() {
  local box_name="$1"
  shift
  local userName="$1"
  shift
  local command="$1"
  shift

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  in_exec="true"
  local reset_container="false"
  if [ "${container_params["display_id"]}" != "$DISPLAY" ]; then
    container_params["display_id"]="$DISPLAY"

    reset_container="true"
  fi

  local session_id="$XDG_SESSION_TYPE:$WAYLAND_DISPLAY"
  if [ "${container_params["session_id"]}" != "$session_id" ]; then
    container_params["session_id"]="$session_id"

    reset_container="true"
  fi

  update_xauthority_link

  if [ "${container_params["XAUTHORITY"]}" != "$XAUTHORITY" ]; then
    container_params["XAUTHORITY"]="$XAUTHORITY"

    #reset_container="true"
    write_settings_file "$box_name"
  fi

  local container_name="$container_prefix$box_name"

  local sandbox_id
  local sandbox_pending="false"
  sandbox_id=$(current_sandbox_id) || exit 1
  if [ "${container_params["sandbox_id"]}" != "$sandbox_id" ]; then
    if [ "${reset_container}" = "true" ] || ! container_running "$container_name"; then
      reset_container="true"
    else
      sandbox_pending="true"
      echo "Note: the sandbox settings of $box_name changed and apply after the box stops: podman stop $container_name" >&2
    fi
  fi

  if [ "${reset_container}" = "true" ]; then
    override_container_params "$box_name"
    write_settings_file "$box_name"
  fi

  gen_podman_options "$box_name"
  print_sandbox_messages "$box_name"

  if ! podman container exists "$container_name"; then
    podman create --stop-signal SIGABRT "${podman_options[@]}" --user user "$container_name"
  fi

  local bus_mode="off"
  if [ "$sandbox_pending" = "false" ]; then
    bus_mode=$(dbus_mode)
  fi
  if [ "$bus_mode" = "filtered" ]; then
    start_dbus_proxy "$box_name"
  elif [ -n "$PODBOX_DBUS_LOG" ]; then
    echo "Note: $box_name: PODBOX_DBUS_LOG has no effect, the box does not use the filtered bus" >&2
  fi

  #xhost +SI:localuser:$(whoami)
  podman start "$container_name"
  if [ "${container_params["nested"]}" = "on" ]; then
    start_nested_podman_service "$container_name"
  fi
  if [ "$bus_mode" = "private" ]; then
    start_private_bus "$container_name"
  fi
  podman exec --interactive --tty --user "$userName" "$container_name" "$command" "$@"
}

function action_bash() {
  local box_name="$1"
  shift

  local userName="user"

  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      "--root")
        userName="root";;
      *)
        echo "Error: unknown flag: $1"
        show_usage_message
        exit 1;;
    esac
    shift
  done

  exec_in_container "$box_name" "$userName" "/bin/bash"
}

function action_exec() {
  local box_name="$1"
  shift

  local userName="user"
  if [ "$1" = "--root" ]; then
    userName="root"
    shift;
  fi

  exec_in_container "$box_name" "$userName" "$@"
}

function action_volume_add() {
  local box_name="$1"
  shift
  local host_path="$1"
  shift
  local container_point="$host_path"
  local mount_type=""

  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      "--to")
        container_point="$2"
        shift;;
      "--type")
        mount_type=":$2"
        shift;;
      *)
        echo "Error: unknown flag: $1"
        show_usage_message
        exit 1;;
    esac
    shift
  done

  local mount_value="$host_path:$container_point$mount_type"

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  container_volumes["${mount_value}"]="${mount_value}"

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_volume_remove() {
  local box_name="$1"
  local host_path="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  for volume in "${container_volumes[@]}"; do
    if [[ $volume == "${host_path}:"* ]]; then
      unset container_volumes["${volume}"]
    fi
  done

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_volume() {
  local action="$1"
  shift

  case "$action" in
    "add") action_volume_add "$@" ;;
    "rm") action_volume_remove "$@" ;;
    *)
      echo "Unknown command $action"
      show_usage_message ;;
  esac
}

function action_read_only() {
  local box_name="$1"
  local value="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  if [ "$value" = "on" ] || [ "$value" = "off" ]; then
    container_params["read-only"]="$value"
  else
    echo "Error: Illegal value $value"
    show_usage_message
    exit 1
  fi

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_net() {
  local box_name="$1"
  local value="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  container_params["net"]="$value"

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_ipc() {
  local box_name="$1"
  local value="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  if [ "$value" = "on" ] || [ "$value" = "off" ]; then
    container_params["ipc"]="$value"
  else
    echo "Error: Illegal value $value"
    show_usage_message
    exit 1
  fi

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_gui() {
  local box_name="$1"
  local value="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  if [ "$value" = "on" ] || [ "$value" = "off" ]; then
    container_params["gui"]="$value"
  else
    echo "Error: Illegal value $value"
    show_usage_message
    exit 1
  fi

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_audio() {
  local box_name="$1"
  local value="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  if [ "$value" = "on" ] || [ "$value" = "off" ]; then
    container_params["audio"]="$value"
  else
    echo "Error: Illegal value $value"
    show_usage_message
    exit 1
  fi

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_map_user() {
  local box_name="$1"
  local value="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  if [ "$value" = "on" ] || [ "$value" = "off" ]; then
    container_params["map-user"]="$value"
  else
    echo "Error: Illegal value $value"
    show_usage_message
    exit 1
  fi

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_nested() {
  local box_name="$1"
  local value="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  if [ "$value" = "on" ] || [ "$value" = "off" ]; then
    container_params["nested"]="$value"
  else
    echo "Error: Illegal value $value"
    show_usage_message
    exit 1
  fi

  override_container_params "$box_name"
  write_settings_file "$box_name"

  local container_name="$container_prefix$box_name"
  podman start "$container_name" > /dev/null
  configure_nested_podman "$container_name" "$value"
  podman stop --timeout 2 "$container_name" > /dev/null
}

function action_dbus() {
  local box_name="$1"
  local value="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  if [ "$value" = "private" ] || [ "$value" = "filtered" ] || [ "$value" = "off" ]; then
    container_params["dbus"]="$value"
  else
    echo "Error: Illegal value $value"
    show_usage_message
    exit 1
  fi

  stop_dbus_proxy "$box_name"

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_dbus_name() {
  local action="$1"
  local box_name="$2"
  local policy="$3"
  local bus_name="$4"
  local bus_name_pattern='^[A-Za-z_][A-Za-z0-9_-]*(\.[A-Za-z_][A-Za-z0-9_-]*)+(\.\*)?$'

  if [ "$#" -ne "4" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  if [ "$action" != "add" ] && [ "$action" != "rm" ]; then
    echo "Unknown command $action"
    show_usage_message
    exit 1
  fi

  if [ "$policy" != "talk" ] && [ "$policy" != "own" ]; then
    echo "Error: Illegal value $policy"
    show_usage_message
    exit 1
  fi

  if ! [[ "$bus_name" =~ $bus_name_pattern ]]; then
    echo "Error: Illegal bus name $bus_name"
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  local entry="$policy=$bus_name"
  if [ "$action" = "add" ]; then
    container_dbus_names["$entry"]="$entry"
  else
    unset 'container_dbus_names[$entry]'
  fi

  write_settings_file "$box_name"
  stop_dbus_proxy "$box_name"
}

function action_namespaces() {
  local box_name="$1"
  local value="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  if [ "$value" = "on" ] || [ "$value" = "off" ]; then
    container_params["namespaces"]="$value"
  else
    echo "Error: Illegal value $value"
    show_usage_message
    exit 1
  fi

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_security() {
  local box_name="$1"
  local value="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  if [ "$value" = "on" ] || [ "$value" = "off" ] || [ "$value" = "strict" ] || [ "$value" = "unconfined" ]; then
    container_params["security"]="$value"
  else
    echo "Error: Illegal value $value"
    show_usage_message
    exit 1
  fi

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_desktop_add() {
  local box_name="$1"; shift
  local bin_name="$1"; shift
  local icon_title="$1"; shift

  local categories="Utility"
  local icon_file=""
  local isContainerIcon=false
  local wmclass=""

  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      "--icon")
        icon_file="$2"
        shift;;
      "--wmclass")
        wmclass="$2"
        shift;;
      "--cont_icon")
        isContainerIcon=true
        icon_file="$2"
        shift;;
      "--categories")
        categories="$2"
        shift;;
      *)
        echo "Error: unknown flag: $1"
        show_usage_message
        exit 1;;
    esac
    shift
  done

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  local container_name="$container_prefix$box_name"

  if [ $isContainerIcon = true ]; then
    set +e
    podman stop "$container_name" 2> /dev/null
    set -e
    mkdir -p "$HOME/.icons"
    podman cp "$container_name:$icon_file" "$HOME/.icons/"
    icon_file="$HOME/.icons/$(basename "$icon_file")"
  fi

  local podbox_cmd
  podbox_cmd="$(readlink -f "$0")"
  if [[ "$podbox_cmd" == *[[:space:]]* ]]; then
    podbox_cmd="\"$podbox_cmd\""
  fi

  desktop="[Desktop Entry]
Version=1.0
Name=$icon_title
GenericName=$icon_title
Exec=$podbox_cmd exec $box_name $bin_name
Icon=$icon_file
Terminal=false
Type=Application
StartupNotify=true
Categories=$categories

X-Desktop-File-Install-Version=0.23
"

  if [ "$wmclass" != "" ]; then
    desktop="$desktop
StartupWMClass=$wmclass"
  fi

  mkdir -p "${HOME}/.local/share/applications"
  echo "$desktop" > "${HOME}/.local/share/applications/$box_name-$bin_name.desktop"

  container_desktop_entries["$box_name-$bin_name"]="$box_name-$bin_name"

  write_settings_file "$box_name"
}

function action_desktop_remove() {
  local box_name="$1"
  local bin_name="$2"

  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  rm -f "${HOME}/.local/share/applications/$box_name-$bin_name.desktop"

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  unset container_desktop_entries["$box_name-$bin_name"]

  write_settings_file "$box_name"
}

function desktop_remove_all() {
  local box_name="$1"

  read_settings_file "$box_name"

  for entry in "${container_desktop_entries[@]}"; do
    rm -f "${HOME}/.local/share/applications/$entry.desktop"
  done
}

function action_desktop() {
  local action="$1"
  shift

  case "$action" in
    "create") action_desktop_add "$@" ;;
    "rm") action_desktop_remove "$@" ;;
    *)
      echo "Unknown command $action"
      show_usage_message ;;
  esac
}

function action_port_add() {
  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  local box_name="$1"
  local port="$2"

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  container_port_list["$port"]="$port"

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_port_remove() {
  if [ "$#" -ne "2" ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  local box_name="$1"
  local port="$2"

  checkIfBoxExist "$box_name"
  read_settings_file "$box_name"

  for item in "${container_port_list[@]}"; do
    if [ "$item" = "$port" ]; then
      unset container_port_list["$item"]
    fi
  done

  override_container_params "$box_name"
  write_settings_file "$box_name"
}

function action_port() {
  local action="$1"
  shift

  case "$action" in
    "add") action_port_add "$@" ;;
    "rm") action_port_remove "$@" ;;
    *)
      echo "Unknown command $action"
      show_usage_message ;;
  esac
}

function action_install_tar() {
  if [ "$#" -lt 3 ]; then
    echo "Error: Illegal number of arguments"
    show_usage_message
    exit 1
  fi

  local box_name="$1"; shift
  local app_url="$1"; shift
  local app_name="$1"; shift

  local tar_params="-xz -C /opt/$app_name"
  local bin_path=""

  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      "--strip")
        tar_params+=" --strip-components=1";;
      "--bin")
        bin_path="$2"
        shift;;
      *)
        echo "Error: unknown flag: $1"
        show_usage_message
        exit 1;;
    esac
    shift
  done

  exec_in_container "$box_name" "root" "mkdir" "-p" "/opt/$app_name"

  local wgetcmd="curl -L $app_url | tar $tar_params"
  exec_in_container "$box_name" "root" "bash" "-c" "${wgetcmd}"

  if [ "$bin_path" != "" ]; then
    exec_in_container "$box_name" "root" "cp" "-s" "/opt/$app_name/$bin_path" "/usr/bin/$(basename "$bin_path")"
  fi
}

function action_install() {
  local action="$1"
  shift

  case "$action" in
    "tar") action_install_tar "$@" ;;
    *)
      echo "Unknown command $action"
      show_usage_message ;;
  esac
}

function entry() {
  if [ "$#" -eq "0" ]; then
    show_usage_message
    exit 1
  fi

  local action="$1"
  shift

  case "$action" in
    "create") action_create "$@" ;;
    "bash") action_bash "$@" ;;
    "exec") action_exec "$@" ;;
    "remove") action_remove "$@" ;;
    "volume") action_volume "$@" ;;
    "read-only") action_read_only "$@" ;;
    "net") action_net "$@" ;;
    "ipc") action_ipc "$@" ;;
    "gui") action_gui "$@" ;;
    "audio") action_audio "$@" ;;
    "map-user") action_map_user "$@" ;;
    "nested") action_nested "$@" ;;
    "dbus") action_dbus "$@" ;;
    "dbus-name") action_dbus_name "$@" ;;
    "namespaces") action_namespaces "$@" ;;
    "security") action_security "$@" ;;
    "desktop") action_desktop "$@" ;;
    "port") action_port "$@" ;;
    "install") action_install "$@" ;;
    *)
      echo "Unknown command $action"
      show_usage_message ;;
  esac
}

entry "$@"
