# ══════════════════════════ Системные утилиты: пакеты, службы, SSH-порты ══════════════════════════

cmd_exists()       { command -v "$1" >/dev/null 2>&1; }

is_pkg_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q '^install ok installed$'; }

service_active()   { systemctl is-active --quiet "$1" >/dev/null 2>&1; }

service_enabled()  { systemctl is-enabled --quiet "$1" >/dev/null 2>&1; }

ufw_c()            { LC_ALL=C ufw "$@"; }   # вывод ufw переводится — для разбора берём английский

ufw_is_active()    { local s; cmd_exists ufw || return 1; s="$(ufw_c status 2>/dev/null)"; grep -q '^Status: active' <<<"$s"; }   # без конвейера: grep -q при pipefail мог давать ложный отказ (SIGPIPE)

valid_port() { [[ $1 =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }

apt_update_once() {
  (( APT_UPDATED )) && return 0
  info "Обновляю списки пакетов (apt update)…"
  if apt_run update -q; then
    APT_UPDATED=1
  else
    err "apt update завершился с ошибкой. Проверь интернет и DNS."
    return 1
  fi
}

apt_install() {
  apt_update_once || return 1
  info "Устанавливаю: $*"
  if ! apt_run install -y -q "$@"; then
    err "Не удалось установить: $*"
    return 1
  fi
}

ensure_curl() {
  cmd_exists curl && return 0
  apt_install curl ca-certificates
}

download() { # download URL DEST
  curl -fsSL --retry 3 --connect-timeout 10 -o "$2" "$1"
}

ssh_service_name() { if systemctl cat ssh.service >/dev/null 2>&1; then echo ssh; else echo sshd; fi; }

sshd_snapshot() {
  [[ -d /run/sshd ]] || install -d -m 0755 /run/sshd 2>/dev/null || return 1
  sshd -T 2>/dev/null
}

sshd_effective() { # optional per-render snapshot; mutations always read live
  local data
  if [[ ${2+x} ]]; then data=$2; else data="$(sshd_snapshot)" || return 1; fi
  LC_ALL=C awk -v k="$1" 'tolower($1)==tolower(k) {print $2; exit}' <<<"$data"
}

detect_ssh_ports() {
  local output ports p
  if [[ ${1+x} ]]; then output=$1; else output="$(sshd_snapshot)" || return 1; fi
  ports="$(LC_ALL=C awk 'tolower($1)=="port" {print $2}' <<<"$output")" || return 1
  [[ -n $ports ]] || return 1
  # Validate before sorting: numeric sort can otherwise hide malformed duplicates.
  while IFS= read -r p; do valid_port "$p" || return 1; done <<<"$ports"
  ports="$(printf '%s\n' "$ports" | sort -un | tr '\n' ' ')" || return 1
  ports="$(trim "$ports")"
  [[ -n $ports ]] || return 1
  for p in $ports; do valid_port "$p" || return 1; done
  printf '%s\n' "$ports"
}

# The active socket can bind ports different from sshd_config.
ssh_socket_parse_ports() {
  local rows ports p
  rows="$(LC_ALL=C awk '
    {for(i=1;i<=NF;i++) if($i=="(Stream)") {
      if(i<2 || $(i-1)!~ /:[0-9]+$/) {bad=1;continue}
      v=$(i-1);sub(/^.*:/,"",v);print v
    }}
    END {if(bad)exit 1}' <<<"$1")" || return 1
  [[ -n $rows ]] || return 1
  while IFS= read -r p; do valid_port "$p" || return 1; done <<<"$rows"
  ports="$(printf '%s\n' "$rows" | sort -un | paste -sd' ')" || return 1
  [[ -n $ports ]] || return 1
  printf '%s\n' "$ports"
}

ssh_socket_ports() { # 0 active and parsed; 1 no active socket; 2 unreadable
  local socket raw
  for socket in ssh.socket sshd.socket; do
    if systemctl is-active --quiet "$socket" 2>/dev/null; then
      raw="$(systemctl show -p Listen --value "$socket" 2>/dev/null)" || return 2
      ssh_socket_parse_ports "$raw" || return 2
      return 0
    fi
  done
  return 1
}

ssh_access_ports() { # protect configured AND socket-activated ports
  local configured listening rc=0
  local -a ports=()
  configured="$(detect_ssh_ports)" || return 1
  listening="$(ssh_socket_ports)" || rc=$?
  (( rc < 2 )) || return 1
  read -r -a ports <<<"$configured $listening"
  sorted_ports "${ports[@]}"
}

ssh_port_change_preflight() {
  local listening rc=0
  listening="$(ssh_socket_ports)" || rc=$?
  (( rc == 1 )) && return 0
  (( rc == 0 )) && [[ $listening == "$1" ]]
}

# Ask the sudo policy about a specific harmless command; never execute it.
sudo_policy_allows() {
  LC_ALL=C sudo -n -l -U "$1" -u root -- /usr/bin/true >/dev/null 2>&1
}

user_in_sudo() { local g; g="$(id -nG "$1" 2>/dev/null | tr ' ' '\n')"; grep -qx sudo <<<"$g"; }

os_read() { # parse trusted OS release without executing shell code
  local file=${1:-/etc/os-release} key value
  OS_ID=""; OS_VERSION=""; OS_CODENAME=""; OS_PRETTY="Linux"
  [[ -r $file ]] || return 1
  while IFS='=' read -r key value; do
    if [[ $value == \"*\" || $value == \'*\' ]]; then value=${value:1:-1}; fi
    case $key in
      ID) OS_ID=$value ;;
      VERSION_ID) OS_VERSION=$value ;;
      VERSION_CODENAME) OS_CODENAME=$value ;;
      PRETTY_NAME) OS_PRETTY=$value ;;
    esac
  done <"$file"
}

