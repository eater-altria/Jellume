#!/bin/sh
set -eu
cd "$(dirname "$0")"
compose() {
    docker compose -p jellume-file-fixture -f compose.yaml "$@"
}
case "${1:-}" in
    up)
        python3 -B build.py
        compose up -d
        ;;
    verify) ;;
    status) compose ps -a; exit ;;
    down) compose down; exit ;;
    *) echo "Usage: [STRESS=1] [HIGH_BITRATE=1] [ADVANCED=1] [UHD=1] $0 up|verify|status|down" >&2; exit 2 ;;
esac
for pair in 'dav 8080 5268' 'smb 445 5445'; do
    set -- $pair
    test "$(compose port "$1" "$2")" = "127.0.0.1:$3"
done
unset PYTHONOPTIMIZE
uv run --no-project --with smbprotocol==1.15.0 python verify.py
compose exec -T smb smbclient //127.0.0.1/Media -U fixture%fixture-pass -m SMB2 -c 'ls' | grep '影片 中文'
compose exec -T smb smbclient //127.0.0.1/只读访客 -U '%' -m SMB2 -c 'ls' | grep 'zero.bin'
if compose exec -T smb smbclient //127.0.0.1/Media -U '%' -m SMB2 -c 'ls' >/dev/null 2>&1; then
    echo 'Unexpected guest access to the authenticated share' >&2
    exit 1
fi
