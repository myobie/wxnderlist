# For bin/self-host: putting a backup on a machine that has no Wxnderlist yet.
#
# It never replaces a server. Before it makes anything it checks there's no data and no .env
# here, and then makes .restoring. When it fails, it removes what it made since, and only that.

restore() {
  local from=$1 old_url trouble=""
  nothing_here
  [ -r "$from/checksums" ] || die "There's no backup in $from that you can read. Nothing was changed."
  [ "$(checksums "$from" 2>/dev/null)" = "$(cat "$from/checksums")" ] || die "The backup in $from is damaged or not whole. Nothing was changed."
  mkdir .restoring || die "Couldn't start. Nothing was changed."
  restoring=1
  trap undo_restore EXIT

  ask_settings "$from/env"
  # Docker Compose takes settings of its own from .env, such as which files say what to run, and
  # any program on this machine could be in those. A backup doesn't get to say that. Compose reads
  # them in more places than the start of a line, so a line that has one anywhere stays behind.
  LC_ALL=C sed -e '/COMPOSE_/d' -e '/DOCKER_/d' "$from/env" > .env || die "Couldn't write .env."
  ! LC_ALL=C grep -qaE 'COMPOSE_|DOCKER_' "$from/env" || say "The backup has settings for Docker itself (COMPOSE_… or DOCKER_…). They weren't taken over."
  old_url=$(public_url)
  write_settings
  # The apps see it's new, and ask people to sign out and in again (docs/self-hosting.md).
  # Nothing is lost in a move, so the apps just go on.
  [ -n "$moving" ] || set_setting WX_RESTORED "$(openssl rand -hex 8)"
  build
  ! has_data || die_and_keep "Something else set up Wxnderlist here meanwhile, so the restore stopped."
  restoring=made

  start db
  say "Restoring the database"
  $compose exec -T db pg_restore -U wx -d wxnderlist --no-owner --exit-on-error < "$from/database.dump" || die "Couldn't restore the database."
  same_rows "$from/database.dump" || trouble=1

  say "Restoring the files"
  run $compose up --no-start storage &&
    in_storage "$($compose ps -aq storage)" 'tar xz' < "$from/files.tgz" || die "Couldn't restore the files."
  start storage
  # Garage's own steps after putting back a snapshot: check its tables and blocks.
  $compose exec -T -e RUST_LOG=error storage /garage repair --yes tables </dev/null >/dev/null
  $compose exec -T -e RUST_LOG=error storage /garage repair --yes blocks </dev/null >/dev/null
  same_files || trouble=1

  start # a backup needs the version of Wxnderlist it was made with, or a newer one
  ask_server "backup_forgotten()" >/dev/null # its last backup was the old server's
  trap - EXIT
  rmdir .restoring

  say ""
  say_moved "$old_url"
  wait_for_https
  status || trouble=1
  say "" "Restored. Check it yourself before you send anyone here:" \
    "  1. Sign in. To make a link: bin/self-host sign-in-link <your email>" \
    "  2. Open a shared list from the last few days. Look at its newest to-dos, and at who's on it." \
    "  3. Open an attached file." \
    "Until then, keep the old server and this backup." \
    "$([ -n "$moving" ] &&
      echo "At the same address, nobody has to sign in again." ||
      echo "What changed after this backup is lost here. The Mac and iPhone apps say so when they connect, and ask people to sign out and in again.")" \
    "Nightly backups aren't on here yet. To turn them on: bin/self-host backup --nightly"
  [ -z "$trouble" ] || die "" "Something above isn't right. Don't send anyone here yet."
}

# Refuses when there's anything of Wxnderlist's here.
nothing_here() {
  not_half_restored
  if has_data || [ -f .env ]; then
    die "Wxnderlist is already on this machine, so nothing was restored and nothing was changed." \
      "Restore on a machine without it: a new one, or a virtual machine." \
      "To go back to an older backup, restore it there, check it, and then send people there."
  fi
}

# .restoring is still here when a restore was cut off with no chance to clean up (the power went,
# or kill -9). It's a person who removes that, not this script.
not_half_restored() {
  [ ! -d .restoring ] || die "A restore on this machine was cut off halfway, or is still running. Nothing was changed." \
    "There was no Wxnderlist here before it, and it wasn't finished. If it isn't running any more," \
    "remove what it left, then restore again:" \
    "  $compose down --volumes" "  rm -r .env .restoring"
}

undo_restore() {
  trap - EXIT
  trap '' INT TERM HUP
  say "" "The restore stopped before it was done." >&2
  if [ "$restoring" = made ]; then
    stop_children
    $docker rm -f "$(project)-files-$$" >/dev/null 2>&1
    if ! $compose down --volumes </dev/null >/dev/null 2>&1 || has_data; then
      say "Couldn't remove what it had made. Remove it, then restore again:" "  $compose down --volumes" "  rm -r .env .restoring" >&2
      exit 1
    fi
  fi
  rm -f .env .env.new
  rmdir .restoring
  say "What it had made here is removed. The backup is untouched. When the problem is fixed, run it again." >&2
  exit 1
}

# When only this script was stopped, the docker command it was waiting for is still running, and
# could make more. Waits until it's gone (compose can take a few seconds to stop).
stop_children() {
  local tries=120 sudo=""
  [ "${docker%% *}" != sudo ] || sudo="sudo -n"
  while pgrep -P $$ >/dev/null && [ $tries -gt 0 ]; do
    $sudo pkill -TERM -P $$
    tries=$((tries - 1))
    sleep 0.5
  done
}

# Stops without removing anything that belongs to someone else.
die_and_keep() {
  trap - EXIT
  rm -f .env
  rmdir .restoring
  die "$@"
}

# Compares the rows of every table in the dump with the restored database, before the server starts.
same_rows() {
  local dump here people lists todos
  say "Checking the database"
  dump=$($compose exec -T db sh -c 'pg_restore --data-only -f - | awk '"'"'
    /^COPY public\.[a-z_0-9]+ / && !rows { table = substr($2, 8); rows = 1; n = 0; next }
    rows && /^\\\.$/ { print table, n; rows = 0; next }
    rows { n++ }'"'" < "$1" | LC_ALL=C sort)
  here=$(say "$dump" | sed "s/\(.*\) .*/select '\1 ' || count(*) from public.\1;/" |
    $compose exec -T db psql -U wx -d wxnderlist -At | LC_ALL=C sort)
  if [ -z "$dump" ] || [ "$dump" != "$here" ]; then
    say "The database isn't the same as in the backup. < is the backup, > is this server:"
    diff <(say "$dump") <(say "$here") | grep '^[<>]'
    return 1
  fi
  people=$(say "$dump" | sed -n 's/^users //p') lists=$(say "$dump" | sed -n 's/^lists //p') todos=$(say "$dump" | sed -n 's/^tasks //p')
  say "  Every table has as many rows as in the backup: $people people and agents, $lists lists, $todos to-dos (deleted ones too)."
}

# Every file the database names is in storage, with the right size (Wx.Release.check_files).
same_files() {
  local said
  say "Checking the files"
  said=$($compose run --rm --no-deps -T --entrypoint /app/bin/wxnderlist app eval "Wx.Release.check_files()" </dev/null 2>/dev/null | grep "^files ")
  case $said in
    "files "*" missing 0") say "  All $(say "$said" | cut -d ' ' -f 2) files are here, with the right size." ;;
    "files "*) say "  $(say "$said" | cut -d ' ' -f 4) of $(say "$said" | cut -d ' ' -f 2) files aren't in this backup, or aren't whole."; return 1 ;;
    *) say "  Couldn't check them."; return 1 ;;
  esac
}
