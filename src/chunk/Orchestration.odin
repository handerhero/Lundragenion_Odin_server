package chunk

import "core:fmt"

chunk_ensure :: proc(store: ^Chunk_Store, coord: Chunk_Coord, zero := true) -> (hdr: ^Chunk_Header, created: bool) {
    res_hdr, status := mem_chunk_ensure(store, coord, zero)
    switch status {
    case .Ok:
        return res_hdr, true
    case .Exists:
        return res_hdr, false
    case .Limit_Reached, .Out_Of_Memory:
        note_failure(store, coord, status)
        return nil, false
    }
    return nil, false
}

chunk_create :: proc(store: ^Chunk_Store, coord: Chunk_Coord) -> ^Chunk_Header {
    hdr, _ := chunk_ensure(store, coord)
    return hdr
}

@(private = "file")
note_failure :: proc(store: ^Chunk_Store, coord: Chunk_Coord, status: Chunk_Alloc_Status) {
    if store == nil do return
    store.failed_total += 1
    if store.failed_total == 1 || store.failed_total - store.last_fail_log >= 1000 {
        store.last_fail_log = store.failed_total
        reason := "достигнут лимит хранилища" if status == .Limit_Reached else "закончилась память (ОЗУ)"
        fmt.eprintln(
        "[chunk_store] не удалось создать чанк", coord, "—", reason,
        "| занято", store.bytes_used / (1024 * 1024), "MiB, чанков", len(store.lookup),
        "| отказов всего", store.failed_total,
        )
    }
}

// [Orchestration] — Использует temp scratch через Memory, если scratch == nil
chunk_encode_blocks :: proc(
blocks: []u16,
dst: []u8,
scratch: ^Chunk_Codec_Scratch = nil,
) -> (encoded: []u8, ok: bool) {
    sc := scratch != nil ? scratch : mem_codec_scratch_temp()
    return chunk_encode_blocks_pure(blocks, dst, sc)
}

chunk_encode :: proc(
hdr: ^Chunk_Header,
dst: []u8,
scratch: ^Chunk_Codec_Scratch = nil,
) -> (encoded: []u8, ok: bool) {
    if hdr == nil || hdr.tiles == nil do return nil, false
    return chunk_encode_blocks(([^]u16)(hdr.tiles)[:CHUNK_BLOCK_COUNT], dst, scratch)
}