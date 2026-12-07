#!/bin/bash
# Bartłomiej Galek

host=localhost
port=6789
conf_file="$HOME/.config/server.conf"

if [[ -f $conf_file ]]; then
    IFS= read -r conf_port < "$conf_file" || true
    conf_port=${conf_port//[[:space:]]/}
    [[ -n $conf_port ]] && port=$conf_port
fi

send_query() {
    printf '%s\n' "$1" | nc "$host" "$port"
}

case ${1-} in
    test1)
        for query in '?' INC INC '?' INC '?'; do
            send_query "$query"
        done
        ;;
    *)
        echo "Usage: ${0##*/} test1" >&2
        exit 1
        ;;
esac
