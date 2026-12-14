package auth

import "core:crypto"
import "core:crypto/chacha20poly1305"
import "core:crypto/ed25519"
import "core:crypto/hkdf"
import "core:crypto/x25519"
import "core:mem"

@(private = "file")
is_all_zero :: proc "contextless" (b: []u8) -> bool {
acc: u8 = 0
for v in b do acc |= v
return acc == 0
}

@(private = "file")
write_u64_le :: #force_inline proc "contextless" (dst: []u8, v: u64) {
for i in 0 ..< 8 do dst[i] = u8(v >> u64(i * 8))
}

@(private = "file")
read_u64_le :: #force_inline proc "contextless" (src: []u8) -> u64 {
v: u64 = 0
for i in 0 ..< 8 do v |= u64(src[i]) << u64(i * 8)
return v
}

@(private = "file")
write_u32_le :: #force_inline proc "contextless" (dst: []u8, v: u32) {
for i in 0 ..< 4 do dst[i] = u8(v >> u32(i * 8))
}

@(private = "file")
make_seq_iv :: #force_inline proc "contextless" (seq: u64) -> [chacha20poly1305.IV_SIZE]u8 {
iv: [chacha20poly1305.IV_SIZE]u8
write_u64_le(iv[:8], seq)
return iv
}

is_valid_nick_bytes :: proc "contextless" (nick: []u8) -> bool {
if len(nick) < AUTH_MIN_NICK_LEN || len(nick) > AUTH_MAX_NICK_LEN do return false
for c in nick {
ok := (c >= 'a' && c <= 'z') ||
(c >= 'A' && c <= 'Z') ||
(c >= '0' && c <= '9') ||
c == '_' || c == '-'
if !ok do return false
}
return true
}

@(private = "file")
copy_lower_ascii :: proc "contextless" (dst, src: []u8) -> int {
n := min(len(dst), len(src))
for i in 0 ..< n {
c := src[i]
if c >= 'A' && c <= 'Z' do c += 'a' - 'A'
dst[i] = c
}
return n
}

@(private = "file")
build_srv_transcript :: proc "contextless" (
protocol_version: u32,
protocol_hash: []u8,
cli_eph, cli_nonce, srv_eph, srv_nonce: []u8,
buf: []u8,
) -> []u8 {
    pos := 0
    dom := transmute([]u8)string(AUTH_DOMAIN_SRV)
    copy(buf[pos:], dom); pos += len(dom)
    write_u32_le(buf[pos : pos + 4], protocol_version); pos += 4
    copy(buf[pos:], protocol_hash); pos += len(protocol_hash)
    copy(buf[pos:], cli_eph);       pos += len(cli_eph)
    copy(buf[pos:], cli_nonce);     pos += len(cli_nonce)
    copy(buf[pos:], srv_eph);       pos += len(srv_eph)
    copy(buf[pos:], srv_nonce);     pos += len(srv_nonce)
    return buf[:pos]
}

@(private = "file")
build_cli_transcript :: proc "contextless" (
srv_nonce, srv_eph, cli_eph, srv_pub, nick_lower: []u8,
buf: []u8,
) -> []u8 {
pos := 0
dom := transmute([]u8)string(AUTH_DOMAIN_CLI)
copy(buf[pos:], dom); pos += len(dom)
copy(buf[pos:], srv_nonce);  pos += len(srv_nonce)
copy(buf[pos:], srv_eph);    pos += len(srv_eph)
copy(buf[pos:], cli_eph);    pos += len(cli_eph)
copy(buf[pos:], srv_pub);    pos += len(srv_pub)
copy(buf[pos:], nick_lower); pos += len(nick_lower)
return buf[:pos]
}

op_pub_to_hex :: proc "contextless" (pub: [ed25519.PUBLIC_KEY_SIZE]u8, dst: []u8) -> string {
    if len(dst) < AUTH_PUB_HEX_LEN do return ""
    hex_chars := "0123456789abcdef"
    for b, i in pub {
        dst[i * 2]     = hex_chars[b >> 4]
        dst[i * 2 + 1] = hex_chars[b & 0x0F]
    }
    return string(dst[:AUTH_PUB_HEX_LEN])
}

