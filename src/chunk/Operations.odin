package chunk
import "core:mem"

@(private)
morton_split_3d :: #force_inline proc "contextless" (n: u32) -> u32 {
    x := n & 0x3ff
    x = (x | (x << 16)) & 0x030000ff
    x = (x | (x <<  8)) & 0x0300f00f
    x = (x | (x <<  4)) & 0x030c30c3
    x = (x | (x <<  2)) & 0x09249249
    return x
}

@(private)
morton_compact_3d :: #force_inline proc "contextless" (n: u32) -> u32 {
    x := n & 0x09249249
    x = (x | (x >>  2)) & 0x030c30c3
    x = (x | (x >>  4)) & 0x0300f00f
    x = (x | (x >>  8)) & 0x030000ff
    x = (x | (x >> 16)) & 0x000003ff
    return x
}

morton_encode_3d :: #force_inline proc "contextless" (x, y, z: u32) -> u32 {
    return (morton_split_3d(z) << 2) |
    (morton_split_3d(y) << 1) |
    morton_split_3d(x)
}

morton_decode_3d :: #force_inline proc "contextless" (code: u32) -> (x, y, z: u32) {
    x = morton_compact_3d(code)
    y = morton_compact_3d(code >> 1)
    z = morton_compact_3d(code >> 2)
    return
}

@(private)
tile_slot_of :: #force_inline proc "contextless" (lx, ly, lz: int) -> (slot: u32, block_local: int) {
    slot = morton_encode_3d(u32(lx >> 2), u32(ly >> 2), u32(lz >> 2))
    block_local = (lx & 3) + (ly & 3) * TILE_EDGE + (lz & 3) * TILE_EDGE * TILE_EDGE
    return
}

chunk_store_set_limit :: proc "contextless" (store: ^Chunk_Store, limit_bytes: int) {
    store.limit_bytes = limit_bytes
}

chunk_store_count :: #force_inline proc "contextless" (store: ^Chunk_Store) -> int {
    return len(store.lookup)
}

chunk_find :: #force_inline proc "contextless" (store: ^Chunk_Store, coord: Chunk_Coord) -> ^Chunk_Header {
    hdr, ok := store.lookup[coord]
    return hdr if ok else nil
}

chunk_get_block :: #force_inline proc "contextless" (hdr: ^Chunk_Header, lx, ly, lz: int) -> Block {
    slot, block_local := tile_slot_of(lx, ly, lz)
    return hdr.tiles[slot].blocks[block_local]
}

chunk_set_block :: #force_inline proc "contextless" (hdr: ^Chunk_Header, lx, ly, lz: int, value: Block) {
    slot, block_local := tile_slot_of(lx, ly, lz)
    hdr.tiles[slot].blocks[block_local] = value
    hdr.version += 1
    hdr.flags   |= CHUNK_FLAG_DIRTY
}

@(private = "file")
chunk_floor_div :: #force_inline proc "contextless" (a, b: i64) -> i64 {
    q := a / b
    if a % b != 0 && ((a < 0) != (b < 0)) do q -= 1
    return q
}

@(private = "file")
chunk_floor_mod :: #force_inline proc "contextless" (a, b: i64) -> i64 {
    r := a % b
    if r != 0 && ((a < 0) != (b < 0)) do r += b
    return r
}

world_get_block :: proc "contextless" (store: ^Chunk_Store, wx, wy, wz: i64) -> Block {
    cx := i32(chunk_floor_div(wx, CHUNK_EDGE))
    cy := i32(chunk_floor_div(wy, CHUNK_EDGE))
    cz := i32(chunk_floor_div(wz, CHUNK_EDGE))

    lx := int(chunk_floor_mod(wx, CHUNK_EDGE))
    ly := int(chunk_floor_mod(wy, CHUNK_EDGE))
    lz := int(chunk_floor_mod(wz, CHUNK_EDGE))

    hdr := chunk_find(store, {cx, cy, cz, 0})
    if hdr == nil do return 0
    return chunk_get_block(hdr, lx, ly, lz)
}