os_target() { # 0 established, 1 compatibility candidate, 2 other
  case "$1:$2" in
    ubuntu:22.04|ubuntu:24.04) return 0 ;;
    ubuntu:26.04|ubuntu:26.10|debian:12|debian:13) return 1 ;;
    *) return 2 ;;
  esac
}

os_apt_endpoint() {
  case ${1:-$OS_ID} in
    debian) printf '%s\n' 'Debian apt|https://deb.debian.org/debian/' ;;
    ubuntu) printf '%s\n' 'Ubuntu apt|https://archive.ubuntu.com/ubuntu/' ;;
    *) return 1 ;;
  esac
}

os_pretty_init() { os_read /etc/os-release || true; }

host_missing_commands() {
  local tool
  for tool in apt-get dpkg-query systemctl flock timeout ip ss awk sed grep find sort tar gzip df du; do
    if ! cmd_exists "$tool"; then printf '%s\n' "$tool"; fi
  done
  return 0
}

ensure_sudo() {
  if ! cmd_exists sudo; then
    info "sudo отсутствует — устанавливаю пакет sudo."
    apt_install sudo || return 1
  fi
  cmd_exists sudo && getent group sudo >/dev/null 2>&1 || {
    err "sudo или группа sudo недоступны."; return 1
  }
}

reboot_state() { # 0 required, 1 no marker on Ubuntu, 2 unknown
  local marker=${1:-/var/run/reboot-required} distro=${2:-$OS_ID}
  [[ ! -f $marker ]] || return 0
  [[ $distro == ubuntu ]] && return 1
  return 2
}

check_os() {
  local support=0 missing
  os_read /etc/os-release || true
  os_target "$OS_ID" "$OS_VERSION" || support=$?
  if [[ ! -d /run/systemd/system ]]; then
    err "Не найден systemd — скрипт без него не работает."
    exit 1
  fi
  missing="$(host_missing_commands)"
  if [[ -n $missing ]]; then
    err "Отсутствуют обязательные системные команды: ${missing//$'\n'/, }"
    hint "На минимальном образе установи недостающие базовые пакеты (iproute2, util-linux, coreutils и др.)."
    exit 1
  fi
  case $support in
    1) hint "$OS_PRETTY (${OS_CODENAME:-?}) — новая целевая ОС; интеграционные проверки ещё не завершены." ;;
    2) warn "Совместимость с $OS_PRETTY не подтверждена."
       confirm "Продолжить на свой риск?" N || exit 1 ;;
  esac
}

apt_security_stats() { # APT simulation from LC_ALL=C: all and security candidates
  awk '/^Inst / {all++; if ($0 ~ /-security([\/:,[:space:]]|$)/ || $0 ~ /Debian-Security:/) sec++}
       END {print all+0,sec+0}'
}

apt_run() { DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get -o DPkg::Lock::Timeout=120 "$@"; }

# Simulate before removing anything; protect the SSH package family.
# Ubuntu 26.10's split GSSAPI/non-GSSAPI packages share configuration files.
apt_autoremove_safe() {
  local out
  out="$(LC_ALL=C apt-get -s autoremove "$@" 2>/dev/null)" || { err "Не удалось проверить список apt autoremove."; return 1; }
  if awk '$1=="Remv" || $1=="Purg" {if($2 ~ /^openssh($|[-:])/) bad=1} END{exit !bad}' <<<"$out"; then
    err "APT предлагает удалить пакет OpenSSH. Автоматическое удаление отменено."
    return 1
  fi
  apt_run autoremove "$@" -y -q
}

port_in_use() { [[ -n "$(ss -H -tln "sport = :$1" 2>/dev/null)" ]]; }

ports_listening() { # ждёт до 6 секунд, пока ВСЕ перечисленные порты начнут слушаться
  local p ok_all
  for _ in 1 2 3 4 5 6; do
    ok_all=1
    for p in "$@"; do port_in_use "$p" || ok_all=0; done
    (( ok_all )) && return 0
    sleep 1
  done
  return 1
}
