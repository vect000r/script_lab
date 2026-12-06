#!/bin/bash
# Bartłomiej Galek

script_dir="$(cd "$(dirname "$0")" && pwd)"
counter_file="$script_dir/counter.txt"

read_counter() {
    local value=0
    if [[ -f $counter_file ]]; then
        IFS= read -r value < "$counter_file" || true
    fi
    [[ $value =~ ^[0-9]+$ ]] || value=0
    printf '%s\n' "$value"
}

if [[ ${1-} == --handle ]]; then
    IFS= read -r line || exit 0
    line=${line%$'\r'}
    case $line in
        '?')
            read_counter
            ;;
        INC)
            value=$(read_counter)
            printf '%s\n' "$((value + 1))" > "$counter_file"
            ;;
        *)
            echo "Unknown query: $line" >&2
            ;;
    esac
    exit 0
fi

usage() {
    echo "Usage: ${0##*/} [-p PORT]" >&2
    exit 1
}

port=6789

while getopts ':p:' opt; do
    case $opt in
        p) port=$OPTARG ;;
        *) usage ;;
    esac
done
shift $((OPTIND - 1))
[[ $# -eq 0 ]] || usage

if [[ ! $port =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
    echo "Invalid port: $port" >&2
    exit 1
fi

if ! command -v socat >/dev/null 2>&1; then
    echo "socat is required" >&2
    exit 1
fi

cd "$script_dir" || exit 1

child=
trap '[[ -n $child ]] && kill "$child" 2>/dev/null && wait "$child"; exit 0' TERM INT HUP

socat "TCP-LISTEN:$port,reuseaddr,fork,max-children=1" \
    EXEC:'bash ./server.sh --handle' 2>/dev/null &
child=$!
wait "$child"
rc=$?

if (( rc != 0 )); then
    echo "Port $port is unavailable" >&2
    exit 1
fi