op_hex_to_pub :: proc "contextless" (hex_str: string) -> (pub: [ed25519.PUBLIC_KEY_SIZE]u8, ok: bool) {
if len(hex_str) != AUTH_PUB_HEX_LEN do return {}, false
nibble :: proc "contextless" (c: u8) -> (u8, bool) {
switch c {
case '0'..='9': return c - '0', true
case 'a'..='f': return c - 'a' + 10, true
case 'A'..='F': return c - 'A' + 10, true
}
return 0, false
}
for i in 0 ..< ed25519.PUBLIC_KEY_SIZE {
hi, ok_h := nibble(hex_str[i * 2])
lo, ok_l := nibble(hex_str[i * 2 + 1])
if !ok_h || !ok_l do return {}, false
pub[i] = (hi << 4) | lo
}
return pub, true
}



op_server_build_challenge :: proc(
id: ^Server_Identity,
protocol_version: u32,
expected_protocol_hash: [32]u8,
hello: Msg_Client_Hello,
srv_eph_priv: [x25519.SCALAR_SIZE]u8,
srv_nonce: [32]u8,
now_tick: u64,
) -> (challenge: Msg_Server_Challenge, pending: Pending_Handshake, ok: bool) {
    h        := hello
    nonce    := srv_nonce
    eph_priv := srv_eph_priv
    defer crypto.zero_explicit(&eph_priv, size_of(eph_priv))

    if id == nil || h.protocol_version != protocol_version do return {}, {}, false
    if is_all_zero(h.client_eph_pub[:]) do return {}, {}, false

    challenge.server_nonce = nonce
    challenge.server_pub   = id.server_pub
    x25519.scalarmult_basepoint(challenge.server_eph_pub[:], eph_priv[:])

    if !op_pub_equal(h.protocol_hash, expected_protocol_hash) do return {}, {}, false

    shared: [x25519.POINT_SIZE]u8
    defer crypto.zero_explicit(&shared, size_of(shared))
    x25519.scalarmult(shared[:], eph_priv[:], h.client_eph_pub[:])
    if is_all_zero(shared[:]) do return {}, {}, false

    defer crypto.zero_explicit(&eph_priv, size_of(eph_priv))

    challenge.server_nonce = srv_nonce
    challenge.server_pub   = id.server_pub
    x25519.scalarmult_basepoint(challenge.server_eph_pub[:], eph_priv[:])

    defer crypto.zero_explicit(&shared, size_of(shared))
    x25519.scalarmult(shared[:], eph_priv[:], h.client_eph_pub[:])
    if is_all_zero(shared[:]) do return {}, {}, false

    priv: ed25519.Private_Key
    defer crypto.zero_explicit(&priv, size_of(priv))
    if !ed25519.private_key_set_bytes(&priv, id.seed[:]) do return {}, {}, false

    tbuf: [256]u8
    msg := build_srv_transcript(
    protocol_version,
    h.protocol_hash[:],
    h.client_eph_pub[:],
    h.client_nonce[:],
    challenge.server_eph_pub[:],
    challenge.server_nonce[:],
    tbuf[:],
    )
    ed25519.sign(&priv, msg, challenge.server_sig[:])

    salt: [48]u8
    copy(salt[:16], h.client_nonce[:])
    copy(salt[16:], challenge.server_nonce[:])

    okm: [chacha20poly1305.KEY_SIZE * 2]u8
    defer crypto.zero_explicit(&okm, size_of(okm))
    hkdf.extract_and_expand(.SHA256, salt[:], shared[:], transmute([]u8)string(AUTH_DOMAIN_KEY), okm[:])

    pending = Pending_Handshake{
        client_eph_pub = hello.client_eph_pub,
        server_eph_pub = challenge.server_eph_pub,
        client_nonce   = hello.client_nonce,
        server_nonce   = challenge.server_nonce,
        created_tick   = now_tick,
        valid          = true,
    }
    copy(pending.c2s_key[:], okm[:32])
    copy(pending.s2c_key[:], okm[32:])
    return challenge, pending, true
}

op_pub_equal :: proc(a, b: [ed25519.PUBLIC_KEY_SIZE]u8) -> bool {
    la := a
    lb := b
    return crypto.compare_constant_time(la[:], lb[:]) == 1
}

