package world

import "core:c"
import "core:fmt"
import "core:mem"
import "core:os"
import "vendor:zlib"
import ck "../chunk"
import gen "chunk_generation"
import cr "../core"
import ct "../contracts"

// =============================================================================
// MEMORY: Сериализация и хранение 4D-чанков и 4D-регионов на диске (LZ4 + Palette + ZLIB).
// =============================================================================

region_file_path :: proc(save_dir: string, reg_coord: ct.Chunk_Coord) -> string {
    return fmt.tprintf("%s/r.%d.%d.%d.%d.bin", save_dir, reg_coord.x, reg_coord.y, reg_coord.z, reg_coord.w)
}

chunk_path :: proc(dir: string, coord: ct.Chunk_Coord) -> string {
    return fmt.tprintf("%s/c_%d_%d_%d_%d.bin", dir, coord.x, coord.y, coord.z, coord.w)
}

// --- LZ4 + Кодек чанка ---

chunk_compress :: proc(hdr: ^ct.Chunk_Header, dst: []u8) -> (result: []u8, ok: bool) {
    pal_buf := make([]u8, ck.CODEC_MAX_ENCODED, context.temp_allocator)
    pal_data, pal_ok := ck.chunk_encode(hdr, pal_buf)
    if !pal_ok do return nil, false

    written := LZ4_compress_default(
    raw_data(pal_data), raw_data(dst),
    c.int(len(pal_data)), c.int(len(dst)),
    )
    if written <= 0 do return nil, false
    return dst[:int(written)], true
}

chunk_decompress :: proc(compressed: []u8, hdr: ^ct.Chunk_Header, is_palette := true) -> bool {
    if !is_palette {
        dst := mem.byte_slice(hdr.tiles, ct.CHUNK_BYTES)
        written := LZ4_decompress_safe(
        raw_data(compressed), raw_data(dst),
        c.int(len(compressed)), c.int(ct.CHUNK_BYTES),
        )
        return written == ct.CHUNK_BYTES
    }

    pal_buf := make([]u8, ck.CODEC_MAX_ENCODED, context.temp_allocator)
    written := LZ4_decompress_safe(
    raw_data(compressed), raw_data(pal_buf),
    c.int(len(compressed)), c.int(ck.CODEC_MAX_ENCODED),
    )
    if written <= 0 do return false
    return ck.chunk_decode(pal_buf[:int(written)], hdr)
}

chunk_save :: proc(hdr: ^ct.Chunk_Header, path: string) -> bool {
    bound := LZ4_compressBound(c.int(ck.CODEC_MAX_ENCODED))
    comp_buf := make([]u8, int(bound))
    defer delete(comp_buf)

    comp_data, ok := chunk_compress(hdr, comp_buf)
    if !ok {
        fmt.eprintln("chunk_save: сжатие palette+lz4 не удалось для", hdr.coord)
        return false
    }

    file_hdr := Chunk_File_Header{
        magic             = CHUNK_FILE_MAGIC,
        format_version    = CHUNK_FILE_VERSION,
        coord             = hdr.coord,
        chunk_version     = hdr.version,
        flags             = hdr.flags,
        uncompressed_size = ct.CHUNK_BYTES,
        compressed_size   = u32(len(comp_data)),
    }

    fd, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_TRUNC, transmute(os.Permissions)u32(0o644))
    if err != nil {
        fmt.eprintln("chunk_save: не удалось открыть", path, err)
        return false
    }
    defer os.close(fd)

    hdr_bytes := mem.byte_slice(&file_hdr, size_of(Chunk_File_Header))
    if _, werr := os.write(fd, hdr_bytes); werr != nil do return false
    if _, werr := os.write(fd, comp_data); werr != nil do return false
    return true
}

chunk_load :: proc(hdr: ^ct.Chunk_Header, path: string) -> bool {
    data, err := os.read_entire_file_from_path(path, context.allocator)
    if err != nil do return false
    defer delete(data)

    if len(data) < size_of(Chunk_File_Header) do return false
    file_hdr := (^Chunk_File_Header)(rawptr(raw_data(data)))^
    if file_hdr.magic != CHUNK_FILE_MAGIC || file_hdr.uncompressed_size != ct.CHUNK_BYTES do return false

    comp_start := size_of(Chunk_File_Header)
    comp_end   := comp_start + int(file_hdr.compressed_size)
    if comp_end > len(data) do return false
    is_pal := file_hdr.format_version >= CHUNK_FILE_VERSION
    if !chunk_decompress(data[comp_start:comp_end], hdr, is_pal) do return false

    hdr.coord   = file_hdr.coord
    hdr.version = file_hdr.chunk_version
    hdr.flags   = file_hdr.flags
    return true
}

