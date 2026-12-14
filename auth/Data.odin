package auth

import "core:crypto/chacha20poly1305"
import "core:crypto/ed25519"
import "core:crypto/x25519"

AUTH_DOMAIN_SRV :: "lundragenion-srv-v1"
AUTH_DOMAIN_CLI :: "lundragenion-cli-v1"
AUTH_DOMAIN_KEY :: "lundragenion-sess-v1"

AUTH_KEY_PATH          :: "world/server.key"
AUTH_MAX_NICK_LEN      :: 24
AUTH_MIN_NICK_LEN      :: 2
AUTH_PUB_HEX_LEN       :: ed25519.PUBLIC_KEY_SIZE * 2 // 64
AUTH_SEQ_SIZE          :: size_of(u64)
AUTH_AEAD_OVERHEAD     :: AUTH_SEQ_SIZE + chacha20poly1305.TAG_SIZE // 24 байта
AUTH_MAX_CHANNELS      :: 32
AUTH_REPLAY_WORDS      :: 4   // 4 * 64 = 256 пакетов на канал
AUTH_REPLAY_WINDOW     :: AUTH_REPLAY_WORDS * 64
AUTH_PENDING_TTL_TICKS :: u64(60 * 5) // 5 секунд при 60 Гц
AUTH_MAX_PENDING       :: 512

Msg_Client_Hello :: struct #packed {
    protocol_version: u32,
    protocol_hash:    [32]u8,
    client_eph_pub:   [x25519.POINT_SIZE]u8,
    client_nonce:     [16]u8,
}

Msg_Server_Challenge :: struct #packed {
    server_eph_pub: [x25519.POINT_SIZE]u8,
    server_nonce:   [32]u8,
    server_pub:     [ed25519.PUBLIC_KEY_SIZE]u8,
    server_sig:     [ed25519.SIGNATURE_SIZE]u8,
} // 160 байт

Msg_Client_Auth :: struct #packed {
    player_pub: [ed25519.PUBLIC_KEY_SIZE]u8,
    client_sig: [ed25519.SIGNATURE_SIZE]u8,
    nick_len:   u8,
    nickname:   [AUTH_MAX_NICK_LEN]u8,
} // 121 байт

MSG_CLIENT_AUTH_WIRE_SIZE :: size_of(Msg_Client_Auth) + chacha20poly1305.TAG_SIZE // 137 байт

Auth_Verify_Status :: enum u8 {
    Ok = 0,
    Invalid_Size,
    Decrypt_Failed,
    Bad_Nickname,
    Bad_Signature,
    Wrong_Public_Key,
}

Server_Identity :: struct {
    seed:       [ed25519.PRIVATE_KEY_SIZE]u8,
    server_pub: [ed25519.PUBLIC_KEY_SIZE]u8,
}

Pending_Handshake :: struct {
    client_eph_pub: [x25519.POINT_SIZE]u8,
    server_eph_pub: [x25519.POINT_SIZE]u8,
    client_nonce:   [16]u8,
    server_nonce:   [32]u8,
    c2s_key:        [chacha20poly1305.KEY_SIZE]u8,
    s2c_key:        [chacha20poly1305.KEY_SIZE]u8,
    created_tick:   u64,
    valid:          bool,
}

Recv_Replay_Window :: struct {
    max_seq: u64,
    bitmap:  [AUTH_REPLAY_WORDS]u64,
}

Session_Cipher :: struct {
    send_ctx:     chacha20poly1305.Context,
    recv_ctx:     chacha20poly1305.Context,
    send_seq:     u64,
    recv_windows: [AUTH_MAX_CHANNELS]Recv_Replay_Window,
    active:       bool,
}