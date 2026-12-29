#!/bin/sh
set -eu
caller=$PWD
cd "$(dirname "$0")"
umask 077
LAB_VERSION=26.7
if [ "$#" -gt 0 ] && [ "${1#[0-9]}" != "$1" ]; then
    LAB_VERSION=$1
    shift
fi
row=$(awk -v v="$LAB_VERSION" '$1 == v { print; exit }' versions)
[ -n "$row" ] || { echo "Unknown version. See Tests/Lab/versions." >&2; exit 1; }
read -r LAB_VERSION LAB_PORT _ <<EOF
$row
EOF
LAB_ID=$(echo "$LAB_VERSION" | tr -d .)
export LAB_VERSION LAB_PORT LAB_ID
dir=lab/$LAB_VERSION
config=lab/$LAB_VERSION.iso-path
LAB_ISO=$PWD/$dir/installer.iso
if [ -f "$config" ]; then
    IFS= read -r LAB_ISO < "$config"
fi
export LAB_ISO
monitor() {
    printf '%s\n' "$1" | docker compose exec -T firewall socat -t 1 - UNIX-CONNECT:/tmp/monitor,retry=10,interval=0.2
}
offline() {
    running=$(docker compose ps -q firewall)
    if [ -n "$running" ]; then
        echo "Shut down the VM before accessing its disk." >&2
        exit 1
    fi
}
login_page() {
    curl --noproxy '*' -kfsS --max-time 15 "https://127.0.0.1:$LAB_PORT/" |
        grep -qi '<title>.*OPNsense' || { echo "OPNsense login unavailable on port $LAB_PORT" >&2; return 1; }
    echo "$LAB_VERSION login available at https://127.0.0.1:$LAB_PORT/"
}
probe() {
    # Keep the serial connection open beyond the guest's six-second timeout.
    { printf 'probe\n'; sleep 8; } | docker compose exec -T firewall socat - "UNIX-CONNECT:/tmp/$1.console"
}
case "${1:-}" in
    init)
        mkdir -p "$dir"
        if [ "$#" -gt 1 ] || [ ! -f "$LAB_ISO" ]; then
            media=${2:-$HOME/Downloads}
            case "$media" in /*) ;; *) media=$caller/$media ;; esac
            python3 scripts/import-isos.py --version "$LAB_VERSION" "$media"
        fi
        if [ ! -f "$dir/system.qcow2" ]; then
            qemu-img create -f qcow2 "$dir/system.qcow2" 8G
        fi
        ;;
    start)
        test -f "$dir/system.qcow2" || { echo "Run ./lab.sh init first."; exit 1; }
        if [ ! -f "$LAB_ISO" ] || [ ! -r "$LAB_ISO" ]; then
            echo "Missing installer. Run ./lab.sh $LAB_VERSION init /path/to/media" >&2
            exit 1
        fi
        expected=$(awk -v v="$LAB_VERSION" '$1 == v { print $2 }' iso.sha256)
        printf '%s  %s\n' "$expected" "$LAB_ISO" | shasum -a 256 -c -
        offline
        docker compose up -d --build
        ;;
    stop)
        monitor system_powerdown >/dev/null
        docker compose wait firewall
        ;;
    status)
        docker compose ps -a
        login_page
        ;;
    screen)
        monitor 'screendump /lab/console.ppm' >/dev/null
        python3 -c 'from PIL import Image; import sys; Image.open(sys.argv[1]).save(sys.argv[2])' "$dir/console.ppm" "$dir/console.png"
        echo "$PWD/$dir/console.png"
        ;;
    key)
        shift
        for key do
            case "$key" in *[!a-z0-9_-]*|'') echo "Invalid key" >&2; exit 1 ;; esac
            monitor "sendkey $key" >/dev/null
        done
        ;;
    type)
        # Read from stdin so passwords stay out of shell history and process arguments.
        if [ -t 0 ]; then
            printf 'Enter a line of lowercase letters or digits (hidden): ' >&2
            mode=$(stty -g)
            trap 'stty "$mode"' EXIT
            trap 'exit 1' INT TERM HUP
            stty -echo
        fi
        IFS= read -r line
        if [ -t 0 ]; then stty "$mode"; echo >&2; fi
        case "$line" in
            *[!a-z0-9]*|'') echo "Use lowercase letters and digits only." >&2; exit 1 ;;
        esac
        {
            printf '%s\n' "$line" | fold -w 1 | while IFS= read -r c; do
                printf 'sendkey %s 50\n' "$c"
                sleep 0.15
            done
            printf 'sendkey ret\n'
        } | docker compose exec -T firewall socat - UNIX-CONNECT:/tmp/monitor >/dev/null
        ;;
    outbound|inbound)
        case "$1" in
            outbound) side=lan; expected=msense-wan ;;
            inbound) side=wan; expected=msense-lan ;;
        esac
        result=$(probe "$side")
        printf '%s\n' "$result"
        echo "$result" | grep -q "$expected"
        ;;
    smoke)
        login_page
        outbound=$(probe lan)
        echo "$outbound" | grep -q msense-wan || { echo "$outbound" >&2; exit 1; }
        echo "LAN client reached the WAN server"
        inbound=$(probe wan)
        echo "$inbound" | grep -q 'download timed out' || { echo "$inbound" >&2; exit 1; }
        echo "Unsolicited WAN connection timed out"
        ;;
    snapshot)
        offline
        qemu-img snapshot -c "baseline-$(date +%Y%m%d-%H%M%S)" "$dir/system.qcow2"
        qemu-img snapshot -l "$dir/system.qcow2"
        ;;
    *) echo "Usage: ./lab.sh [version] {smoke|outbound|inbound|init [directory|image]|start|status|screen|type|key KEY...|stop|snapshot}"; exit 1 ;;
esac