// [Operations] — Чистый кодек без единой аллокации
chunk_encode_blocks_pure :: proc "contextless" (
blocks: []u16,
dst: []u8,
sc: ^Chunk_Codec_Scratch,
) -> (encoded: []u8, ok: bool) {
    if sc == nil || len(blocks) != CHUNK_BLOCK_COUNT || len(dst) < CODEC_HDR_BYTES + 2 do return nil, false
    mem.zero_slice(sc.ht_vals[:])

    too_many := false

    last_b := blocks[0]
    sc.palette[0] = last_b
    pal_len := 1
    h0 := (u32(last_b) * 0x9E3779B1) & (CODEC_HT_SIZE - 1)
    sc.ht_keys[h0] = last_b
    sc.ht_vals[h0] = 1
    last_idx: u16 = 0
    sc.indices[0] = 0

    run_len: u32 = 1
    run_count := 0

    for i in 1 ..< CHUNK_BLOCK_COUNT {
        b := blocks[i]
        if b == last_b {
            sc.indices[i] = last_idx
            if run_len == 256 {
                sc.rle_counts[run_count] = 255
                sc.rle_vals[run_count] = last_idx
                run_count += 1
                run_len = 1
            } else {
                run_len += 1
            }
            continue
        }

        sc.rle_counts[run_count] = u8(run_len - 1)
        sc.rle_vals[run_count] = last_idx
        run_count += 1
        run_len = 1

        h := (u32(b) * 0x9E3779B1) & (CODEC_HT_SIZE - 1)
        found := false
        idx: u16 = 0
        for _ in 0 ..< CODEC_HT_SIZE {
            v := sc.ht_vals[h]
            if v == 0 do break
            if sc.ht_keys[h] == b {
                idx = v - 1
                found = true
                break
            }
            h = (h + 1) & (CODEC_HT_SIZE - 1)
        }
        if !found {
            if pal_len >= CODEC_MAX_PALETTE {
                too_many = true
                break
            }
            idx = u16(pal_len)
            sc.palette[pal_len] = b
            pal_len += 1
            sc.ht_keys[h] = b
            sc.ht_vals[h] = idx + 1
        }

        last_b = b
        last_idx = idx
        sc.indices[i] = idx
    }

    if too_many {
        return encode_raw_fallback(mem.slice_to_bytes(blocks), dst)
    }

    sc.rle_counts[run_count] = u8(run_len - 1)
    sc.rle_vals[run_count] = last_idx
    run_count += 1

    if pal_len == 1 {
        write_u16_le(dst[0:2], 1)
        dst[2] = 0
        write_u16_le(dst[3:5], sc.palette[0])
        return dst[:5], true
    }

    bits := palette_bits_needed(pal_len)
    pal_bytes := pal_len * size_of(u16)

    bitpack_payload := (CHUNK_BLOCK_COUNT * int(bits) + 7) / 8
    rle_vals_bytes := (run_count * int(bits) + 7) / 8
    rle_payload := size_of(u32) + run_count + rle_vals_bytes

    use_rle := rle_payload * 10 < bitpack_payload * 7
    payload_bytes := rle_payload if use_rle else bitpack_payload
    total_bytes := CODEC_HDR_BYTES + pal_bytes + payload_bytes

    if total_bytes >= CODEC_HDR_BYTES + CHUNK_BYTES {
        return encode_raw_fallback(mem.slice_to_bytes(blocks), dst)
    }
    if total_bytes > len(dst) do return nil, false

    write_u16_le(dst[0:2], u16(pal_len))
    dst[2] = (bits | CODEC_FLAG_SPLIT_RLE) if use_rle else bits

    off := CODEC_HDR_BYTES
    mem.copy(&dst[off], &sc.palette[0], pal_bytes)
    off += pal_bytes

    if use_rle {
        write_u32_le(dst[off : off + 4], u32(run_count))
        off += 4
        mem.copy(&dst[off], &sc.rle_counts[0], run_count)
        off += run_count
        written := pack_u16_bits(sc.rle_vals[:run_count], bits, dst[off:])
        off += written
    } else {
        written := pack_u16_bits(sc.indices[:], bits, dst[off:])
        off += written
    }

    return dst[:off], true
}