op_zero_pending :: proc(p: ^Pending_Handshake) {
if p == nil do return
crypto.zero_explicit(p, size_of(Pending_Handshake))
}

server_identity_from_seed :: proc(id: ^Server_Identity, seed: [ed25519.PRIVATE_KEY_SIZE]u8) -> bool {
if id == nil do return false
id.seed = seed

priv: ed25519.Private_Key
defer crypto.zero_explicit(&priv, size_of(priv))
if !ed25519.private_key_set_bytes(&priv, id.seed[:]) do return false

pub: ed25519.Public_Key
ed25519.public_key_set_priv(&pub, &priv)
ed25519.public_key_bytes(&pub, id.server_pub[:])
return true
}

server_identity_destroy :: proc(id: ^Server_Identity) {
if id == nil do return
crypto.zero_explicit(id, size_of(Server_Identity))
}





server_verify_auth :: proc(
pending: ^Pending_Handshake,
server_pub: [ed25519.PUBLIC_KEY_SIZE]u8,
sealed_auth: []u8,
expected_stored_pub: ^[ed25519.PUBLIC_KEY_SIZE]u8 = nil,
nick_dst_buf: []u8 = nil,
) -> (nick_slice: []u8, player_pub: [ed25519.PUBLIC_KEY_SIZE]u8, sess: Session_Cipher, status: Auth_Verify_Status) {
if pending == nil || !pending.valid do return nil, {}, {}, .Decrypt_Failed
defer crypto.zero_explicit(pending, size_of(Pending_Handshake))

if len(sealed_auth) != MSG_CLIENT_AUTH_WIRE_SIZE do return nil, {}, {}, .Invalid_Size

recv_ctx: chacha20poly1305.Context
chacha20poly1305.init(&recv_ctx, pending.c2s_key[:])

plain: [size_of(Msg_Client_Auth)]u8
defer crypto.zero_explicit(&plain, size_of(plain))

iv0 := make_seq_iv(0)
aad := pending.server_nonce[:]
ct  := sealed_auth[:size_of(Msg_Client_Auth)]
tag := sealed_auth[size_of(Msg_Client_Auth):]
if !chacha20poly1305.open(&recv_ctx, plain[:], iv0[:], aad, ct, tag) {
chacha20poly1305.reset(&recv_ctx)
return nil, {}, {}, .Decrypt_Failed
}

auth_msg: Msg_Client_Auth
defer crypto.zero_explicit(&auth_msg, size_of(auth_msg))
mem.copy(&auth_msg, raw_data(plain[:]), size_of(Msg_Client_Auth))

nlen := int(auth_msg.nick_len)
if nlen > AUTH_MAX_NICK_LEN || !is_valid_nick_bytes(auth_msg.nickname[:nlen]) {
chacha20poly1305.reset(&recv_ctx)
return nil, {}, {}, .Bad_Nickname
}

lower_nick: [AUTH_MAX_NICK_LEN]u8
copy_lower_ascii(lower_nick[:nlen], auth_msg.nickname[:nlen])

pub: ed25519.Public_Key
if !ed25519.public_key_set_bytes(&pub, auth_msg.player_pub[:]) {
chacha20poly1305.reset(&recv_ctx)
return nil, {}, {}, .Bad_Signature
}

srv_pub := server_pub

tbuf: [200]u8
msg := build_cli_transcript(
pending.server_nonce[:], pending.server_eph_pub[:],
pending.client_eph_pub[:], srv_pub[:],
lower_nick[:nlen], tbuf[:],
)
if !ed25519.verify(&pub, msg, auth_msg.client_sig[:]) {
chacha20poly1305.reset(&recv_ctx)
return nil, {}, {}, .Bad_Signature
}

if expected_stored_pub != nil {
if !op_pub_equal(auth_msg.player_pub, expected_stored_pub^) {
chacha20poly1305.reset(&recv_ctx)
return nil, {}, {}, .Wrong_Public_Key
}
}

sess = Session_Cipher{
recv_ctx = recv_ctx,
send_seq = 1,
active   = true,
}
chacha20poly1305.init(&sess.send_ctx, pending.s2c_key[:])

if len(nick_dst_buf) >= nlen {
copy(nick_dst_buf[:nlen], auth_msg.nickname[:nlen])
nick_slice = nick_dst_buf[:nlen]
}
return nick_slice, auth_msg.player_pub, sess, .Ok
}

