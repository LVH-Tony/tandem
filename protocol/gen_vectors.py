"""Generate crypto test vectors both apps check against. Run: python3 protocol/gen_vectors.py"""
import base64, hashlib, hmac, json, pathlib, struct
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives import hashes

SALT = b"tandem-v1"


def hkdf(ikm, salt, info, n):
    return HKDF(algorithm=hashes.SHA256(), length=n, salt=salt, info=info).derive(ikm)


def b64(b):
    return base64.b64encode(b).decode()


def frame(header, body=b""):
    h = json.dumps(header, separators=(",", ":")).encode()
    return struct.pack(">I", len(h)) + h + body


secret = bytes(range(32))
phone_nonce = bytes(range(100, 116))
mac_nonce = bytes(range(200, 216))
auth = hkdf(secret, SALT, b"auth", 32)
room = hkdf(secret, SALT, b"room", 16).hex()
salt = phone_nonce + mac_nonce
p2m = hkdf(secret, salt, b"p2m", 32)
m2p = hkdf(secret, salt, b"m2p", 32)
proof_phone = hmac.new(auth, b"hello|phone|" + phone_nonce, hashlib.sha256).digest()
proof_mac = hmac.new(auth, b"hello|mac|" + mac_nonce, hashlib.sha256).digest()

frames = []
for counter, (header, body) in enumerate([
    ({"t": "ping"}, b""),
    ({"t": "clip", "text": "xin chào 👋"}, b""),
    ({"t": "xfer.chunk", "xid": "x1", "seq": 0}, bytes(i % 251 for i in range(1000))),
]):
    pt = frame(header, body)
    nonce = b"\x00\x00\x00\x00" + struct.pack(">Q", counter)
    ct = ChaCha20Poly1305(p2m).encrypt(nonce, pt, None)
    frames.append({"counter": counter, "plaintext": b64(pt), "ciphertext": b64(ct)})

out = {
    "secret": b64(secret),
    "phoneNonce": b64(phone_nonce),
    "macNonce": b64(mac_nonce),
    "roomId": room,
    "authKey": b64(auth),
    "p2m": b64(p2m),
    "m2p": b64(m2p),
    "proofPhone": b64(proof_phone),
    "proofMac": b64(proof_mac),
    "framesP2M": frames,
}
path = pathlib.Path(__file__).with_name("vectors.json")
path.write_text(json.dumps(out, indent=2) + "\n")
print("wrote", path)
