package chunk

import ct "../contracts"

// Общие определения живут в Contracts (единственное определение); здесь только алиасы.
Block             :: ct.Block
CHUNK_EDGE        :: ct.CHUNK_EDGE
CHUNK_BLOCK_COUNT :: ct.CHUNK_BLOCK_COUNT
TILE_EDGE         :: ct.TILE_EDGE
TILES_PER_EDGE    :: ct.TILES_PER_EDGE
TILES_PER_CHUNK   :: ct.TILES_PER_CHUNK
BLOCKS_PER_TILE   :: ct.BLOCKS_PER_TILE
TILE_BYTES        :: ct.TILE_BYTES
CHUNK_BYTES       :: ct.CHUNK_BYTES
CHUNK_FLAG_DIRTY  :: ct.CHUNK_FLAG_DIRTY
Tile              :: ct.Tile
Chunk_Tiles       :: ct.Chunk_Tiles
Chunk_Coord       :: ct.Chunk_Coord
Chunk_Header      :: ct.Chunk_Header
Chunk_Store       :: ct.Chunk_Store

// Только для владельца хранилища (chunk): параметры аллокации и кодека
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
