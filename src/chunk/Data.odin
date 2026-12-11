package chunk

import "core:mem"

CHUNK_EDGE        :: 32
TILE_EDGE         :: 4
TILES_PER_EDGE    :: CHUNK_EDGE / TILE_EDGE                            // 8
TILES_PER_CHUNK   :: TILES_PER_EDGE * TILES_PER_EDGE * TILES_PER_EDGE // 512
BLOCKS_PER_TILE   :: TILE_EDGE * TILE_EDGE * TILE_EDGE                // 64
CHUNK_BLOCK_COUNT :: TILES_PER_CHUNK * BLOCKS_PER_TILE                // 32768

TILE_BYTES  :: BLOCKS_PER_TILE * size_of(Block) // 128 байт (2 cache line)
CHUNK_BYTES :: TILES_PER_CHUNK * TILE_BYTES      // 64 KiB

CHUNK_ALIGN        :: 128
CHUNK_RECORD_BYTES :: CHUNK_BYTES + size_of(Chunk_Header)
FREE_TILES_KEEP    :: 256  // кэш освобождённых блоков (16 MiB)
FREE_HEADERS_KEEP  :: 1024 // кэш освобождённых заголовков

CODEC_MAX_PALETTE    :: 4096
CODEC_HT_SIZE        :: 8192 // степень двойки >= 2 * CODEC_MAX_PALETTE
CODEC_HDR_BYTES      :: 3    // u16 pal_len + u8 mode_and_bits
CODEC_FLAG_SPLIT_RLE :: u8(0x80)
CODEC_BITS_MASK      :: u8(0x1F)
CODEC_MAX_ENCODED    :: CODEC_HDR_BYTES + CHUNK_BYTES

// бит 0 — CHUNK_FLAG_DIRTY: чанк изменён (сервер по нему решает, писать ли регион)
CHUNK_FLAG_DIRTY :: 1 << 0

Block :: u16

Tile :: struct #align(128) {
    blocks: [BLOCKS_PER_TILE]Block,
}
#assert(size_of(Tile) == TILE_BYTES)

Chunk_Tiles :: [TILES_PER_CHUNK]Tile
#assert(size_of(Chunk_Tiles) == CHUNK_BYTES)

Chunk_Coord :: [4]i32

Chunk_Header :: struct {
    coord:   Chunk_Coord,
    tiles:   ^Chunk_Tiles,
    flags:   u32,
    version: u32,
}

Chunk_Store :: struct {
    allocator:     mem.Allocator,
    lookup:        map[Chunk_Coord]^Chunk_Header,
    free_headers:  [dynamic]^Chunk_Header,
    free_tiles:    [dynamic]^Chunk_Tiles,
    limit_bytes:   int, // 0 = без ограничения

    bytes_used:    int,
    created_total: u64,
    removed_total: u64,
    failed_total:  u64,
    last_fail_log: u64,
}

Chunk_Alloc_Status :: enum u8 {
    Ok,
    Exists,
    Limit_Reached,
    Out_Of_Memory,
}

// ~200 KiB; один экземпляр на воркер/поток (или через temp_allocator) — безопасно для стека Windows
Chunk_Codec_Scratch :: struct {
    palette:    [CODEC_MAX_PALETTE]u16,
    indices:    [CHUNK_BLOCK_COUNT]u16,
    rle_counts: [CHUNK_BLOCK_COUNT]u8,
    rle_vals:   [CHUNK_BLOCK_COUNT]u16,
    ht_keys:    [CODEC_HT_SIZE]u16,
    ht_vals:    [CODEC_HT_SIZE]u16, // 0 = пусто, иначе palette_idx + 1
}