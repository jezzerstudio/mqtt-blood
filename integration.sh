#!/bin/sh
# Integration test: mqtt (Blood) against a real Mosquitto broker,
# cross-checked with mosquitto_pub / mosquitto_sub in both directions.
# Requires: mosquitto + mosquitto-clients, ./mqtt built (blood build).
# Ports 18883 (anonymous) and 18884 (password auth) must be free.
set -u
cd "$(dirname "$0")"
TMP=$(mktemp -d)
chmod 755 "$TMP" # mosquitto drops privileges; it must read the password file
FAIL=0
check() { # check <name> <expected> <actual>
    if [ "$2" = "$3" ]; then echo "ok   $1"; else
        echo "FAIL $1: expected [$2] got [$3]"; FAIL=1; fi
}

printf 'listener 18883 127.0.0.1\nallow_anonymous true\n' > "$TMP/anon.conf"
mosquitto_passwd -b -c "$TMP/passwd" alice secret123 2>/dev/null
chmod 644 "$TMP/passwd"
printf 'listener 18884 127.0.0.1\nallow_anonymous false\npassword_file %s/passwd\n' "$TMP" > "$TMP/auth.conf"
mosquitto -c "$TMP/anon.conf" > "$TMP/anon.log" 2>&1 &
BROKER1=$!
mosquitto -c "$TMP/auth.conf" > "$TMP/auth.log" 2>&1 &
BROKER2=$!
trap 'kill $BROKER1 $BROKER2 2>/dev/null; rm -rf "$TMP"' EXIT
sleep 1
P="-p 18883"

# 1. our sub QoS 1 <- mosquitto_pub QoS 1
./mqtt sub $P -t 'test/q1' -q 1 -C 1 -v > "$TMP/out" & S=$!
sleep 0.5; mosquitto_pub $P -t 'test/q1' -m 'hello-qos1' -q 1; wait $S
check "sub qos1 from mosquitto_pub" "test/q1 hello-qos1" "$(cat "$TMP/out")"

# 2. mosquitto_sub QoS 1 <- our pub QoS 1 (waits for PUBACK)
mosquitto_sub $P -t 'test/q1b' -q 1 -C 1 -v > "$TMP/out" & S=$!
sleep 0.5; ./mqtt pub $P -t 'test/q1b' -m 'from-blood-qos1' -q 1; PUB=$?; wait $S
check "pub qos1 exit" "0" "$PUB"
check "pub qos1 to mosquitto_sub" "test/q1b from-blood-qos1" "$(cat "$TMP/out")"

# 3. QoS 0 + wildcard filter, both publishers
./mqtt sub $P -t 'sensors/#' -C 2 -v > "$TMP/out" & S=$!
sleep 0.5
./mqtt pub $P -t 'sensors/temp' -m '21.5'
mosquitto_pub $P -t 'sensors/hum' -m '40'
wait $S
check "wildcard qos0" "sensors/temp 21.5
sensors/hum 40" "$(cat "$TMP/out")"

# 4. retained message, then clear it
./mqtt pub $P -t 'test/retained' -m 'sticky' -r -q 1
GOT=$(mosquitto_sub $P -t 'test/retained' -C 1 -v)
check "retained" "test/retained sticky" "$GOT"
./mqtt pub $P -t 'test/retained' -m '' -r

# 5. 20000-byte payload (multi-byte remaining length)
mosquitto_sub $P -t 'test/big' -C 1 > "$TMP/out" & S=$!
sleep 0.5
./mqtt pub $P -t 'test/big' -q 1 -m "$(python3 -c 'print("x"*20000,end="")')"
wait $S
check "20000-byte payload" "20001" "$(wc -c < "$TMP/out" | tr -d ' ')"

# 6. keepalive: idle 5s with keepalive=2 (broker drops at 3s w/o PINGREQ)
./mqtt sub $P -t 'test/ka' -C 1 --keepalive 2 > "$TMP/out" & S=$!
sleep 5; mosquitto_pub $P -t 'test/ka' -m 'still-alive'; wait $S
check "keepalive ping" "still-alive" "$(cat "$TMP/out")"

# 7. last will fires on ungraceful disconnect (kill -9)
mosquitto_sub $P -t 'test/will' -C 1 -v > "$TMP/out" & S=$!
sleep 0.5
./mqtt sub $P -t 'test/never' --will-topic 'test/will' \
    --will-message 'gone' --will-qos 1 > /dev/null & W=$!
sleep 0.5; kill -9 $W 2>/dev/null; wait $S
check "last will" "test/will gone" "$(cat "$TMP/out")"

# 8. hostname resolution
./mqtt pub -h localhost $P -t 'test/host' -m 'dns-ok' -q 1
check "localhost resolves" "0" "$?"

# 9. auth: refused without / with wrong credentials, CONNACK message
ERR=$(./mqtt pub -p 18884 -t 'test/auth' -m 'x' 2>&1); CODE=$?
check "auth refused exit" "1" "$CODE"
check "auth refused message" "mqtt: not authorized" "$ERR"
./mqtt pub -p 18884 -t 'test/auth' -m 'x' -u alice -P wrong 2>/dev/null
check "wrong password exit" "1" "$?"
mosquitto_sub -p 18884 -u alice -P secret123 -t 'test/auth' -C 1 -v > "$TMP/out" & S=$!
sleep 0.5
./mqtt pub -p 18884 -t 'test/auth' -m 'auth-ok' -q 1 -u alice -P secret123
wait $S
check "auth pub qos1" "test/auth auth-ok" "$(cat "$TMP/out")"

# 10. persistent session: QoS 1 queued while offline, delivered on return
./mqtt sub $P -t 'test/persist' -q 1 -W 1 -i persist-1 --no-clean > /dev/null
mosquitto_pub $P -t 'test/persist' -m 'queued-while-offline' -q 1
GOT=$(./mqtt sub $P -t 'test/persist' -q 1 -C 1 -i persist-1 --no-clean -v)
check "persistent session queue" "test/persist queued-while-offline" "$GOT"

if [ "$FAIL" = 0 ]; then echo "integration: all passed"; else echo "integration: FAILURES"; fi
exit $FAIL
