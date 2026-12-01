# Tandem protocol v1

One phone, one Mac. The phone is always the client. Two transports carry the same frames:

- **LAN**: the Mac listens on WebSocket `ws://<mac>:47390/` and advertises Bonjour `_tandem._tcp`.
- **Relay**: both sides open `wss://<relay>/r/<roomId>?role=mac|phone`. The relay is a dumb pipe (a Cloudflare Durable Object per room). It forwards binary frames between the two roles and sends the text control frame `{"t":"peer","state":"joined"|"left"}` itself. It never sees plaintext.

## Pairing

The Mac makes a random 32-byte `secret` and shows it as a QR code or link:

```
tandem://pair?v=1&s=<base64url secret>&n=<mac name>&h=<host,host>&p=47390&r=<relay base url>
```

Keys come from the secret with HKDF-SHA256 and salt `tandem-v1`:

| name | info | length |
|---|---|---|
| roomId | `room` | 16 bytes, lowercase hex |
| authKey | `auth` | 32 bytes |

## Handshake

Each new connection starts with the phone sending a **text** hello. The Mac answers each phone hello with its own, carrying `echo` = the phone nonce it answers, so a phone that sent two hellos keeps only the matching answer:

```json
{"t":"hello","v":1,"role":"phone","nonce":"<b64 16 bytes>","proof":"<b64>"}
```

`proof = HMAC-SHA256(authKey, "hello|" + role + "|" + nonceBytes)`. A side that gets a bad proof closes the connection. A side that is the wrong role closes it too.

Session keys, with `salt = phoneNonce || macNonce` (32 bytes):

- `p2m = HKDF(secret, salt, "p2m", 32)` phone → Mac
- `m2p = HKDF(secret, salt, "m2p", 32)` Mac → phone

On the relay, either side sends a fresh hello whenever it gets `peer joined`, and drops the session on `peer left`.

Hellos carry no names. Right after the handshake each side sends `{"t":"hi","name":…}` as its first encrypted frame.

What the relay can see: the room id (a random value derived from the secret), the role, hello nonces and proofs, and the timing and size of frames. It cannot see names or any content.

## Frames

After the handshake every frame is **binary**: `ChaCha20-Poly1305(key, nonce, plaintext)` with `nonce = 00000000 || counter (u64 big endian)`. The wire carries `ciphertext || tag` only. Each direction keeps its own counter, which starts at 0 and adds 1 per frame. A frame that does not decrypt at the expected counter ends the session.

Plaintext = `u32 big-endian header length || header JSON (UTF-8) || body bytes`.

Header fields: `t` type (required), `id` request id, `re` the id it answers. `id` is reserved for requests, so payload ids use other names (`pid`, `cid`, `key`, `xid`).

## Messages

| t | dir | fields | body |
|---|---|---|---|
| ping / pong | both | | |
| status | p→m | battery, charging, signal 0–4, network, wifi, ringer, dnd, device{name,model,android} | |
| notif.post | p→m | key, pkg, app, title, text, time, actions[{id,title,input}], silent | |
| notif.remove | p→m | key | |
| notif.dismiss | m→p | key | |
| notif.action | m→p | key, action, text? | |
| app.icon.req / app.icon | m→p / p→m | pkg | png |
| sms.threads.req / sms.threads | m→p / p→m | limit / threads[{id,addresses,snippet,date,unread,hasMms}] | |
| sms.thread.req / sms.messages | m→p / p→m | threadId, before?, limit / threadId, messages[{id,kind,box,address,body,date,read,parts[{id,mime,name}]}] | |
| sms.part.req / sms.part | m→p / p→m | partId | bytes |
| sms.send / sms.sent | m→p / p→m | addresses, body / ok, error? | |
| sms.new | p→m | threadId, message | |
| contacts.req / contacts | m→p / p→m | / contacts[{id,name,numbers[{n,label}],photo}] | |
| contact.photo.req / contact.photo | m→p / p→m | cid | jpeg |
| call.state | p→m | state ringing/offhook/idle, number, name, incoming | |
| call.log.req / call.log | m→p / p→m | limit / calls[{number,name,type,date,duration}] | |
| call.answer / call.decline / call.end / call.dial | m→p | number (dial) | |
| photos.req / photos | m→p / p→m | offset, limit / items[{id,kind,name,date,w,h,size,mime,duration}], total | |
| photo.thumb.req / photo.thumb | m→p / p→m | pid, size? | jpeg |
| photo.full.req | m→p | pid | answered by a transfer, purpose `photo` |
| photos.changed | p→m | | |
| photo.delete | m→p | pid | |
| fs.list / fs.entries | m→p / p→m | path / path, entries[{name,dir,size,mtime}] | |
| fs.get | m→p | path | answered by a transfer, purpose `fs` |
| xfer.start | both | xid, name, size, mime, purpose, re? | |
| xfer.chunk | both | xid, seq | ≤ 256 KiB |
| xfer.ack | both | xid, seq | |
| xfer.end | both | xid, sha256 | |
| xfer.done | both | xid, ok, error? (the receiver verified the checksum and stored the file; a send succeeds only on ok) | |
| xfer.cancel | both | xid, reason | |
| clip | both | text | |
| share.url / share.text | p→m | url / text | |
| ring | m→p | on | |
| err | both | re, msg | |

Transfers keep at most 16 chunks unacknowledged. The receiver acks every 4th chunk and the last one, then answers `xfer.done`. Over the relay, files above 200 MB are refused before any data is sent, and a receiver never accepts more bytes than the declared size.
