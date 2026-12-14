package auth

import "core:crypto"
import "core:crypto/ed25519"
import "core:crypto/x25519"

// Загружает world/server.key или генерирует новый постоянный ключ сервера при первом запуске
server_identity_init :: proc(id: ^Server_Identity, key_path := AUTH_KEY_PATH) -> bool {
    if id == nil do return false
    seed, found, read_ok := res_identity_read_seed(key_path)
    defer crypto.zero_explicit(&seed, size_of(seed))

    if found {
        if !read_ok do return false
        return server_identity_from_seed(id, seed)
    }

    res_rand_bytes(seed[:])
    if !server_identity_from_seed(id, seed) do return false
    if !res_identity_write_seed(key_path, seed) {
        server_identity_destroy(id)
        return false
    }
    return true
}

server_handle_hello :: proc(
id: ^Server_Identity,
protocol_version: u32,
expected_protocol_hash: [32]u8,
hello: Msg_Client_Hello,
now_tick: u64,
) -> (challenge: Msg_Server_Challenge, pending: Pending_Handshake, ok: bool) {
    srv_eph_priv: [x25519.SCALAR_SIZE]u8
    srv_nonce:    [32]u8
    defer crypto.zero_explicit(&srv_eph_priv, size_of(srv_eph_priv))

    res_rand_bytes(srv_eph_priv[:])
    res_rand_bytes(srv_nonce[:])
    return op_server_build_challenge(id, protocol_version, expected_protocol_hash, hello, srv_eph_priv, srv_nonce, now_tick)
}