chunk_load_or_generate :: proc(store: ^ct.Chunk_Store, coord: ct.Chunk_Coord, params: ^WorldGenParams, save_dir: string) -> ^ct.Chunk_Header {
    if hdr := cr.chunk_find(store, coord); hdr != nil do return hdr

    hdr := ck.chunk_create(store, coord)
    if hdr == nil do return nil

    path := chunk_path(save_dir, coord)
    if os.exists(path) {
        if !chunk_load(hdr, path) {
            fmt.eprintln("chunk_load_or_generate: чтение не удалось, генерирую заново:", coord)
            gen.world_gen_chunk(hdr, params)
        }
    } else {
        gen.world_gen_chunk(hdr, params)
    }
    return hdr
}

// --- 4D-регионы 4x4x4x4 (Palette + Bit-packing + ZLIB) ---

region_save :: proc(store: ^ct.Chunk_Store, reg_coord: ct.Chunk_Coord, save_dir: string, force_save := false) -> bool {
    min_x := reg_coord.x << REGION_SHIFT
    min_y := reg_coord.y << REGION_SHIFT
    min_z := reg_coord.z << REGION_SHIFT
    min_w := reg_coord.w << REGION_SHIFT

    batch: [dynamic]^ct.Chunk_Header
    defer delete(batch)

    has_dirty := false
    for dw in 0 ..< REGION_EDGE {
        for dx in 0 ..< REGION_EDGE {
            for dy in 0 ..< REGION_EDGE {
                for dz in 0 ..< REGION_EDGE {
                    coord := ct.Chunk_Coord{min_x + i32(dx), min_y + i32(dy), min_z + i32(dz), min_w + i32(dw)}
                    if hdr := cr.chunk_find(store, coord); hdr != nil {
                        append(&batch, hdr)
                        if (hdr.flags & ct.CHUNK_FLAG_DIRTY) != 0 do has_dirty = true
                    }
                }
            }
        }
    }

    if len(batch) == 0 || (!has_dirty && !force_save) do return true

    chunk_count := u32(len(batch))
    header_table_bytes := int(chunk_count) * (size_of(ct.Chunk_Coord) + size_of(u32))

    raw_uncompressed := make([dynamic]u8, header_table_bytes, header_table_bytes + int(chunk_count) * 4096, store.allocator)
    defer delete(raw_uncompressed)

    codec_scratch := new(ck.Chunk_Codec_Scratch, store.allocator)
    defer free(codec_scratch, store.allocator)

    pal_scratch := make([]u8, ck.CODEC_MAX_ENCODED, store.allocator)
    defer delete(pal_scratch, store.allocator)

    for hdr, i in batch {
        enc, ok := ck.chunk_encode(hdr, pal_scratch, codec_scratch)
        if !ok do return false
        (([^]ct.Chunk_Coord)(raw_data(raw_uncompressed)))[i] = hdr.coord
        sizes_ptr := ([^]u32)(&raw_uncompressed[int(chunk_count) * size_of(ct.Chunk_Coord)])
        sizes_ptr[i] = u32(len(enc))
        append(&raw_uncompressed, ..enc)
    }

    uncompressed_size := u32(len(raw_uncompressed))
    bound := zlib.compressBound(zlib.uLong(uncompressed_size))
    compressed_buf := make([]u8, bound, store.allocator)
    defer delete(compressed_buf, store.allocator)

    compressed_len: zlib.uLong = bound
    if z_res := zlib.compress(raw_data(compressed_buf), &compressed_len, raw_data(raw_uncompressed), zlib.uLong(uncompressed_size)); z_res != 0 {
        fmt.eprintln("[world] Ошибка сжатия региона zlib:", z_res)
        return false
    }

    total_file_size := size_of(Region_File_Header) + int(compressed_len)
    file_bytes := make([]u8, total_file_size, store.allocator)
    defer delete(file_bytes, store.allocator)

    f_hdr := (^Region_File_Header)(raw_data(file_bytes))
    f_hdr.magic             = REGION_MAGIC_V3_4D
    f_hdr.reg_coord         = reg_coord
    f_hdr.chunk_count       = chunk_count
    f_hdr.uncompressed_size = uncompressed_size
    f_hdr.compressed_size   = u32(compressed_len)

    mem.copy(&file_bytes[size_of(Region_File_Header)], raw_data(compressed_buf), int(compressed_len))

    path := region_file_path(save_dir, reg_coord)
    if write_err := os.write_entire_file(path, file_bytes); write_err != nil {
        fmt.eprintln("[world] Не удалось записать регион на диск:", path, write_err)
        return false
    }

    for hdr in batch do hdr.flags &= ~u32(ct.CHUNK_FLAG_DIRTY)
    return true
}

