package chunk

import "core:mem"

chunk_store_init :: proc(store: ^Chunk_Store, allocator := context.allocator) {
    if store == nil do return
    chunk_store_destroy(store)
    store.allocator    = allocator
    store.lookup       = make(map[Chunk_Coord]^Chunk_Header, 1024, allocator)
    store.free_headers = make([dynamic]^Chunk_Header, allocator)
    store.free_tiles   = make([dynamic]^Chunk_Tiles, allocator)
}

chunk_store_destroy :: proc(store: ^Chunk_Store) {
    if store == nil do return
    for _, hdr in store.lookup {
        free(hdr.tiles, store.allocator)
        free(hdr, store.allocator)
    }
    for tiles in store.free_tiles do free(tiles, store.allocator)
    for hdr in store.free_headers do free(hdr, store.allocator)
    delete(store.lookup)
    delete(store.free_tiles)
    delete(store.free_headers)
    store^ = {}
}

mem_chunk_ensure :: proc(
store: ^Chunk_Store,
coord: Chunk_Coord,
zero := true,
) -> (hdr: ^Chunk_Header, status: Chunk_Alloc_Status) {
    if store == nil do return nil, .Out_Of_Memory
    if existing, found := store.lookup[coord]; found {
        return existing, .Exists
    }
    if store.limit_bytes > 0 && store.bytes_used + CHUNK_RECORD_BYTES > store.limit_bytes {
        return nil, .Limit_Reached
    }

    tiles := alloc_tiles(store, zero)
    if tiles == nil do return nil, .Out_Of_Memory

    new_hdr := alloc_header(store)
    if new_hdr == nil {
        release_tiles(store, tiles)
        return nil, .Out_Of_Memory
    }

    new_hdr^ = Chunk_Header{coord = coord, tiles = tiles}
    store.lookup[coord] = new_hdr
    store.bytes_used += CHUNK_RECORD_BYTES
    store.created_total += 1
    return new_hdr, .Ok
}

chunk_remove :: proc(store: ^Chunk_Store, coord: Chunk_Coord) -> bool {
    if store == nil do return false
    hdr, found := store.lookup[coord]
    if !found do return false

    delete_key(&store.lookup, coord)
    release_tiles(store, hdr.tiles)
    release_header(store, hdr)
    store.bytes_used -= CHUNK_RECORD_BYTES
    store.removed_total += 1
    return true
}

mem_codec_scratch_temp :: proc() -> ^Chunk_Codec_Scratch {
    return new(Chunk_Codec_Scratch, context.temp_allocator)
}

@(private = "file")
alloc_tiles :: proc(store: ^Chunk_Store, zero: bool) -> ^Chunk_Tiles {
    if len(store.free_tiles) > 0 {
        tiles := pop(&store.free_tiles)
        if zero do mem.zero(tiles, CHUNK_BYTES)
        return tiles
    }
    ptr, err := mem.alloc(CHUNK_BYTES, CHUNK_ALIGN, store.allocator)
    if err != nil || ptr == nil do return nil
    return (^Chunk_Tiles)(ptr)
}

@(private = "file")
release_tiles :: proc(store: ^Chunk_Store, tiles: ^Chunk_Tiles) {
    if len(store.free_tiles) < FREE_TILES_KEEP {
        append(&store.free_tiles, tiles)
    } else {
        free(tiles, store.allocator)
    }
}

@(private = "file")
alloc_header :: proc(store: ^Chunk_Store) -> ^Chunk_Header {
    if len(store.free_headers) > 0 {
        return pop(&store.free_headers)
    }
    hdr, err := new(Chunk_Header, store.allocator)
    if err != nil do return nil
    return hdr
}

@(private = "file")
release_header :: proc(store: ^Chunk_Store, hdr: ^Chunk_Header) {
    if len(store.free_headers) < FREE_HEADERS_KEEP {
        append(&store.free_headers, hdr)
    } else {
        free(hdr, store.allocator)
    }
}