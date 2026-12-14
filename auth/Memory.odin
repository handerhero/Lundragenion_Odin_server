package auth

import "core:crypto"
import "core:crypto/ed25519"
import "core:os"

// [Memory :: Resources] — ОС-энтропия и файл ключа сервера world/server.key (O_call = 0)

res_rand_bytes :: proc(dst: []u8) {
    crypto.rand_bytes(dst)
}

res_identity_read_seed :: proc(path: string) -> (seed: [ed25519.PRIVATE_KEY_SIZE]u8, found: bool, ok: bool) {
    if len(path) == 0 || !os.exists(path) do return {}, false, true
    raw, err := os.read_entire_file(path, context.allocator)
    if err != nil do return {}, true, false
    defer {
        crypto.zero_explicit(raw_data(raw), len(raw))
        delete(raw)
    }
    if len(raw) != ed25519.PRIVATE_KEY_SIZE do return {}, true, false
    copy(seed[:], raw)
    return seed, true, true
}

res_identity_write_seed :: proc(path: string, seed: [ed25519.PRIVATE_KEY_SIZE]u8) -> bool {
    if len(path) == 0 do return false
    buf := seed
    defer crypto.zero_explicit(&buf, size_of(buf))
    return os.write_entire_file(path, buf[:]) == nil
}