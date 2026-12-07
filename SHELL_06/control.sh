#!/bin/bash
# Bartłomiej Galek

script_dir="$(cd "$(dirname "$0")" && pwd)"
pid_file="$script_dir/server.pid"
conf_file="$HOME/.config/server.conf"
default_port=6789

usage() {
    echo "Usage: ${0##*/} start [PORT] | stop | restart [PORT] | status" >&2
    exit 1
}

running_pid() {
    local pid
    [[ -f $pid_file ]] || return 1
    IFS= read -r pid < "$pid_file" || true
    if [[ $pid =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
        printf '%s\n' "$pid"
        return 0
    fi
    rm -f -- "$pid_file"
    return 1
}

choose_port() {
    local port=$default_port
    if [[ -n ${1-} ]]; then
        port=$1
    elif [[ -f $conf_file ]]; then
        IFS= read -r port < "$conf_file" || true
        port=${port//[[:space:]]/}
    fi
    if [[ ! $port =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
        echo "Invalid port: $port" >&2
        return 1
    fi
    printf '%s\n' "$port"
}

do_start() {
    local port pid err_file i
    running_pid >/dev/null && return 0
    port=$(choose_port "${1-}") || return 1

    err_file=$(mktemp) || return 1
    "$script_dir/server.sh" -p "$port" </dev/null >/dev/null 2>"$err_file" &
    pid=$!
    printf '%s\n' "$pid" > "$pid_file"

    for (( i = 0; i < 50; i++ )); do
        sleep 0.1
        if ! kill -0 "$pid" 2>/dev/null; then
            cat -- "$err_file" >&2
            rm -f -- "$err_file" "$pid_file"
            return 1
        fi
        if socat -u OPEN:/dev/null "TCP:localhost:$port" 2>/dev/null; then
            sleep 0.1
            if kill -0 "$pid" 2>/dev/null; then
                rm -f -- "$err_file"
                return 0
            fi
        fi
    done

    if ! kill -0 "$pid" 2>/dev/null; then
        cat -- "$err_file" >&2
        rm -f -- "$err_file" "$pid_file"
        return 1
    fi

    rm -f -- "$err_file"
    echo "Server did not start listening on port $port" >&2
    return 1
}

do_stop() {
    local pid i
    pid=$(running_pid) || return 0
    kill "$pid" 2>/dev/null
    for (( i = 0; i < 50; i++ )); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
        echo "Server (PID $pid) did not stop" >&2
        return 1
    fi
    rm -f -- "$pid_file"
}

do_status() {
    running_pid
    return 0
}

[[ $# -ge 1 ]] || usage
command=$1
shift

case $command in
    start)
        [[ $# -le 1 ]] || usage
        do_start "$@"
        ;;
    stop)
        [[ $# -eq 0 ]] || usage
        do_stop
        ;;
    restart)
        [[ $# -le 1 ]] || usage
        do_stop && do_start "$@"
        ;;
    status)
        [[ $# -eq 0 ]] || usage
        do_status
        ;;
    *)
        usage
        ;;
esac
