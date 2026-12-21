fetch_sub() {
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
