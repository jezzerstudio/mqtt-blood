# mqtt.blood

An MQTT 3.1.1 client library and CLI written in pure
[Blood](https://blood-lang.org/), the pre-alpha systems language from
Anomaly (the OpenCode team). Built on 2026-12-30 against **Blood
0.0.28**, released the same day. As of that release Blood's ecosystem
has no MQTT client at all, so the wire protocol is implemented here
from the OASIS MQTT 3.1.1 specification over `std.sys.Net` /
`std.sys.Poll` — no FFI, no dependencies.

Blood is early pre-alpha with no backward compatibility, so expect
this code to need changes as the language moves.

## Features

- CONNECT with client id (generated when empty), clean/persistent
  session, keepalive, username/password, and last will
  (topic, payload, QoS, retain)
- CONNACK parsing with the spec's return-code messages
  (`not authorized`, `bad user name or password`, ...)
- PUBLISH QoS 0 and QoS 1 (QoS 1 waits for the matching PUBACK),
  retained flag, binary payloads in the library
- SUBSCRIBE / SUBACK (single or many topic filters, wildcard
  validation, 0x80 rejection reported), UNSUBSCRIBE / UNSUBACK
- Incoming PUBLISH delivery with automatic PUBACK for QoS 1;
  publishes that arrive while waiting for an ack are queued, not lost
- PINGREQ keepalive sent from inside the wait loops at half the
  keepalive interval; explicit `ping()` waits for PINGRESP
- Graceful DISCONNECT (discards the will) or abrupt close (fires it)
- Hostnames resolved via `std.sys.Dns`, IP literals used directly
- Pure, separately testable codec: remaining-length varint, packet
  encoders/decoders with exact spec bytes in the unit tests

## CLI

Shaped like `mosquitto_pub` / `mosquitto_sub`:

```sh
mqtt pub -t sensors/temp -m 21.5
mqtt pub -h broker.example.com -p 1883 -t alerts -m fire -q 1 -r
mqtt pub -t status -m online -u alice -P secret \
     --will-topic status --will-message offline --will-qos 1
mqtt sub -t 'sensors/#' -q 1 -v
mqtt sub -t 'sensors/temp' -C 1        # exit after one message
mqtt sub -t 'sensors/#' --keepalive 30 -W 10
```

Exit code is 0 on success, 1 on a broker/network error, 2 on a usage
error. `mqtt --help` lists every option.

## Library

Everything lives in `lib.blood`, namespace `mqtt`. Status returns are
`i64`: 0 on success, a negative `ERR_*` code otherwise
(`error_message(code)` describes it; `connack_message(code)` covers
CONNACK refusals).

```blood
let opts = mqtt.options()
opts.host = "127.0.0.1"
opts.client_id = "my-client"
opts.keepalive_s = 30u64
let codes: Vec<u64> = []
let (status, client_opt) = mqtt.connect(opts, mut codes)
let client = match move client_opt {
    .Some(c) => c,
    .None => { /* status / codes[0] say why */ },
}
mqtt.Client.subscribe(mut client, "sensors/#", 1u8)
mqtt.Client.publish(mut client, "sensors/temp", b"21.5", 1u8, false)
let (msg_status, msg) = mqtt.Client.poll_message(mut client, 5000u64)
// msg.topic, msg.payload, msg.qos, msg.retain, msg.dup
mqtt.Client.disconnect(move client)
```

Client functions need the `{ std.sys.Net, std.sys.Poll,
std.sys.Clock }` effects (`connect` also `std.sys.Dns`); the codec
functions (`encode_connect`, `encode_publish`, `parse_packet`, ...)
are pure.

## Honest limits

- **MQTT 3.1.1 only.** No MQTT v5 properties, reason codes, or
  session-expiry intervals.
- **No TLS.** Plain TCP only; do not send credentials over an
  untrusted network.
- **No QoS 2.** Publish/subscribe/will QoS above 1 is rejected, and
  an incoming QoS 2 publish is a protocol error. (A broker will not
  send QoS 2 to a QoS 0/1 subscription, so this only bites if you
  ask for it.)
- **No automatic reconnect or offline queueing.** A dropped
  connection is an error return; reconnecting (and resubscribing,
  unless the session is persistent) is the caller's job.
- **No DUP retransmission.** A QoS 1 publish that times out waiting
  for PUBACK returns `ERR_TIMEOUT`; it is not resent.
- **Single-threaded, caller-driven.** There is no background thread;
  keepalive pings go out from inside `poll_message` and the ack
  waits. If your program stops calling into the client for longer
  than 1.5× the keepalive, the broker will drop it — that is the
  protocol working as specified.
- One subscription QoS per `subscribe`/`subscribe_many` call.

## Build and test

```sh
# install Blood first: https://blood-lang.org/
blood check
blood test     # 10 unit tests: exact spec bytes, varint vectors,
               # a property test for remaining-length roundtrips
blood build    # produces ./mqtt (425 KB on Linux x86-64)
```

## Integration test

`./integration.sh` runs the CLI against a real Mosquitto broker
(2.0.18) and cross-checks with `mosquitto_pub` / `mosquitto_sub` in
both directions. It needs `mosquitto` and `mosquitto-clients`
installed and ports 18883/18884 free. Verified 2026-12-30, 14/14:

- QoS 1 publish and subscribe in both directions (PUBACK both ways)
- QoS 0 with a `sensors/#` wildcard filter
- retained message set, read back, and cleared
- 20,000-byte payload (multi-byte remaining length)
- keepalive: 5 s idle at keepalive=2 survives (broker drops at 3 s
  without PINGREQ) and still receives
- last will delivered after `kill -9` (ungraceful disconnect)
- `localhost` hostname resolution
- password auth: anonymous and wrong-password connects refused with
  `mqtt: not authorized`, correct credentials publish at QoS 1
- persistent session: QoS 1 message queued while offline is
  delivered on reconnect with the same client id

## License

MIT
