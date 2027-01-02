# Returned success reserves a cooldown, including for failed attempts.
reserve_action() {
  local file="$STATE_DIR/cooldowns/$1" last=0
  if [[ -f $file ]]; then
    last=$(<"$file")
    [[ $last == <-> ]] || return 1
    (( now - last >= RECOVERY_COOLDOWN_SEC )) || return 1
  fi
  print "$now" > "$file"
}

# Never infer quiet time across a missing observation, PID reuse or redeploy.
quiet_for() {
  local file="$STATE_DIR/quiet/$1" fingerprint=$2 seconds=$3 since=$now last=0 previous=''
  if [[ -s $file ]]; then
    read -r since last previous < "$file" || return 1
    [[ $since == <-> && $last == <-> ]] || return 1
    if [[ $previous != "$fingerprint" ]] || (( now - last > 480 || now <= last )); then
      since=$now
    fi
  fi
  print -r -- "$since $now $fingerprint" > "$file" || return 1
  (( now - since >= seconds ))
}

server_snapshot() {
  local pid sockets info name cpu
  local -a tree=("$@")
  # Inspect all descriptors, so no matches cannot mask an lsof error.
  sockets=$(lsof -nP -p "${(j:,:)tree}" -FpPtT 2>/dev/null) || return 1
  [[ $sockets == *TST=LISTEN* ]] || return 1
  if print -r -- "$sockets" | grep -E '^PUDP|^TST=' | grep -vq '^TST=LISTEN$'; then return 1; fi
  for pid in "$tree[@]"; do
    [[ $'\n'$sockets$'\n' == *$'\n'p${pid}$'\n'* ]] || return 1
    [[ $launchd_jobs != *" $pid "* ]] || return 1
    info=$(ps -p "$pid" -o pcpu=,comm=) || return 1
    read -r cpu name <<< "$info"
    [[ $cpu =~ '^[0-9]+([.][0-9]+)?$' && -n $name && -z ${protected_process[${name:t}]} ]] || return 1
    (( cpu < 1 )) || return 1
  done
  "$probe" activity "$@" | tr '\n' ','
  (( pipestatus[1] == 0 ))
}

recover_servers() {
  local jobs launchd_jobs pid parent elapsed command snapshot key cpu
  local -a tree
  jobs=$(launchctl list) || return 1
  launchd_jobs=" $(print -r -- "$jobs" | awk 'NR > 1 && $1 != "-" {print $1}' | tr '\n' ' ') "
  ps -U "$(id -un)" -o pid=,ppid=,etime=,command= | awk '$2 == 1 && $3 ~ /-/' | grep -E "$DEV_SERVER_PATTERN" |
    while read -r pid parent elapsed command; do
      key="server-$pid"
      tree=("$pid" $(descendants "$pid"))
      if ! snapshot=$(server_snapshot "$tree[@]"); then
        rm -f "$STATE_DIR/quiet/$key"
        continue
      fi
      quiet_for "$key" "$snapshot" $((DEV_IDLE_MIN * 60)) || continue
      [[ $(ps -p "$pid" -o ppid= | tr -d ' ') == 1 ]] || continue
      local current
      current=$(server_snapshot "$pid" $(descendants "$pid")) || continue
      [[ $current == "$snapshot" ]] || continue
      reserve_action "$key" || continue
      if kill -TERM "$tree[@]" 2>/dev/null; then
        log "TERM orphaned dev server PID $pid after $elapsed"
        notify dev-servers $ALERT_COOLDOWN_SEC "Requested shutdown of idle development server PID $pid" alert.server "pid=$pid"
      else
        log "ERROR incomplete shutdown of server PID $pid | failure.server | pid=$pid"
      fi
      track server "$pid"
    done
}

recover_docker() {
  local listing stats id name project state group cpu net disk key count signature
  local -A members labels groups blocked restarting activity
  local -a ids
  listing=$("$DOCKER" ps --all --format '{{.ID}}\t{{.Names}}\t{{.State}}\t{{.Label "com.docker.compose.project"}}') || return 1
  [[ -n $listing ]] || return 0
  while IFS=$'\t' read -r id name state project; do
    [[ $id =~ '^[a-f0-9]{12}$' && $name =~ '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$' ]] || return 1
    [[ -z $project || $project =~ '^[a-z0-9][a-z0-9_.-]*$' ]] || return 1
    group="container-$name"
    [[ -n $project ]] && group="project-$project"
    if [[ -n ${protected_container[$name]} || ( -n $project && -n ${protected_project[$project]} ) ]]; then
      blocked[$group]=1
    fi
    # A stopped container can still protect its group, but has no activity to check.
    [[ $state == (exited|created|dead) ]] && continue
    groups[$id]=$group
    labels[$id]=$name
    members[$group]+="$id "
    [[ $state == restarting ]] && restarting[$id]=1
    [[ $state == running || $state == restarting ]] || blocked[$group]=1
  done <<< "$listing"
  stats=$("$DOCKER" stats --no-stream --format '{{.ID}}\t{{.CPUPerc}}\t{{.NetIO}}\t{{.BlockIO}}') || {
    rm -f "$STATE_DIR"/quiet/docker-*(N)
    return 1
  }
  local pair='^[0-9]+([.][0-9]+)?[[:alpha:]]*B / [0-9]+([.][0-9]+)?[[:alpha:]]*B$'
  while IFS=$'\t' read -r id cpu net disk; do
    [[ -n $id && -n ${groups[$id]} && $cpu =~ '^[0-9]+([.][0-9]+)?%$' && $net =~ $pair && $disk =~ $pair ]] || continue
    (( ${cpu%\%} < DOCKER_IDLE_CPU )) && activity[$id]="$id:${net// /}:${disk// /}"
  done <<< "$stats"
  for group in ${(k)members}; do
    key="docker-$group"
    ids=(${=members[$group]})
    signature=''
    for id in ${(o)ids}; do
      if [[ -n ${restarting[$id]} && -z ${blocked[$group]} ]]; then
        count=$("$DOCKER" inspect --format '{{.RestartCount}}' "$id")
        if [[ $count == <-> ]] && (( count >= DOCKER_RESTART_LOOP )) && reserve_action "loop-${labels[$id]}"; then
          "$DOCKER" stop "$id" >/dev/null && track docker "$id" && notify "loop-$id" $ALERT_COOLDOWN_SEC "Stopped crash-looping container ${labels[$id]}" alert.loop "name=${labels[$id]}"
        fi
      fi
      [[ -n ${activity[$id]} && -z ${restarting[$id]} ]] || blocked[$group]=1
      signature+="${activity[$id]},"
    done
    if [[ -n ${blocked[$group]} ]]; then
      rm -f "$STATE_DIR/quiet/$key"
      continue
    fi
    quiet_for "$key" "$signature" $(( DOCKER_IDLE_HOURS * 3600 )) || continue
    reserve_action "$key" || continue
    if "$DOCKER" stop "$ids[@]" >/dev/null; then
      log "STOPPED idle Docker $group"
      notify "$key" 0 "Stopped idle Docker $group" alert.idle "name=$group"
    else
      log "ERROR incomplete shutdown of Docker $group | failure.stop | name=$group"
    fi
    for id in "$ids[@]"; do track docker "$id"; done
    rm -f "$STATE_DIR/quiet/$key"
  done
  return 0
}
