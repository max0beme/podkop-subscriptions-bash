#!/bin/sh
# Podkop Subscriptions installer
#   wget -qO- https://raw.githubusercontent.com/max0beme/podkop-subscriptions-sh/main/install.sh | sh
#   wget -qO- .../install.sh | sh -s -- --no-luci

BASE=${BASE:-https://raw.githubusercontent.com/max0beme/podkop-subscriptions-sh/main}
DESTDIR=${DESTDIR:-}
VIEW=www/luci-static/resources/view/podkop-subs/overview.js

fail() { echo "Error: $1" >&2; exit 1; }

# fetch <path in repository> <installed path> <mode>
fetch() {
    mkdir -p "$TMP/$(dirname "$2")" || fail "cannot create temporary directory"
    wget -q -O "$TMP/$2" "$BASE/$1" && [ -s "$TMP/$2" ] || fail "cannot download $1"
    chmod "$3" "$TMP/$2"
    echo "$2" >> "$TMP/.list"
}

main() {
    luci=1
    for arg in "$@"; do
        case $arg in
            --no-luci) luci=0 ;;
            *) fail "unknown option: $arg (available: --no-luci)" ;;
        esac
    done

    if [ $luci -eq 1 ] && [ ! -d "$DESTDIR/www/luci-static" ]; then
        echo "LuCI not found, installing without the web interface."
        luci=0
    fi

    TMP=$(mktemp -d /tmp/podkop-subs-install.XXXXXX) || fail "mktemp failed"
    trap 'rm -rf "$TMP"' EXIT

    # Download everything first, so that a network error leaves the system untouched
    fetch podkop-sub-updater.sh usr/bin/podkop-sub-updater.sh 755
    if [ $luci -eq 1 ]; then
        fetch luci/htdocs/luci-static/resources/view/podkop-subs/overview.js "$VIEW" 644
        for f in usr/share/luci/menu.d/luci-app-podkop-subs.json usr/share/rpcd/acl.d/luci-app-podkop-subs.json; do
            fetch "luci/root/$f" "$f" 644
        done
        fetch luci/root/usr/libexec/podkop-subs-run usr/libexec/podkop-subs-run 755
    fi

    while IFS= read -r f; do
        mkdir -p "$DESTDIR/$(dirname "$f")" && cp "$TMP/$f" "$DESTDIR/$f" || fail "cannot install /$f"
        chmod "$(case $f in usr/bin/*|usr/libexec/*) echo 755 ;; *) echo 644 ;; esac)" "$DESTDIR/$f"
    done < "$TMP/.list"

    # An existing subscriptions file is never overwritten
    subs="$DESTDIR/etc/config/podkop-subs"
    if [ ! -f "$subs" ]; then
        mkdir -p "$(dirname "$subs")"
        cat > "$subs" <<'CONF'
# Секция :: URL подписки :: фильтр (regex) :: ifmatch|ifnotmatch :: urltest|selector :: all|skip [:: исключить (regex)]
# RUSSIA :: http://example.org/ :: russia :: ifmatch :: urltest :: all
CONF
    fi

    if [ $luci -eq 1 ] && [ -z "$DESTDIR" ]; then
        rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
        /etc/init.d/rpcd restart
    fi

    echo "Installed: /usr/bin/podkop-sub-updater.sh"
    if [ $luci -eq 1 ]; then
        echo "Web interface: log in to LuCI again, then Services -> Podkop Subscriptions"
    else
        echo "Next: edit /etc/config/podkop-subs and run podkop-sub-updater.sh"
    fi
    for cmd in curl base64; do
        command -v "$cmd" >/dev/null 2>&1 || echo "Warning: '$cmd' is missing, install it before running the updater"
    done
    [ -f "$DESTDIR/etc/config/podkop" ] || echo "Warning: podkop config not found, install and set up podkop first"
}

main "$@"
