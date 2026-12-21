fetch_sub() {
    [ -z "$1" ] && return 0
    fetch_sub_orig "$1" "$2" "$3"
    if [ ! -s "$3" ]; then
        h=$(echo "$1" | sed 's|^[a-z]*://||;s|[/:].*||')
        d=$(curl -s -m 6 --resolve dns.google:443:8.8.8.8 "https://dns.google/resolve?name=${h}&type=A" | grep -o '"type":1,"TTL":[0-9]*,"data":"[0-9.]*"' | head -1 | grep -o '[0-9]*\.[0-9]*\.[0-9]*\.[0-9]*')
        [ -n "$d" ] && curl -s --connect-timeout 8 --max-time 25 --resolve "${h}:443:${d}" -A "xray" "$1" -o "$3"
    fi
}

b64u() {
    x=$(echo "$1" | tr '_-' '/+' | tr -d '\r\n ')
    r=$(( ${#x} % 4 ))
    [ "$r" = 2 ] && x="${x}=="
    [ "$r" = 3 ] && x="${x}="
    b64decode "$x"
}

emit_node() {
    [ "$first" = "1" ] && first=0 || echo ',' >> "$outfile"
    cat >> "$outfile" << EOF
{
  "name": "$1",
  "protocol": "$2",
  "uuid": "$3",
  "password": "$4",
  "host": "$5",
  "port": $6,
  "transport": "$7",
  "security": "$8",
  "sni": "$9",
  "path": "${10}",
  "wsHost": "${11}",
  "serviceName": "${12}",
  "authority": "${13}",
  "up": "${14}",
  "down": "${15}"
}
EOF
}

json_str() {
    v=$(echo "$1" | grep -o "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 | sed 's/^"[A-Za-z0-9_]*"[[:space:]]*:[[:space:]]*"//;s/"$//')
    [ -z "$v" ] && v=$(echo "$1" | grep -o "\"$2\"[[:space:]]*:[[:space:]]*[0-9]*" | head -1 | sed 's/^"[A-Za-z0-9_]*"[[:space:]]*:[[:space:]]*//')
    echo "$v"
}
