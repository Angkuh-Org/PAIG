#!/bin/sh
# End-to-end smoke test: real rustc binary + mock upstream.
# TODO(paig): optional credentialed smoke test against real upstreams; keep the
# default suite deterministic and mock-only.
# TODO(paig): cover conflicting Content-Length, IPv6 Host on the wire, POST
# no-transport-retry, pooled timeout reset, auth-export timeout/overflow,
# OpenCode 3xx mapping, and stream_error_status.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
PORT=${PAIG_TEST_PORT:-18899}
MOCK_PORT=${PAIG_MOCK_PORT:-19090}
TLS_PORT=${PAIG_TLS_PORT:-19443}
TLS_PAIG_PORT=${PAIG_TLS_PAIG_PORT:-18901}
TLS_EXPIRED_PORT=${PAIG_TLS_EXPIRED_PORT:-19444}
TLS_EXPIRED_PAIG_PORT=${PAIG_TLS_EXPIRED_PAIG_PORT:-18904}
ZEN_MOCK_PORT=${PAIG_ZEN_MOCK_PORT:-19091}
ZEN_PAIG_PORT=${PAIG_ZEN_PAIG_PORT:-18906}
TMP=$(mktemp -d /tmp/paig-it.XXXXXX)
PAIG_PID=
MOCK_PID=
TLS_PAIG_PID=
TLS_PID=
TLS_EXPIRED_PAIG_PID=
TLS_EXPIRED_PID=
ZEN_MOCK_PID=
ZEN_PAIG_PID=
FOREIGN_PID=
DAEMON_HOME=
cleanup() {
    if [ -n "$DAEMON_HOME" ] && [ -f "$DAEMON_HOME/.paig/paig.pid" ]; then
        kill "$(cat "$DAEMON_HOME/.paig/paig.pid" 2>/dev/null)" 2>/dev/null || true
    fi
    [ -n "$FOREIGN_PID" ] && kill "$FOREIGN_PID" 2>/dev/null || true
    [ -n "$ZEN_PAIG_PID" ] && kill "$ZEN_PAIG_PID" 2>/dev/null || true
    [ -n "$ZEN_MOCK_PID" ] && kill "$ZEN_MOCK_PID" 2>/dev/null || true
    [ -n "$TLS_EXPIRED_PAIG_PID" ] && kill "$TLS_EXPIRED_PAIG_PID" 2>/dev/null || true
    [ -n "$TLS_EXPIRED_PID" ] && kill "$TLS_EXPIRED_PID" 2>/dev/null || true
    [ -n "$TLS_PAIG_PID" ] && kill "$TLS_PAIG_PID" 2>/dev/null || true
    [ -n "$TLS_PID" ] && kill "$TLS_PID" 2>/dev/null || true
    [ -n "$PAIG_PID" ] && kill "$PAIG_PID" 2>/dev/null || true
    [ -n "$MOCK_PID" ] && kill "$MOCK_PID" 2>/dev/null || true
    [ -n "$ZEN_PAIG_PID" ] && wait "$ZEN_PAIG_PID" 2>/dev/null || true
    [ -n "$ZEN_MOCK_PID" ] && wait "$ZEN_MOCK_PID" 2>/dev/null || true
    [ -n "$TLS_EXPIRED_PAIG_PID" ] && wait "$TLS_EXPIRED_PAIG_PID" 2>/dev/null || true
    [ -n "$TLS_EXPIRED_PID" ] && wait "$TLS_EXPIRED_PID" 2>/dev/null || true
    [ -n "$TLS_PAIG_PID" ] && wait "$TLS_PAIG_PID" 2>/dev/null || true
    [ -n "$TLS_PID" ] && wait "$TLS_PID" 2>/dev/null || true
    [ -n "$PAIG_PID" ] && wait "$PAIG_PID" 2>/dev/null || true
    [ -n "$MOCK_PID" ] && wait "$MOCK_PID" 2>/dev/null || true
    rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

wait_ready() {
    url=$1
    log=$2
    n=0
    while ! curl -fsS --max-time 0.5 "$url" >/dev/null 2>&1; do
        n=$((n + 1))
        if [ "$n" -ge 500 ]; then
            echo "FAIL: readiness timeout for $url" >&2
            cat "$log" >&2 || true
            exit 1
        fi
        sleep 0.01
    done
}

cat > "$TMP/config.json" <<EOF
{
  "server": { "host": "127.0.0.1", "port": $PORT },
  "debug": false,
  "ledgerPath": "$TMP/ledger.jsonl",
  "commandCode": {
    "baseUrl": "http://127.0.0.1:$MOCK_PORT",
    "apiKey": "dummy",
    "models": ["test-model"]
  },
  "opencode": {
    "baseUrl": "http://127.0.0.1:$MOCK_PORT/v1",
    "freeBaseUrl": "http://127.0.0.1:$MOCK_PORT/v1",
    "apiKey": "dummy"
  },
  "kilo": { "baseUrl": "http://127.0.0.1:$MOCK_PORT/v1" },
  "bob": {
    "baseUrl": "http://127.0.0.1:$MOCK_PORT/inference/v1",
    "apiKey": "dummy",
    "teamId": "team1"
  },
  "mistral": {
    "baseUrl": "http://127.0.0.1:$MOCK_PORT/v1",
    "apiKey": "dummy",
    "models": ["mistral-model"]
  },
  "modelsDev": {
    "url": "http://127.0.0.1:$MOCK_PORT/models-dev.json",
    "blocking": true
  }
}
EOF
: > "$TMP/empty.env"

"$ROOT/build.sh" >/dev/null
python3 "$ROOT/tests/mock_upstream.py" "$MOCK_PORT" >"$TMP/mock.log" 2>&1 &
MOCK_PID=$!
wait_ready "http://127.0.0.1:$MOCK_PORT/provider/v1/models" "$TMP/mock.log"
PAIG_CONFIG="$TMP/config.json" PAIG_ENV_FILE="$TMP/empty.env" PAIG_PORT="$PORT" CC_API_KEY=dummy \
    "$ROOT/build/paig" >"$TMP/paig.log" 2>&1 &
PAIG_PID=$!
wait_ready "http://127.0.0.1:$PORT/health" "$TMP/paig.log"

fail() {
    echo "FAIL: $*" >&2
    echo "--- paig.log ---" >&2
    cat "$TMP/paig.log" >&2 || true
    exit 1
}

health=$(curl -fsS --max-time 5 "http://127.0.0.1:$PORT/health")
echo "$health" | grep -q '"ok":true' || fail "health"

models=$(curl -fsS --max-time 10 "http://127.0.0.1:$PORT/v1/models")
echo "$models" | grep -q '"cc/test-model"' || fail "models missing CC model"
if echo "$models" | grep -q '"id":"test-model"'; then fail "bare CC model still listed"; fi
echo "$models" | grep -q '"opencode/beam-free"' || fail "models missing OpenCode model"
echo "$models" | grep -q '"bob/bob-model"' || fail "models missing Bob model"
echo "$models" | grep -q '"mistral/mistral-model"' || fail "models missing Mistral model"
printf '%s' "$models" | python3 -c '
import json, sys
by_id = {model["id"]: model for model in json.load(sys.stdin)["data"]}
cc = by_id["cc/test-model"]["capabilities"]
assert cc["context_window"] == 1000000, cc
assert cc["max_output_tokens"] == 128000, cc
assert cc["supports_function_calling"] is True, cc
assert cc["supports_reasoning"] is True, cc
assert cc["supports_vision"] is True, cc
assert cc["estimated"] is True, cc
assert abs(cc["input_cost_per_token"] - 0.000003) < 1e-12, cc
bob = by_id["bob/bob-model"]["capabilities"]
assert "estimated" not in bob, bob
assert bob["context_window"] == 131072, bob
assert bob["max_output_tokens"] == 65536, bob
assert bob["supports_vision"] is True, bob
assert bob["supports_prompt_caching"] is False, bob
assert bob["output_cost_per_token"] == 0.000002, bob
mistral = by_id["mistral/mistral-model"]["capabilities"]
assert mistral["context_window"] == 256000, mistral
assert mistral["max_output_tokens"] == 64000, mistral
assert mistral["supports_function_calling"] is True, mistral
assert mistral["supports_vision"] is True, mistral
assert mistral["supports_reasoning"] is False, mistral
for model_id in ("opencode/beam-free", "opencode-go/beam-free"):
    caps = by_id[model_id]["capabilities"]
    assert caps["context_window"] == 1048576, (model_id, caps)
    assert caps["max_output_tokens"] == 131072, (model_id, caps)
    assert caps["supports_reasoning"] is True, (model_id, caps)
    assert caps["supports_vision"] is False, (model_id, caps)
# The agent shape (default) can call tools; the title fallback is the one that
# reports supports_function_calling false.
assert by_id["opencode/beam-free"]["capabilities"]["supports_function_calling"] is True
assert by_id["opencode-go/beam-free"]["capabilities"]["supports_function_calling"] is True
' || fail "model capabilities missing or wrong"

stream=$(curl -fsS -N --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"cc/test-model","messages":[{"role":"user","content":"hi"}],"stream":true}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$stream" | grep -q 'hello' || fail "CC stream text"
echo "$stream" | grep -q '"model":"cc/test-model"' || fail "CC stream model rewrite"
echo "$stream" | grep -q '\[DONE\]' || fail "CC stream terminator"

nonstream=$(curl -fsS --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"cc/test-model","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$nonstream" | grep -q '"content":"hello world"' || fail "CC non-stream text"
echo "$nonstream" | grep -q '"model":"cc/test-model"' || fail "CC model rewrite"

cc_prefix_stream=$(curl -fsS -N --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"commandcode/test-model","messages":[{"role":"user","content":"hi"}],"stream":true}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$cc_prefix_stream" | grep -q '"model":"commandcode/test-model"' \
    || fail "CC prefixed stream model rewrite"

oc_stream=$(curl -fsS -N --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"opencode/beam-free","messages":[{"role":"user","content":"hi"}],"stream":true}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$oc_stream" | grep -q '"content":"open"' || fail "OpenCode stream text"
echo "$oc_stream" | grep -q '\[DONE\]' || fail "OpenCode stream terminator"

# The Go route must forward tools untouched. The free strip is asserted by the
# zen mock, which drives the official-shape path (PAIG_ZEN_TEST_FREE=1).
go_tools=$(curl -fsS -N --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"opencode-go/beam-free","tools":[{"type":"function","function":{"name":"read_file"}}],"messages":[{"role":"user","content":"tools-probe"}],"stream":true}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$go_tools" | grep -q '"content":"open"' || fail "OpenCode Go tools text"
grep -q 'CHAT: model=beam-free tools=True free=False probe=True' "$TMP/mock.log" \
    || fail "go route dropped tools"

empty_status=$(curl -sS -o "$TMP/empty.json" -w '%{http_code}' --max-time 5 \
    -H 'content-type: application/json' \
    -d '{"model":"cc/empty-model","messages":[{"role":"user","content":"hi"}],"stream":true}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
[ "$empty_status" = "502" ] || fail "empty upstream status $empty_status"
grep -q 'no body' "$TMP/empty.json" || fail "empty upstream error"

notmod_status=$(curl -sS -o "$TMP/notmod.json" -w '%{http_code}' --max-time 5 \
    -H 'content-type: application/json' \
    -d '{"model":"cc/not-modified-model","messages":[{"role":"user","content":"hi"}],"stream":true}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
[ "$notmod_status" = "502" ] || fail "304 upstream status $notmod_status"
grep -q 'no body' "$TMP/notmod.json" || fail "304 upstream error"

nodone=$(curl -fsS -N --max-time 5 -H 'content-type: application/json' \
    -d '{"model":"cc/no-done-model","messages":[{"role":"user","content":"hi"}],"stream":true}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$nodone" | grep -q 'hello' || fail "no-DONE stream text"
echo "$nodone" | grep -q '\[DONE\]' || fail "no-DONE stream terminator"

oc_json=$(curl -fsS --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"opencode/beam-free","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$oc_json" | grep -q '"content":"open"' || fail "OpenCode non-stream text"
echo "$oc_json" | grep -q '"model":"opencode/beam-free"' || fail "OpenCode model rewrite"
grep -q '"model":"opencode/beam-free"' "$TMP/ledger.jsonl" || fail "OpenCode ledger entry"

kilo_json=$(curl -fsS --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"kilo-free/some/model:free","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$kilo_json" | grep -q '"content":"open"' || fail "Kilo non-stream text"
echo "$kilo_json" | grep -q '"model":"kilo-free/some/model:free"' || fail "Kilo model rewrite"

kilo_status=$(curl -sS -o "$TMP/kilo-keyed.json" -w '%{http_code}' --max-time 10 \
    -H 'content-type: application/json' \
    -d '{"model":"kilo/some/model:free","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
[ "$kilo_status" = 503 ] || fail "Kilo keyed without a key (got $kilo_status)"
grep -q 'KILO_API_KEY' "$TMP/kilo-keyed.json" || fail "Kilo keyed error does not name KILO_API_KEY"

kilo_status=$(curl -sS -o "$TMP/kilo-free-paid.json" -w '%{http_code}' --max-time 10 \
    -H 'content-type: application/json' \
    -d '{"model":"kilo-free/some/model","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
[ "$kilo_status" = 400 ] || fail "Kilo free prefix accepted a paid id (got $kilo_status)"
grep -q 'kilo_free_model_required' "$TMP/kilo-free-paid.json" || fail "Kilo free-id error code"

bob_json=$(curl -fsS --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"bob/bob-model","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$bob_json" | grep -q '"content":"open"' || fail "Bob non-stream text"
echo "$bob_json" | grep -q '"model":"bob/bob-model"' || fail "Bob model rewrite"

mistral_json=$(curl -fsS --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"mistral/mistral-model","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$mistral_json" | grep -q '"content":"open"' || fail "Mistral non-stream text"
echo "$mistral_json" | grep -q '"model":"mistral/mistral-model"' || fail "Mistral model rewrite"

mistral_stream=$(curl -fsS -N --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"mistral/mistral-model","messages":[{"role":"user","content":"hi"}],"stream":true}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
echo "$mistral_stream" | grep -q '"content":"open"' || fail "Mistral stream text"
echo "$mistral_stream" | grep -q '\[DONE\]' || fail "Mistral stream terminator"

unrouted_status=$(curl -sS -o "$TMP/unrouted.json" -w '%{http_code}' --max-time 5 \
    -H 'content-type: application/json' \
    -d '{"model":"test-model","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
[ "$unrouted_status" = "400" ] || fail "unrouted model status $unrouted_status"
grep -q 'model_unrouted' "$TMP/unrouted.json" || fail "unrouted model code"

excluded_status=$(curl -sS -o "$TMP/excluded.json" -w '%{http_code}' --max-time 5 \
    -H 'content-type: application/json' \
    -d '{"model":"cc/claude-opus-5","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$PORT/v1/chat/completions")
[ "$excluded_status" = "404" ] || fail "excluded model status $excluded_status"
grep -q 'model_excluded' "$TMP/excluded.json" || fail "excluded model code"

unknown_status=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:$PORT/nope")
[ "$unknown_status" = "404" ] || fail "unknown route status $unknown_status"

# TLS diagnosis: a self-signed cert must surface the handshake failure and the
# readable verify code, not a masked connect error from another address.
command -v openssl >/dev/null 2>&1 || fail "openssl CLI is required for the TLS test"
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$TMP/tls-key.pem" -out "$TMP/tls-cert.pem" \
    -days 1 -subj '/CN=localhost' -addext 'subjectAltName=DNS:localhost' \
    >"$TMP/tls-cert.log" 2>&1 || fail "cannot generate TLS certificate"
openssl s_server -quiet -accept "127.0.0.1:$TLS_PORT" \
    -cert "$TMP/tls-cert.pem" -key "$TMP/tls-key.pem" \
    >"$TMP/tls-server.log" 2>&1 &
TLS_PID=$!
sleep 0.2

cat > "$TMP/tls-config.json" <<EOF
{
  "server": { "host": "127.0.0.1", "port": $TLS_PAIG_PORT },
  "ledgerPath": "$TMP/tls-ledger.jsonl",
  "opencode": { "freeBaseUrl": "https://localhost:$TLS_PORT/v1" }
}
EOF

PAIG_CONFIG="$TMP/tls-config.json" PAIG_ENV_FILE="$TMP/empty.env" PAIG_PORT="$TLS_PAIG_PORT" \
    "$ROOT/build/paig" >"$TMP/tls-paig.log" 2>&1 &
TLS_PAIG_PID=$!
wait_ready "http://127.0.0.1:$TLS_PAIG_PORT/health" "$TMP/tls-paig.log"

tls_error=$(curl -sS --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"opencode/beam-free","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$TLS_PAIG_PORT/v1/chat/completions")
echo "$tls_error" | grep -q 'TLS handshake failed' || fail "TLS handshake error missing: $tls_error"
echo "$tls_error" | grep -q 'self-signed or untrusted certificate' || fail "TLS verify text missing: $tls_error"
echo "$tls_error" | grep -q 'verify=0x8' || fail "TLS verify flag missing: $tls_error"
if echo "$tls_error" | grep -q 'Cannot assign requested address'; then
    fail "TLS error masked by connect error: $tls_error"
fi

kill "$TLS_PAIG_PID" "$TLS_PID" 2>/dev/null || true
wait "$TLS_PAIG_PID" "$TLS_PID" 2>/dev/null || true
TLS_PAIG_PID=
TLS_PID=

# Expired certificate: date validation must fail closed too. `openssl req`
# only gained -not_before/-not_after after 3.0, so sign through `openssl ca`,
# whose -startdate/-enddate work across versions.
mkdir -p "$TMP/ca/newcerts"
: > "$TMP/ca/index.txt"
echo 01 > "$TMP/ca/serial"
cat > "$TMP/ca/openssl.cnf" <<EOF
[ ca ]
default_ca = CA_default
[ CA_default ]
dir = $TMP/ca
database = \$dir/index.txt
new_certs_dir = \$dir/newcerts
serial = \$dir/serial
default_md = sha256
policy = policy_any
x509_extensions = v3_ca
[ policy_any ]
commonName = supplied
[ v3_ca ]
subjectAltName = DNS:localhost
basicConstraints = critical,CA:TRUE
EOF
openssl req -new -newkey rsa:2048 -nodes \
    -keyout "$TMP/tls-expired-key.pem" -out "$TMP/tls-expired.csr" \
    -subj '/CN=localhost' \
    >"$TMP/tls-expired-csr.log" 2>&1 || fail "cannot generate expired TLS key"
openssl ca -batch -selfsign -config "$TMP/ca/openssl.cnf" \
    -keyfile "$TMP/tls-expired-key.pem" -in "$TMP/tls-expired.csr" \
    -out "$TMP/tls-expired-cert.pem" \
    -startdate 20200101000000Z -enddate 20200102000000Z -extensions v3_ca \
    >"$TMP/tls-expired-cert.log" 2>&1 || fail "cannot generate expired TLS certificate"
openssl s_server -quiet -accept "127.0.0.1:$TLS_EXPIRED_PORT" \
    -cert "$TMP/tls-expired-cert.pem" -key "$TMP/tls-expired-key.pem" \
    >"$TMP/tls-expired-server.log" 2>&1 &
TLS_EXPIRED_PID=$!
sleep 0.2

cat > "$TMP/tls-expired-config.json" <<EOF
{
  "server": { "host": "127.0.0.1", "port": $TLS_EXPIRED_PAIG_PORT },
  "ledgerPath": "$TMP/tls-expired-ledger.jsonl",
  "opencode": { "freeBaseUrl": "https://localhost:$TLS_EXPIRED_PORT/v1" }
}
EOF

PAIG_CONFIG="$TMP/tls-expired-config.json" PAIG_ENV_FILE="$TMP/empty.env" PAIG_PORT="$TLS_EXPIRED_PAIG_PORT" \
    "$ROOT/build/paig" >"$TMP/tls-expired-paig.log" 2>&1 &
TLS_EXPIRED_PAIG_PID=$!
wait_ready "http://127.0.0.1:$TLS_EXPIRED_PAIG_PORT/health" "$TMP/tls-expired-paig.log"

expired_error=$(curl -sS --max-time 10 -H 'content-type: application/json' \
    -d '{"model":"opencode/beam-free","messages":[{"role":"user","content":"hi"}]}' \
    "http://127.0.0.1:$TLS_EXPIRED_PAIG_PORT/v1/chat/completions")
echo "$expired_error" | grep -q 'TLS handshake failed' || fail "expired TLS error missing: $expired_error"
echo "$expired_error" | grep -q 'certificate has expired' || fail "expired TLS text missing: $expired_error"
echo "$expired_error" | grep -q 'verify=0x9' || fail "expired TLS verify flag missing: $expired_error"

kill "$TLS_EXPIRED_PAIG_PID" "$TLS_EXPIRED_PID" 2>/dev/null || true
wait "$TLS_EXPIRED_PAIG_PID" "$TLS_EXPIRED_PID" 2>/dev/null || true
TLS_EXPIRED_PAIG_PID=
TLS_EXPIRED_PID=

# Regression: signals interrupting a blocking recv must be absorbed inside the
# TLS shim, never surfaced as WANT_READ ("TLS read wants more data").
"${CC:-cc}" -O2 -DMBEDTLS_CONFIG_FILE='"paig_config.h"' \
    -I "$ROOT/vendor/mbedtls" -I "$ROOT/vendor/mbedtls/include" \
    -I "$ROOT/vendor/mbedtls/library" \
    "$ROOT/tests/tls_shim_eintr.c" "$ROOT/build/mbedtls/libmbedtls.a" \
    -Wl,--gc-sections -Wl,--as-needed -fuse-ld=lld -lpthread \
    -o "$TMP/tls-shim-eintr" || fail "cannot build TLS EINTR regression"
"$TMP/tls-shim-eintr" || fail "TLS shim surfaced an interrupted recv"

# Background lifecycle: the binary owns ~/.paig/pid/log, detachment, and stop.
DAEMON_PORT=${PAIG_DAEMON_PORT:-18902}
DAEMON_HOME="$TMP/daemon-home"
mkdir -p "$TMP/bg" "$DAEMON_HOME"
cp "$ROOT/build/paig" "$TMP/bg/paig"
HOME="$DAEMON_HOME" PAIG_CONFIG="$TMP/config.json" PAIG_ENV_FILE="$TMP/empty.env" PAIG_PORT="$DAEMON_PORT" CC_API_KEY=dummy \
    "$TMP/bg/paig" --start >"$TMP/bg-start.txt" || fail "daemon --start"
grep -q 'paig started' "$TMP/bg-start.txt" || fail "daemon start output"
HOME="$DAEMON_HOME" "$TMP/bg/paig" --status | grep -q 'paig running' || fail "daemon --status"
wait_ready "http://127.0.0.1:$DAEMON_PORT/health" "$DAEMON_HOME/.paig/paig.log"

HOME="$DAEMON_HOME" PAIG_CONFIG="$TMP/config.json" PAIG_ENV_FILE="$TMP/empty.env" PAIG_PORT="$DAEMON_PORT" CC_API_KEY=dummy \
    "$TMP/bg/paig" --restart >"$TMP/bg-restart.txt" || fail "daemon --restart"
grep -q 'paig stopped' "$TMP/bg-restart.txt" || fail "daemon restart stop output"
grep -q 'paig started' "$TMP/bg-restart.txt" || fail "daemon restart start output"
wait_ready "http://127.0.0.1:$DAEMON_PORT/health" "$DAEMON_HOME/.paig/paig.log"

HOME="$DAEMON_HOME" "$TMP/bg/paig" --stop >/dev/null || fail "daemon --stop"
if HOME="$DAEMON_HOME" "$TMP/bg/paig" --status >/dev/null 2>&1; then
    fail "daemon still running after --stop"
fi
[ ! -f "$DAEMON_HOME/.paig/paig.pid" ] || fail "daemon pidfile not removed"

# A stale pidfile must never signal a foreign process.
sleep 60 &
FOREIGN_PID=$!
printf '%s\n' "$FOREIGN_PID" > "$DAEMON_HOME/.paig/paig.pid"
if HOME="$DAEMON_HOME" "$TMP/bg/paig" --status >/dev/null 2>&1; then
    fail "foreign pid reported running"
fi
printf '%s\n' "$FOREIGN_PID" > "$DAEMON_HOME/.paig/paig.pid"
HOME="$DAEMON_HOME" "$TMP/bg/paig" --stop >"$TMP/bg-foreign.txt" || fail "daemon --stop with foreign pid"
grep -q 'paig not running' "$TMP/bg-foreign.txt" || fail "foreign pid stop output"
kill -0 "$FOREIGN_PID" 2>/dev/null || fail "foreign process was killed"
kill "$FOREIGN_PID" 2>/dev/null || true
wait "$FOREIGN_PID" 2>/dev/null || true
FOREIGN_PID=

# One --init accepts a --from-auth per backend.
printf 'cc-key\n' > "$TMP/cc.key"
printf 'oc-key\n' > "$TMP/oc.key"
printf 'kilo-key\n' > "$TMP/kilo.key"
printf 'bob-key\n' > "$TMP/bob.key"
printf 'mistral-key\n' > "$TMP/mistral.key"
PAIG_CONFIG="$TMP/multi.json" "$ROOT/build/paig" --init \
    --from-auth cc:"$TMP/cc.key" \
    --from-auth opencode:"$TMP/oc.key" \
    --from-auth kilo:"$TMP/kilo.key" \
    --from-auth bob:"$TMP/bob.key" \
    --from-auth mistral:"$TMP/mistral.key" >"$TMP/multi-init.txt" 2>&1 \
    || fail "multi-backend --init"
for key in cc-key oc-key kilo-key bob-key mistral-key; do
    grep -q "$key" "$TMP/multi.json" || fail "missing imported $key"
done

# OpenCode free transport is in-process: the same C TLS/HTTP module runs over
# a socketpair. OPENCODE_BIN points nowhere on purpose; a fallback would fail.
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$TMP/zen-key.pem" -out "$TMP/zen-cert.pem" \
    -days 1 -subj '/CN=opencode.ai' -addext 'subjectAltName=DNS:opencode.ai' \
    >"$TMP/zen-cert.log" 2>&1 || fail "cannot generate zen mock certificate"
python3 "$ROOT/tests/zen_mock.py" --port "$ZEN_MOCK_PORT" --keep-open \
    --cert "$TMP/zen-cert.pem" --key "$TMP/zen-key.pem" \
    --workdir "$TMP/zen-work" \
    >"$TMP/zen-mock.log" 2>&1 &
ZEN_MOCK_PID=$!
# The mock has no HTTP health route; wait for its LISTENING line.
n=0
while ! grep -q '^LISTENING: ' "$TMP/zen-mock.log" 2>/dev/null; do
    n=$((n + 1))
    [ "$n" -ge 500 ] && fail "zen mock did not listen"
    sleep 0.01
done

cat > "$TMP/zen-config.json" <<EOF
{
  "server": { "host": "127.0.0.1", "port": $ZEN_PAIG_PORT },
  "debug": false,
  "ledgerPath": "$TMP/zen-ledger.jsonl",
  "opencode": {
    "freeBaseUrl": "https://127.0.0.1:$ZEN_MOCK_PORT/inference/openai/v1"
  }
}
EOF

PAIG_CONFIG="$TMP/zen-config.json" PAIG_ENV_FILE="$TMP/empty.env" PAIG_PORT="$ZEN_PAIG_PORT" \
    OPENCODE_BIN=/nonexistent \
    PAIG_ZEN_TEST_FREE=1 PAIG_ZEN_INSECURE=1 PAIG_ZEN_SNI=opencode.ai \
    "$ROOT/build/paig" >"$TMP/zen-paig.log" 2>&1 &
ZEN_PAIG_PID=$!
wait_ready "http://127.0.0.1:$ZEN_PAIG_PORT/health" "$TMP/zen-paig.log"

python3 - "$TMP/zen-request.json" <<'PY'
import json
import sys

payload = {
    "model": "opencode/beam-free",
    "tools": [{
        "type": "function",
        "function": {
            "name": "read_file",
            "parameters": {"type": "object", "properties": {}},
        },
    }],
    "tool_choice": "auto",
    "messages": [{"role": "user", "content": "hi\n" + "x" * 262144}],
}
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(payload, handle)
PY
for i in 1 2 3 4; do
    curl -sS --max-time 20 -H 'content-type: application/json' \
        -H "x-paig-workdir: $TMP/zen-work" \
        --data-binary @"$TMP/zen-request.json" \
        "http://127.0.0.1:$ZEN_PAIG_PORT/v1/chat/completions" \
        >"$TMP/zen-reply-$i.json" &
    eval "ZEN_CURL_$i=\$!"
done
wait "$ZEN_CURL_1" || fail "in-process free reply 1"
wait "$ZEN_CURL_2" || fail "in-process free reply 2"
wait "$ZEN_CURL_3" || fail "in-process free reply 3"
wait "$ZEN_CURL_4" || fail "in-process free reply 4"
for i in 1 2 3 4; do
    grep -q '"content":"PONG"' "$TMP/zen-reply-$i.json" || fail "in-process free reply $i"
    grep -q '"model":"opencode/beam-free"' "$TMP/zen-reply-$i.json" || fail "in-process free model rewrite $i"
done

python3 - "$TMP/zen-mock.log" <<'PY' || fail "in-process free request checks"
import json
import sys

lines = [
    line for line in open(sys.argv[1], encoding="utf-8")
    if line.startswith("CHECKS: ")
]
if len(lines) != 4:
    raise SystemExit(f"expected 4 CHECKS lines, got {len(lines)}")
failed = {}
for index, line in enumerate(lines, 1):
    checks = json.loads(line[len("CHECKS: "):])
    bad = sorted(name for name, ok in checks.items() if not ok)
    if bad:
        failed[index] = bad
if failed:
    raise SystemExit(f"failed checks: {failed}")
PY

kill "$ZEN_PAIG_PID" "$ZEN_MOCK_PID" 2>/dev/null || true
wait "$ZEN_PAIG_PID" "$ZEN_MOCK_PID" 2>/dev/null || true
ZEN_PAIG_PID=
ZEN_MOCK_PID=

echo "integration: ok (port $PORT, mock $MOCK_PORT)"