// --- Per-channel 256-битное окно anti-replay ---

@(private = "file")
shift_bitmap_left_256 :: proc "contextless" (bm: ^[AUTH_REPLAY_WORDS]u64, shift: u64) {
if shift >= AUTH_REPLAY_WINDOW {
bm^ = {}
return
}
word_shift := int(shift >> 6)
bit_shift  := u64(shift & 63)
for i := AUTH_REPLAY_WORDS - 1; i >= 0; i -= 1 {
src := i - word_shift
if src < 0 {
bm[i] = 0
} else {
val := bm[src] << bit_shift
if bit_shift > 0 && src - 1 >= 0 {
val |= bm[src - 1] >> (64 - bit_shift)
}
bm[i] = val
}
}
}

@(private = "file")
replay_check :: proc "contextless" (w: ^Recv_Replay_Window, seq: u64) -> (is_ahead: bool, diff: u64, ok: bool) {
if seq == 0 do return false, 0, false
if seq > w.max_seq do return true, 0, true
diff = w.max_seq - seq
if diff >= AUTH_REPLAY_WINDOW do return false, 0, false
if (w.bitmap[int(diff >> 6)] & (u64(1) << (diff & 63))) != 0 do return false, 0, false
return false, diff, true
}

@(private = "file")
replay_commit :: proc "contextless" (w: ^Recv_Replay_Window, seq: u64, is_ahead: bool, diff: u64) {
if is_ahead {
shift_bitmap_left_256(&w.bitmap, seq - w.max_seq)
w.bitmap[0] |= 1
w.max_seq = seq
} else {
w.bitmap[int(diff >> 6)] |= u64(1) << (diff & 63)
}
}

session_seal :: proc(sess: ^Session_Cipher, channel: u8, plaintext, out_buf: []u8) -> (packet: []u8, ok: bool) {
if sess == nil || !sess.active do return nil, false
need := len(plaintext) + AUTH_AEAD_OVERHEAD
if len(out_buf) < need do return nil, false

seq := sess.send_seq
sess.send_seq += 1
iv  := make_seq_iv(seq)
aad := [1]u8{channel}

write_u64_le(out_buf[:AUTH_SEQ_SIZE], seq)
dst := out_buf[AUTH_SEQ_SIZE : AUTH_SEQ_SIZE + len(plaintext)]
tag := out_buf[AUTH_SEQ_SIZE + len(plaintext) : need]
chacha20poly1305.seal(&sess.send_ctx, dst, tag, iv[:], aad[:], plaintext)
return out_buf[:need], true
}

session_open :: proc(sess: ^Session_Cipher, channel: u8, packet, out_plain: []u8) -> (plaintext: []u8, ok: bool) {
if sess == nil || !sess.active || int(channel) >= AUTH_MAX_CHANNELS do return nil, false
if len(packet) < AUTH_AEAD_OVERHEAD do return nil, false

seq := read_u64_le(packet[:AUTH_SEQ_SIZE])
w   := &sess.recv_windows[channel]
is_ahead, diff, r_ok := replay_check(w, seq)
if !r_ok do return nil, false

plen := len(packet) - AUTH_AEAD_OVERHEAD
if len(out_plain) < plen do return nil, false

iv  := make_seq_iv(seq)
aad := [1]u8{channel}
ct  := packet[AUTH_SEQ_SIZE : AUTH_SEQ_SIZE + plen]
tag := packet[AUTH_SEQ_SIZE + plen:]
dst := out_plain[:plen]

if !chacha20poly1305.open(&sess.recv_ctx, dst, iv[:], aad[:], ct, tag) {
return nil, false
}

replay_commit(w, seq, is_ahead, diff)
return dst, true
}

session_destroy :: proc(sess: ^Session_Cipher) {
if sess == nil do return
chacha20poly1305.reset(&sess.send_ctx)
chacha20poly1305.reset(&sess.recv_ctx)
crypto.zero_explicit(sess, size_of(Session_Cipher))
}