region_load :: proc(store: ^ct.Chunk_Store, reg_coord: ct.Chunk_Coord, save_dir: string) -> bool {
    path := region_file_path(save_dir, reg_coord)
    if !os.exists(path) do return false

    file_data, read_err := os.read_entire_file(path, store.allocator)
    if read_err != nil || len(file_data) < size_of(Region_File_Header) do return false
    defer delete(file_data, store.allocator)

    f_hdr := (^Region_File_Header)(raw_data(file_data))
    if f_hdr.magic != REGION_MAGIC && f_hdr.magic != REGION_MAGIC_V2 && f_hdr.magic != REGION_MAGIC_V3_4D do return false
    if len(file_data) < size_of(Region_File_Header) + int(f_hdr.compressed_size) do return false

    compressed_slice := file_data[size_of(Region_File_Header) : size_of(Region_File_Header) + int(f_hdr.compressed_size)]
    uncompressed_buf := make([]u8, f_hdr.uncompressed_size, store.allocator)
    defer delete(uncompressed_buf, store.allocator)

    uncomp_len: zlib.uLong = zlib.uLong(f_hdr.uncompressed_size)
    if z_res := zlib.uncompress(raw_data(uncompressed_buf), &uncomp_len, raw_data(compressed_slice), zlib.uLong(f_hdr.compressed_size)); z_res != 0 {
        fmt.eprintln("[world] Ошибка распаковки региона zlib:", z_res)
        return false
    }

    N := int(f_hdr.chunk_count)
    coords_ptr := ([^]ct.Chunk_Coord)(raw_data(uncompressed_buf))

    if f_hdr.magic == REGION_MAGIC {
        header_table_bytes := u32(N) * size_of(ct.Chunk_Coord)
        tiles_offset := header_table_bytes
        for i in 0 ..< N {
            coord := coords_ptr[i]
            hdr, _ := ck.chunk_ensure(store, coord, zero = false)
            if hdr == nil do return false
            mem.copy(hdr.tiles, &uncompressed_buf[tiles_offset], ct.CHUNK_BYTES)
            hdr.flags &= ~u32(ct.CHUNK_FLAG_DIRTY)
            tiles_offset += ct.CHUNK_BYTES
        }
        return true
    }

    sizes_off := N * size_of(ct.Chunk_Coord)
    sizes_ptr := ([^]u32)(&uncompressed_buf[sizes_off])
    off := sizes_off + N * size_of(u32)
    for i in 0 ..< N {
        sz := int(sizes_ptr[i])
        if off + sz > len(uncompressed_buf) do return false
        hdr, _ := ck.chunk_ensure(store, coords_ptr[i], zero = false)
        if hdr == nil do return false
        if !ck.chunk_decode(uncompressed_buf[off : off + sz], hdr) do return false
        hdr.flags &= ~u32(ct.CHUNK_FLAG_DIRTY)
        off += sz
    }
    return true
}

region_unload :: proc(store: ^ct.Chunk_Store, reg_coord: ct.Chunk_Coord, save_dir: string, force_save := false) -> bool {
    region_save(store, reg_coord, save_dir, force_save)
    min_x := reg_coord.x << REGION_SHIFT
    min_y := reg_coord.y << REGION_SHIFT
    min_z := reg_coord.z << REGION_SHIFT
    min_w := reg_coord.w << REGION_SHIFT
    for dw in 0 ..< REGION_EDGE {
        for dx in 0 ..< REGION_EDGE {
            for dy in 0 ..< REGION_EDGE {
                for dz in 0 ..< REGION_EDGE {
                    ck.chunk_remove(store, ct.Chunk_Coord{min_x + i32(dx), min_y + i32(dy), min_z + i32(dz), min_w + i32(dw)})
                }
            }
        }
    }
    return true
}

chunk_store_save_all :: proc(store: ^ct.Chunk_Store, save_dir: string) {
    unique_regions := make(map[ct.Chunk_Coord]bool, 64, context.temp_allocator)
    for coord in store.lookup {
        unique_regions[chunk_to_region_coord(coord)] = true
    }
    for reg_coord in unique_regions {
        region_save(store, reg_coord, save_dir)
    }
}