chunk_decode_blocks :: proc "contextless" (src: []u8, blocks: []u16) -> bool {
    if len(blocks) != CHUNK_BLOCK_COUNT || len(src) < CODEC_HDR_BYTES do return false

    pal_len := int(read_u16_le(src[0:2]))
    mode_byte := src[2]

    if pal_len == 0 && mode_byte == 16 {
        if len(src) < CODEC_HDR_BYTES + CHUNK_BYTES do return false
        mem.copy(raw_data(blocks), &src[CODEC_HDR_BYTES], CHUNK_BYTES)
        return true
    }

    if pal_len <= 0 || pal_len > CODEC_MAX_PALETTE do return false
    pal_bytes := pal_len * size_of(u16)
    off := CODEC_HDR_BYTES + pal_bytes
    if len(src) < off do return false

    palette: [CODEC_MAX_PALETTE]u16
    mem.copy(&palette[0], &src[CODEC_HDR_BYTES], pal_bytes)

    bits := mode_byte & CODEC_BITS_MASK
    if bits == 0 {
        if pal_len != 1 do return false
        b := palette[0]
        for i in 0 ..< CHUNK_BLOCK_COUNT do blocks[i] = b
        return true
    }
    if bits > 12 do return false

    is_rle := (mode_byte & CODEC_FLAG_SPLIT_RLE) != 0
    b_u := uint(bits)
    mask := (u64(1) << b_u) - 1

    if is_rle {
        if len(src) < off + size_of(u32) do return false
        run_count := int(read_u32_le(src[off : off + 4]))
        off += size_of(u32)
        if run_count <= 0 || run_count > CHUNK_BLOCK_COUNT do return false
        if len(src) < off + run_count do return false
        counts := src[off : off + run_count]
        off += run_count

        packed_bytes := (run_count * int(bits) + 7) / 8
        if len(src) < off + packed_bytes do return false
        packed := src[off : off + packed_bytes]

        acc: u64 = 0
        avail: uint = 0
        in_pos := 0
        block_pos := 0

        for r in 0 ..< run_count {
            cnt := int(counts[r]) + 1
            if block_pos + cnt > CHUNK_BLOCK_COUNT do return false
            for avail < b_u {
                acc |= u64(packed[in_pos]) << avail
                in_pos += 1
                avail += 8
            }
            idx := int(acc & mask)
            acc >>= b_u
            avail -= b_u
            if idx >= pal_len do return false
            val := palette[idx]
            for j in 0 ..< cnt {
                blocks[block_pos + j] = val
            }
            block_pos += cnt
        }
        return block_pos == CHUNK_BLOCK_COUNT
    }

    packed_bytes := (CHUNK_BLOCK_COUNT * int(bits) + 7) / 8
    if len(src) < off + packed_bytes do return false
    packed := src[off : off + packed_bytes]

    acc: u64 = 0
    avail: uint = 0
    in_pos := 0

    for i in 0 ..< CHUNK_BLOCK_COUNT {
        for avail < b_u {
            acc |= u64(packed[in_pos]) << avail
            in_pos += 1
            avail += 8
        }
        idx := int(acc & mask)
        acc >>= b_u
        avail -= b_u
        if idx >= pal_len do return false
        blocks[i] = palette[idx]
    }
    return true
}

chunk_decode :: proc "contextless" (src: []u8, hdr: ^Chunk_Header) -> bool {
    if hdr == nil || hdr.tiles == nil do return false
    return chunk_decode_blocks(src, ([^]u16)(hdr.tiles)[:CHUNK_BLOCK_COUNT])
}


@(private = "file")
write_u16_le :: #force_inline proc "contextless" (dst: []u8, v: u16) {
    dst[0] = u8(v)
    dst[1] = u8(v >> 8)
}

@(private = "file")
read_u16_le :: #force_inline proc "contextless" (src: []u8) -> u16 {
    return u16(src[0]) | (u16(src[1]) << 8)
}

@(private = "file")
write_u32_le :: #force_inline proc "contextless" (dst: []u8, v: u32) {
    dst[0] = u8(v)
    dst[1] = u8(v >> 8)
    dst[2] = u8(v >> 16)
    dst[3] = u8(v >> 24)
}

@(private = "file")
read_u32_le :: #force_inline proc "contextless" (src: []u8) -> u32 {
    return u32(src[0]) | (u32(src[1]) << 8) | (u32(src[2]) << 16) | (u32(src[3]) << 24)
}

@(private = "file")
palette_bits_needed :: #force_inline proc "contextless" (count: int) -> u8 {
    if count <= 1 do return 0
    bits: u8 = 1
    cap := 2
    for cap < count {
        bits += 1
        cap <<= 1
    }
    return bits
}

@(private = "file")
pack_u16_bits :: proc "contextless" (src: []u16, bits: u8, dst: []u8) -> int {
    acc: u64 = 0
    bit_count: uint = 0
    b_u := uint(bits)
    out_pos := 0
    for v in src {
        acc |= u64(v) << bit_count
        bit_count += b_u
        for bit_count >= 8 {
            dst[out_pos] = u8(acc)
            out_pos += 1
            acc >>= 8
            bit_count -= 8
        }
    }
    if bit_count > 0 {
        dst[out_pos] = u8(acc)
        out_pos += 1
    }
    return out_pos
}

@(private = "file")
encode_raw_fallback :: proc "contextless" (blocks_bytes: []u8, dst: []u8) -> (encoded: []u8, ok: bool) {
    total := CODEC_HDR_BYTES + CHUNK_BYTES
    if len(dst) < total do return nil, false
    write_u16_le(dst[0:2], 0)
    dst[2] = 16
    mem.copy(&dst[CODEC_HDR_BYTES], raw_data(blocks_bytes), CHUNK_BYTES)
    return dst[:total], true
}