# shellcheck shell=bash
# Containers on every local runtime: Docker Desktop, Colima, OrbStack, Rancher Desktop, Podman.
# Stops containers idle for CONTAINER_IDLE_MIN (or flags them), removes stale testcontainers,
# keeps Colima capped and fresh. Never touches volumes or images.

SOCK=""
dk() { DOCKER_HOST="unix://$SOCK" with_timeout 30 docker "$@"; }

runtime_stop_cmd() { # the command that stops a runtime's VM
  case $1 in
    "Docker Desktop") quit_cmd Docker ;;
    "Rancher Desktop") quit_cmd "Rancher Desktop" ;;
    OrbStack) echo "orb stop" ;;
    Podman) echo "podman machine stop" ;;
    Colima*) p=${1#Colima (}; echo "colima stop -p ${p%)}" ;;
  esac
}
discover_runtimes() { # name<TAB>socket, one per runtime (duplicates by inode dropped)
  local s
  command -v docker >/dev/null || return 0
  {
    ls -d "$HOME"/.colima/*/docker.sock "$HOME/.docker/run/docker.sock" "$HOME/.orbstack/run/docker.sock" \
      "$HOME/.rd/docker.sock" "$HOME"/.local/share/containers/podman/machine/*/podman.sock \
      "$HOME"/.local/share/containers/podman/machine/podman.sock 2>/dev/null
    [ -n "${DOCKER_HOST:-}" ] && echo "${DOCKER_HOST#unix://}"
    env -u DOCKER_HOST docker context ls --format '{{.DockerEndpoint}}' 2>/dev/null | sed -n 's#^unix://##p'
    echo /var/run/docker.sock
  } | while read -r s; do
    [ -S "$s" ] || continue
    printf '%s\t%s\n' "$(stat -L -f %i "$s")" "$s"
  done | awk -F'\t' '!seen[$1]++ {print $2}' | while read -r s; do
    case $s in
      */.colima/*) printf 'Colima (%s)\t%s\n' "$(basename "$(dirname "$s")")" "$s" ;;
      */.docker/*) printf 'Docker Desktop\t%s\n' "$s" ;;
      */.orbstack/*) printf 'OrbStack\t%s\n' "$s" ;;
      */.rd/*) printf 'Rancher Desktop\t%s\n' "$s" ;;
      *podman*) printf 'Podman\t%s\n' "$s" ;;
      *) printf 'Docker at %s\t%s\n' "$s" "$s" ;; # may be forwarded from elsewhere: flag only
    esac
  done
}

# Container activity between samples, from the API's cumulative counters: any CPU above CONTAINER_IDLE_CPU_PCT
# or any network or disk traffic since the last sample means in use.
# containers.tsv: id<TAB>idle since<TAB>sampled at<TAB>cpu ns<TAB>net bytes<TAB>disk bytes
container_counters() { # id cpu_ns net_bytes disk_bytes for each running container on $SOCK
  local id
  dk ps -q --no-trunc 2>/dev/null | while read -r id; do
    with_timeout 10 curl -s --unix-socket "$SOCK" "http://localhost/containers/$id/stats?stream=false&one-shot=true" 2>/dev/null |
      jq -r 'select(.id != null) | [.id[0:12], (.cpu_stats.cpu_usage.total_usage // 0), ([.networks[]? | .rx_bytes + .tx_bytes] | add // 0),
        ([.blkio_stats.io_service_bytes_recursive[]? | .value] | add // 0)] | @tsv' 2>/dev/null
  done
}
sample_containers() { # sample_containers <seconds asleep since the last sample>
  local name
  [ "$STEP_CONTAINERS" = 1 ] || return 0
  discover_runtimes >"$TMP/runtimes"
  touch "$STATE/containers.tsv"
  while IFS=$'\t' read -r name SOCK; do container_counters; done <"$TMP/runtimes" |
    awk -F'\t' -v now="$NOW" -v thr="$CONTAINER_IDLE_CPU_PCT" -v gap="${1:-0}" '
    FILENAME==ARGV[1] {pi[$1]=$2; pt[$1]=$3; pc[$1]=$4; pn[$1]=$5; pd[$1]=$6; next}
    {
      k=$1; idle=""
      if ((k in pt) && gap > 0) idle=(pi[k]!="" ? pi[k]+gap : "")   # slept: no verdict, sleep is not idle time
      else if ((k in pt) && now > pt[k] && $2 >= pc[k]) {
        busy = ($2-pc[k])/1e9*100/(now-pt[k]) >= thr || $3 != pn[k] || $4 != pd[k]
        if (!busy) idle=(pi[k]!="" ? pi[k] : pt[k])
      }
      print k"\t"idle"\t"now"\t"$2"\t"$3"\t"$4
    }' "$STATE/containers.tsv" - >"$STATE/containers.tsv.new"
  mv "$STATE/containers.tsv.new" "$STATE/containers.tsv"
}
container_idle_s() { awk -F'\t' -v k="$1" -v now="$NOW" '$1!="" && length(k) && index(k,$1)==1 || index($1,k)==1 {print ($2=="" ? 0 : now-$2); f=1; exit} END{if(!f) print 0}' "$STATE/containers.tsv" 2>/dev/null; }

tidy_containers() { # tidy_containers <factor>
  local factor=${1:-1} name lock id cname keeplbl tc devc policy mem idle running since prof action
  # shellcheck disable=SC2086
  lock=$(ls -d $DOCKER_LOCK_GLOB 2>/dev/null | head -1)
  discover_runtimes >"$TMP/runtimes"
  while IFS=$'\t' read -r name SOCK; do
    if ! dk info >/dev/null 2>&1; then
      case $name in Colima*) ;; *) keep "$name: not answering, left alone" ;; esac
      continue
    fi
    # Testcontainers leftovers: exited for a day, or still running long after any test, and no test holds the lock.
    if [ -z "$lock" ] && [[ $name != "Docker at "* ]]; then
      dk ps -aq --filter label=org.testcontainers 2>/dev/null >"$TMP/tcids"
      if [ -s "$TMP/tcids" ]; then
        # shellcheck disable=SC2046
        # Same protections as other containers; reusable ones (withReuse) are dev databases; running ones follow CONTAINER_ACTION.
        dk inspect $(cat "$TMP/tcids") 2>/dev/null | jq -r --argjson ex $((TESTCONTAINER_EXITED_H * 3600)) --argjson ru $((TESTCONTAINER_RUNNING_H * 3600)) \
          --arg prot "^(${PROTECT_CONTAINERS})$" --arg act "$CONTAINER_ACTION" --arg pra "$PROTECT_RESTART_ALWAYS" '
          def t: sub("\\.[0-9]+";"") | fromdateiso8601? // now;
          .[] | (.Config.Labels // {}) as $l | (.Name | ltrimstr("/")) as $n
          | select(($l["mac-tidy.keep"] // "") != "true" and ($l | keys | any(test("reuse|hash")) | not))
          | select(($prot == "^()$") or ($n | test($prot) | not))
          | select($pra != "1" or ((.HostConfig.RestartPolicy.Name // "") | IN("always", "unless-stopped") | not))
          | select(((.State.Running|not) and ((if (.State.FinishedAt // "0001") | startswith("0001") then .Created else .State.FinishedAt end) | t) < now-$ex) or ($act == "stop" and .State.Running and (.Created | t) < now-$ru))
          | .Id[0:12]' >"$TMP/tc"
        [ -s "$TMP/tc" ] && act testcontainers 0 "remove $(wc -l <"$TMP/tc" | tr -d ' ') stale testcontainers on $name" xargs env DOCKER_HOST="unix://$SOCK" docker rm -f <"$TMP/tc"
      fi
    fi
    dk ps --no-trunc --format '{{.ID}}|{{.Names}}|{{.Label "mac-tidy.keep"}}|{{.Label "org.testcontainers"}}|{{.Label "devcontainer.local_folder"}}' 2>/dev/null >"$TMP/running"
    action=$CONTAINER_ACTION; case $name in "Docker at "*) action=flag ;; esac
    dk stats --no-stream --no-trunc --format '{{.ID}}\t{{.MemUsage}}' 2>/dev/null |
      awk -F'\t' '{split($2,m," "); v=m[1]; u=v; gsub(/[0-9.]/,"",u); sub(/[A-Za-z]+$/,"",v); f=(u ~ /^G/)?1024:(u ~ /^M/)?1:(u ~ /^k|^K/)?1/1024:0; printf "%s\t%d\n", $1, v*f}' >"$TMP/cmem"
    running=0
    while IFS='|' read -r id cname keeplbl tc devc; do
      [ -n "$id" ] || continue
      running=$((running + 1))
      [ -n "$tc" ] && continue # testcontainers: handled above by age
      policy=$(dk inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$id" 2>/dev/null)
      mem=$(awk -F'\t' -v k="$id" '$1==k{print $2}' "$TMP/cmem"); mem=${mem:-0}
      idle=$(container_idle_s "$id")
      [ "$idle" -ge $((CONTAINER_IDLE_MIN * 60 / factor)) ] || continue
      if [ "$keeplbl" = true ] || [ -n "$devc" ] || [[ $cname =~ ^(${PROTECT_CONTAINERS})$ ]]; then keep "container $cname on $name: protected"; continue; fi
      if [ "$PROTECT_RESTART_ALWAYS" = 1 ] && { [ "$policy" = always ] || [ "$policy" = unless-stopped ]; }; then
        keep "container $cname on $name: restart policy $policy"; continue
      fi
      if [ -n "$lock" ]; then keep "container $cname on $name: Docker tests hold $lock"; continue; fi
      if [ "$action" = stop ]; then
        act container "$mem" "stop container $cname on $name (idle $((idle / 60)) min, $mem MB; docker start $cname brings it back)" dk stop -t 30 "$id" &&
          running=$((running - 1))
      else
        local dcmd; dcmd="docker stop $(printf %q "$cname")"; [ "$name" = "Docker Desktop" ] || dcmd="DOCKER_HOST=$(printf %q "unix://$SOCK") $dcmd"
        flag "container $cname" "$mem" "idle $((idle / 60)) min on $name" "stop it; docker start $cname brings it back" "$dcmd"
      fi
    done <"$TMP/running"

    # A runtime with nothing running still holds its VM's memory.
    since=$(awk -F'\t' -v s="$SOCK" '$1==s{print $2}' "$STATE/runtime-empty.tsv" 2>/dev/null)
    if [ "$running" -eq 0 ]; then
      [ -n "$since" ] || since=$NOW
      case $name in
        Colima*) ;; # restarted below when needed
        *) [ $((NOW - since)) -ge $((RUNTIME_IDLE_FLAG_H * 3600)) ] &&
          flag "$name" 0 "running with no containers for $(((NOW - since) / 3600)) h" "quit $name to free its VM's memory" "$(runtime_stop_cmd "$name")" ;;
      esac
    else since=""; fi
    if [ "$DRY" = 0 ]; then
      { awk -F'\t' -v s="$SOCK" '$1!=s' "$STATE/runtime-empty.tsv" 2>/dev/null; [ -n "$since" ] && printf '%s\t%s\n' "$SOCK" "$since"; } >"$STATE/runtime-empty.tsv.new"
      mv "$STATE/runtime-empty.tsv.new" "$STATE/runtime-empty.tsv"
    fi
  done <"$TMP/runtimes"

  if command -v colima >/dev/null; then
    colima list --json 2>/dev/null | jq -r 'select(.status=="Running" and (.runtime // "docker")=="docker") | .name' >"$TMP/colima-profiles"
    while read -r prof; do [ -n "$prof" ] && tidy_colima "$prof" "$factor"; done <"$TMP/colima-profiles"
  fi
}

# ---------- Colima VM ----------
tidy_colima() { # tidy_colima <profile> <factor>
  local prof=$1 factor=$2 info cpus mem_b docker_ok=0 busy="" lock vm avail total up vm_rss since why
  local reasons=()
  SOCK="$HOME/.colima/$prof/docker.sock"
  info=$(colima list --json 2>/dev/null | jq -c --arg p "$prof" 'select(.name==$p)')
  cpus=$(jq -r .cpus <<<"$info"); mem_b=$(jq -r .memory <<<"$info")
  dk info >/dev/null 2>&1 && docker_ok=1
  [ "$docker_ok" = 1 ] && [ "$DRY" = 0 ] && rm -f "$STATE/docker-down-since.$prof"
  # shellcheck disable=SC2086
  lock=$(ls -d $DOCKER_LOCK_GLOB 2>/dev/null | head -1)
  [ "$docker_ok" = 1 ] && busy=$(dk ps --format '{{.Names}}' 2>/dev/null | grep -vxE "${COLIMA_IGNORE_CONTAINERS// /|}" | tr '\n' ' ')
  # Builds, pulls and tests don't show in docker ps.
  busy="$busy$(awk -F'\t' -v pp="$(awk -F'\t' '$6 ~ /^pantsd \[/{printf "%s ", $1}' "$TMP/procs")" '
    BEGIN{n=split(pp,a," "); for(i=1;i<=n;i++) pd[a[i]]=1}
    ($2 in pd) || $6 ~ /^([^ ]*\/)?(docker|com\.docker\.cli|docker-buildx|docker-compose|nerdctl|pytest|native_client|go)( |$)/ || $6 ~ /^([^ ]*\/)?python[0-9.]*( -[^ ]+)* [^ ]*pytest/ {split($6,c," "); n=c[1]; sub(/.*\//,"",n); printf "%s(%s) ", n, $1}' "$TMP/procs" | cut -c1-120)"

  vm=$(with_timeout 20 colima ssh -p "$prof" -- sh -c 'cut -d" " -f1 /proc/uptime; grep -E "^(MemTotal|MemAvailable):" /proc/meminfo' 2>/dev/null)
  up=$(sed -n 1p <<<"$vm" | cut -d. -f1)
  total=$(awk '/MemTotal/{print $2}' <<<"$vm"); avail=$(awk '/MemAvailable/{print $2}' <<<"$vm")
  vm_rss=$(awk -F'\t' '$6 ~ /com.apple.Virtualization.VirtualMachine/ {s+=$4} END{print s+0}' "$TMP/procs")

  if [ "$docker_ok" = 0 ]; then
    # Only a daemon silent across two checks is wedged; until then, and while anything may be using it, wait.
    since=$(cat "$STATE/docker-down-since.$prof" 2>/dev/null)
    [ -n "$since" ] || { since=$NOW; [ "$DRY" = 1 ] || echo "$since" >"$STATE/docker-down-since.$prof"; }
    if [ $((NOW - since)) -ge 240 ]; then reasons+=("Docker not answering for $(((NOW - since) / 60)) min")
    else keep "Colima ($prof): Docker not answering; restart if still silent at the next check"; fi
  fi
  # Growing the VM while memory is tight would make things worse: hold the memory change (decided once).
  local hold=0 smem=""
  [ -n "$COLIMA_MEMORY" ] && [ -n "$mem_b" ] && [ "$mem_b" -lt $((COLIMA_MEMORY * 1073741824)) ] &&
    { [ "$(mem_pressure)" -ge 2 ] || [ "$(swap_used_mb)" -ge "$(flag_swap_mb)" ] || flag_zone; } && hold=1
  if [ "$hold" = 1 ]; then smem=$((mem_b / 1073741824)); else smem=$COLIMA_MEMORY; fi
  if [ -n "$COLIMA_CPU" ] && [ -n "$COLIMA_MEMORY" ] && [ -n "$mem_b" ] && { [ "$cpus" != "$COLIMA_CPU" ] || [ "$mem_b" != $((smem * 1073741824)) ]; }; then
    reasons+=("cap ${cpus} CPU/$((mem_b / 1073741824)) GB -> ${COLIMA_CPU}/${smem}")
  fi
  [ "$hold" = 1 ] && keep "Colima ($prof) growing to ${COLIMA_MEMORY} GB postponed: memory is tight"
  [ -n "$total" ] && [ $((avail * 100 / total)) -lt "$COLIMA_MIN_AVAIL_PCT" ] && reasons+=("VM $((avail * 100 / total))% free")
  [ -n "$up" ] && [ "$up" -gt $((COLIMA_MAX_UPTIME_H * 3600)) ] && reasons+=("up $((up / 3600)) h")
  [ "$factor" -gt 1 ] && [ "$vm_rss" -gt 1572864 ] && reasons+=("Mac low on memory, VM holds $((vm_rss / 1048576)) GB")

  if [ ${#reasons[@]} -gt 0 ]; then
    why=$(IFS=,; echo "${reasons[*]}")
    if [ -n "$lock" ]; then keep "Colima ($prof) restart ($why) skipped: Docker tests hold $lock"; return; fi
    if [ -n "$busy" ]; then keep "Colima ($prof) restart ($why) skipped: in use by $busy"; return; fi
    local start=(colima start -p "$prof")
    [ -n "$COLIMA_CPU" ] && [ -n "$COLIMA_MEMORY" ] && start+=(--cpu "$COLIMA_CPU" --memory "$smem")
    act colima "$(mb "$vm_rss")" "stop Colima ($prof): $why" with_timeout 180 colima stop -p "$prof"
    act colima 0 "start Colima ($prof)${COLIMA_CPU:+ at $COLIMA_CPU CPU / $smem GB}" with_timeout 300 "${start[@]}"
    if [ "$DRY" = 0 ]; then
      if dk info >/dev/null 2>&1; then rm -f "$STATE/docker-down-since.$prof"
      else notify "Colima did not come back" "Run: ${start[*]} (see $LOG)"; fi
    fi
    return
  fi
  # Freshen without a restart: hand page cache back inside the VM. Not counted as an action.
  [ "$DRY" = 1 ] || with_timeout 30 colima ssh -p "$prof" -- sudo sh -c 'sync; echo 3 > /proc/sys/vm/drop_caches' >/dev/null 2>&1 || true
}
