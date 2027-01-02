# For bin/self-host: printing, finding Docker, and reading and writing .env.

say() { printf '%s\n' "$@"; }
die() { say "$@" >&2; exit 1; }
run() { say "\$ $*"; "$@"; }

# For commands that say a lot. Without a terminal, what they say goes in self-host.log.
run_long() {
  if [ -t 1 ]; then run "$@"; return; fi
  say "\$ $* (its output goes in $PWD/self-host.log)"
  "$@" > self-host.log 2>&1 </dev/null && return
  tail -n 25 self-host.log
  return 1
}

interactive() { [ -t 0 ] && [ -z "$yes" ]; }
on_mac() { [ "$(uname -s)" = Darwin ]; }

oldest_compose=2.20

# Sets $docker ("docker" or "sudo docker") and $compose ("docker compose" or "docker-compose").
find_docker() {
  local install start error
  if on_mac; then
    install="brew install colima docker docker-compose" start="colima start --cpu 4 --memory 4"
  elif grep -qi ubuntu /etc/os-release 2>/dev/null; then
    install="sudo apt update && sudo apt install -y docker.io docker-compose-v2 docker-buildx" start="sudo systemctl start docker"
  else
    install="See https://docs.docker.com/engine/install/" start="sudo systemctl start docker"
  fi

  command -v docker >/dev/null || die "Docker isn't installed. Install it, then run this again:" "  $install"
  docker=docker
  if ! error=$(docker info 2>&1 >/dev/null); then
    case $error in
      *[Pp]"ermission denied"*)
        docker="sudo docker"
        if [ -t 0 ]; then
          sudo -n true 2>/dev/null || say "Docker needs sudo here, so sudo may ask for your password."
          sudo true || exit 1
        elif ! sudo -n true 2>/dev/null; then
          die "Docker needs sudo here, and sudo needs a password. Run this in a terminal."
        fi
        sudo docker info >/dev/null 2>&1 || error=stopped ;;
      *) error=stopped ;;
    esac
  fi
  [ "$error" != stopped ] || die "Docker isn't running. Start it, then run this again:" "  $start"

  if $docker compose version >/dev/null 2>&1; then
    compose="$docker compose"
  elif command -v docker-compose >/dev/null && [ "$(docker-compose version --short | cut -c 1-2)" != 1. ]; then
    compose="${docker}-compose"
  else
    die "Docker Compose 2 isn't installed. Install it, then run this again:" "  $install"
  fi
  # A version that can't be read is given the benefit of the doubt.
  local has
  has=$($compose version --short 2>/dev/null | sed -n 's/^v\{0,1\}\([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/p')
  if [ -n "$has" ] && [ "${has% *}" -le 2 ] && { [ "${has% *}" -lt 2 ] || [ "${has#* }" -lt "${oldest_compose#2.}" ]; }; then
    die "Docker Compose here is version ${has% *}.${has#* }. Wxnderlist needs $oldest_compose or newer. Nothing was changed." \
      "Update Docker Compose, then run this again: https://docs.docker.com/compose/install/"
  fi
}

# Which version this is, for the admins' page. Nothing when it isn't known.
version_for_build() {
  local version
  version=$(version)
  [ -z "$version" ] || say --build-arg "GIT_SHA=$version"
}

build() {
  run_long $compose build $(version_for_build) || die "Couldn't build the server. The reason is above. Nothing that was running has changed."
}

# start [service]: everything, or only the database or storage.
start() {
  run_long $compose up -d "$@" --wait && return
  if [ -n "$restoring" ]; then
    # It's all removed in a moment, and its log too.
    $compose logs --tail 20 "${1:-app}"
    die "" "It didn't start. The end of its log is above."
  fi
  die "It didn't start. The server's log may say why:" "  $compose logs --tail 50 ${1:-app}"
}

need_setup() {
  not_half_restored
  [ -f .env ] || die "Wxnderlist isn't set up here yet. Run bin/self-host setup."
}

# stop and start: only the server, so the database and storage can still be backed up. Docker
# doesn't start what was stopped by hand when the machine restarts. .stopped says it was on purpose.
stop_server() {
  need_setup
  run $compose stop app || die "Couldn't stop the server."
  : > .stopped
  say "The server is stopped. The database and the files are still here." \
    "The apps keep what people change, and send it when the server is back." \
    "It stays stopped when this machine restarts. To start it: bin/self-host start" \
    "If you move it to another machine, don't start it here again. Two servers with the same lists go apart."
}

start_server() {
  need_setup
  start
  rm -f .stopped
  status
}

running() { $compose ps --status running --services 2>/dev/null | grep -x "$1" >/dev/null; }
is_stopped() { [ -f .stopped ] && ! running app; }
not_stopped() { ! is_stopped || die "The server is stopped on purpose, so nothing was changed. Start it first: bin/self-host start"; }

# Whether Docker has a database or files from a server on this machine (compose.yaml's volumes).
has_data() {
  local volumes
  volumes=$($docker volume ls -q) || die "Couldn't ask Docker what data is here. Nothing was changed."
  case " $(say "$volumes" | tr '\n' ' ')" in
    *" $(project)_db "* | *" $(project)_storage "*) ;;
    *) return 1 ;;
  esac
}
# Compose's name for it all, from the environment or .env.
project() {
  local name
  name=${COMPOSE_PROJECT_NAME:-$(setting COMPOSE_PROJECT_NAME)}
  say "${name:-wxnderlist}"
}

# The value of a setting in .env, or in the file named after it.
setting() { [ ! -f "${2:-.env}" ] || sed -n "s/^$1=//p" "${2:-.env}" | tail -1 | tr -d "\"'"; }

# Sets a setting in .env, or removes it when the value is empty. Every other line stays as it is.
set_setting() {
  local line found=""
  [ -f .env ] || say "# Wxnderlist's settings (docs/self-hosting.md). This file holds passwords: keep it private." > .env
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in
      "$1="*) [ -n "$found" ] || [ -z "$2" ] || printf '%s=%s\n' "$1" "$2"; found=1 ;;
      *) printf '%s\n' "$line" ;;
    esac
  done < .env > .env.new || die "Couldn't write .env."
  [ -n "$found" ] || [ -z "$2" ] || printf '%s=%s\n' "$1" "$2" >> .env.new || die "Couldn't write .env."
  chmod 600 .env.new && mv .env.new .env || die "Couldn't write .env."
}
