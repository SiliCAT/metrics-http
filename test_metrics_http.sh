#!/bin/bash
# Offline contract tests; no Python, root or installation.
set -euo pipefail
export LC_ALL=C
cd -- "$(dirname -- "$0")"
program=$PWD/usr/local/libexec/metrics-http
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
get=$'GET /metrics HTTP/1.1\r\nHost: localhost\r\n\r\n'
count=0
pass() { printf 'PASS %s\n' "$1"; (( ++count )); }
check() {
    local label=$1 expected=$2 request=$3 body=$4 reason type allow=''
    shift 4
    case $expected in
        200) reason=OK; type='text/plain; version=0.0.4; charset=utf-8' ;;
        400) reason='Bad Request' ;;
        404) reason='Not Found' ;;
        405) reason='Method Not Allowed'; allow=$'Allow: GET\r\n' ;;
        503) reason='Service Unavailable' ;;
    esac
    if [[ $expected != 200 ]]; then
        type='text/plain; charset=utf-8'; body=$reason$'\n'
    fi
    printf '%s' "$request" | "$program" "$@" > "$tmp/actual" 2> "$tmp/stderr"
    printf 'HTTP/1.1 %s %s\r\nContent-Type: %s\r\nContent-Length: %s\r\nConnection: close\r\n%s\r\n%s' \
        "$expected" "$reason" "$type" "${#body}" "$allow" "$body" > "$tmp/expected"
    if ! cmp -s "$tmp/expected" "$tmp/actual"; then
        printf 'FAIL %s\n' "$label" >&2; head -c 300 "$tmp/actual" >&2; cat "$tmp/stderr" >&2; exit 1
    fi
    pass "$label"
}
check http11 200 "$get" $'demo 1\n' /usr/bin/printf 'demo 1\n'
check http10 200 $'GET /metrics HTTP/1.0\r\n\r\n' $'demo 1\n' /usr/bin/echo 'demo 1'
check whitespace 200 $'GET /metrics HTTP/1.1\r\nhOsT:\t localhost \t\r\nContent-Length: 0\r\n\r\n' '' /usr/bin/true
check utf8_and_final_lfs 200 "$get" $'# 中文\nmetric 1\n\n' /usr/bin/printf '# 中文\nmetric 1\n\n'
check literal_argv 200 "$get" $'# $(false); " literal\n' /usr/bin/printf '%s\n' '# $(false); " literal'
check collector_stdin 200 "$get" $'demo 1\n' /bin/bash -c 'if read -r; then exit 1; fi; echo "demo 1"'
check collector_stderr 200 "$get" $'demo 1\n' /bin/bash -c 'echo diagnostic >&2; echo "demo 1"'
grep -qx diagnostic "$tmp/stderr"
reject() {
    check "$1" "$2" "$3" '' /bin/bash -c 'echo executed > "$1"; exit 1' -- "$tmp/executed"
    [[ ! -e $tmp/executed ]]
}
reject post 405 $'POST /metrics HTTP/1.1\r\nHost: localhost\r\n\r\n'
reject other_path 404 $'GET /other HTTP/1.0\r\n\r\n'
reject query_string 404 $'GET /metrics?x=1 HTTP/1.0\r\n\r\n'
reject no_host 400 $'GET /metrics HTTP/1.1\r\n\r\n'
reject empty_host 400 $'GET /metrics HTTP/1.1\r\nHost: \t \r\n\r\n'
reject duplicate_host 400 $'GET /metrics HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n'
reject bad_header 400 $'GET /metrics HTTP/1.0\r\nHost : x\r\n\r\n'
reject bare_lf 400 $'GET /metrics HTTP/1.0\n\n'
reject nonzero_length 400 $'GET /metrics HTTP/1.0\r\nContent-Length: 1\r\n\r\n'
reject duplicate_length 400 $'GET /metrics HTTP/1.0\r\nContent-Length: 0\r\nContent-Length: 0\r\n\r\n'
reject transfer_encoding 400 $'GET /metrics HTTP/1.0\r\nTransfer-Encoding: chunked\r\n\r\n'
reject header_ctl 400 $'GET /metrics HTTP/1.0\r\nX: a\177b\r\n\r\n'
filler=$(head -c 2100 /dev/zero | tr '\000' x)
reject request_line_limit 400 "GET /$filler HTTP/1.0"$'\r\n\r\n'
prefix=$'GET /metrics HTTP/1.0\r\nX: '; suffix=$'\r\n\r\n'
filler=$(head -c "$((8192-${#prefix}-${#suffix}))" /dev/zero | tr '\000' x)
check exact_header_limit 200 "$prefix$filler$suffix" '' /usr/bin/true
reject header_limit 400 "$prefix${filler}x$suffix"
printf 'GET /metrics HTTP/1.0\r\nX: a\0b\r\n\r\n' > "$tmp/request"
"$program" /bin/bash -c 'echo executed > "$1"' -- "$tmp/executed" < "$tmp/request" > "$tmp/actual"
grep -aq '^HTTP/1.1 400 ' "$tmp/actual"; [[ ! -e $tmp/executed ]]; pass request_nul
check collector_nonzero 503 "$get" '' /bin/bash -c 'echo "partial 1"; exit 7'
check collector_missing 503 "$get" '' /nonexistent/metrics-http-test
check collector_nul 503 "$get" '' /usr/bin/printf 'metric 1\n\0'
check no_final_lf 503 "$get" '' /usr/bin/printf 'metric 1'
filler=$(head -c 1048575 /dev/zero | tr '\000' x)
check exact_body_limit 200 "$get" "$filler"$'\n' /bin/bash -c 'head -c 1048575 /dev/zero | tr "\000" x; printf "\n"'
check body_limit 503 "$get" '' /bin/bash -c 'head -c 1048576 /dev/zero | tr "\000" x; printf "\n"'
check collector_timeout 503 "$get" '' /bin/bash -c 'echo "partial 1"; sleep 20'
check inherited_pipe_timeout 503 "$get" '' /bin/bash -c '(sleep 20) & echo "partial 1"'
{ printf 'GET /metrics'; sleep 3; } | "$program" /usr/bin/true > "$tmp/actual"
grep -aq '^HTTP/1.1 400 ' "$tmp/actual"; pass slow_request
set +e
printf '%s' "$get" | "$program" /bin/bash -c 'head -c 1048575 /dev/zero | tr "\000" x; printf "\n"' 2> "$tmp/stderr" | sleep 3
rcs=("${PIPESTATUS[@]}")
set -e
[[ ${rcs[1]} == 1 ]]; grep -q 'response failed or timed out' "$tmp/stderr"; pass blocked_response
for i in 1 2; do
    printf '%s' "$get" | "$program" /bin/bash -c 'printf "demo %s\n" "$EPOCHREALTIME"' > "$tmp/fresh$i"
done
! cmp -s "$tmp/fresh1" "$tmp/fresh2"; pass fresh_collection
printf 'ALL PASS (%s cases)\n' "$count"
