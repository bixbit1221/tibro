#!/bin/sh
# После обновления подписки: та же нода (по имени), новый номер, перезапуск если конфиг изменился
CONF="/etc/tibro/tibro.conf"; NODES_DIR="/etc/tibro/nodes"; LOG="/var/log/tibro.log"; STATE="/tmp/tibro-wd"
log() { echo "[$(date '+%H:%M:%S')] [resync] $1" >> "$LOG"; }
. "$CONF"
f="$NODES_DIR/$ACTIVE_PROVIDER.json"
[ -s "$f" ] || exit 0
mkdir -p "$STATE"; rm -f "$STATE"/ban.*
if [ -z "$ACTIVE_NAME" ]; then
    n=$(jsonfilter -q -i "$f" -e "@[$ACTIVE_NODE].name" | tr -d '/&|\\$`"')
    if [ -n "$n" ]; then
        grep -q '^ACTIVE_NAME=' "$CONF" || echo 'ACTIVE_NAME=""' >> "$CONF"
        sed -i "s/^ACTIVE_NAME=.*/ACTIVE_NAME=\"$n\"/" "$CONF"
    fi
    exit 0
fi
idx=$(jsonfilter -q -i "$f" -e '@[*].name' | tr -d '/&|\\$`"' | awk -v n="$ACTIVE_NAME" '$0==n{print NR-1; exit}')
if [ -z "$idx" ]; then log "нода \"$ACTIVE_NAME\" исчезла из подписки $ACTIVE_PROVIDER - решит сторож"; exit 0; fi
if [ "$idx" != "$ACTIVE_NODE" ]; then
    log "нода \"$ACTIVE_NAME\": номер $ACTIVE_NODE -> $idx"
    sed -i "s/^ACTIVE_NODE=.*/ACTIVE_NODE=\"$idx\"/" "$CONF"
fi
sh /etc/tibro/build-config.sh "$f" "$idx" > /tmp/resync.json 2>/dev/null || exit 0
if [ "$(md5sum < /tmp/resync.json)" != "$(md5sum < /etc/tibro/config.json)" ]; then
    log "конфиг ноды \"$ACTIVE_NAME\" изменился - перезапуск"
    sh /etc/tibro/switch-node.sh "$ACTIVE_PROVIDER" "$idx" >/dev/null 2>&1
fi
rm -f /tmp/resync.json
