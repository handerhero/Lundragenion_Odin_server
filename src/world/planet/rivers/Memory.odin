package rivers

import "core:fmt"
import "core:mem"
import "core:os"
import "vendor:zlib"

river_network_make :: proc(world_edge: i64) -> River_Network {
    return River_Network{
        world_edge    = world_edge,
        half_edge     = world_edge / 2,
        cell_blocks   = f64(world_edge) / f64(HYDRO_EDGE),
        bucket_blocks = world_edge / RIVER_BUCKET_EDGE,
        bucket_start  = make([]i32, RIVER_BUCKET_COUNT),
        bucket_count  = make([]u16, RIVER_BUCKET_COUNT),
    }
}

river_network_clear :: proc(net: ^River_Network) {
    if net == nil do return
    clear(&net.segments)
    clear(&net.bucket_items)
    if len(net.bucket_start) == RIVER_BUCKET_COUNT {
        mem.zero_slice(net.bucket_start)
    }
    if len(net.bucket_count) == RIVER_BUCKET_COUNT {
        mem.zero_slice(net.bucket_count)
    }
}

river_network_destroy :: proc(net: ^River_Network) {
    if net == nil do return
    delete(net.segments)
    delete(net.bucket_start)
    delete(net.bucket_count)
    delete(net.bucket_items)
    net^ = {}
}

river_file_path :: proc(save_dir: string) -> string {
    return fmt.tprintf("%s/rivers.bin", save_dir)
}

@(private = "file")
bytesplit_encode :: proc(dst, src: []u8, elem_size: int) {
    if len(src) == 0 do return
    count := len(src) / elem_size
    for b in 0 ..< elem_size {
        plane := dst[b*count : (b+1)*count]
        for i in 0 ..< count {
            plane[i] = src[i*elem_size + b]
        }
    }
}

@(private = "file")
bytesplit_decode :: proc(dst, src: []u8, elem_size: int) {
    if len(dst) == 0 do return
    count := len(dst) / elem_size
    for b in 0 ..< elem_size {
        plane := src[b*count : (b+1)*count]
        for i in 0 ..< count {
            dst[i*elem_size + b] = plane[i]
        }
    }
}

river_network_save :: proc(net: ^River_Network, seed: i32, save_dir: string) -> bool {
    if net == nil || len(net.bucket_start) != RIVER_BUCKET_COUNT || len(net.bucket_count) != RIVER_BUCKET_COUNT {
        return false
    }

    seg_bytes   := len(net.segments) * size_of(River_Segment)
    count_bytes := RIVER_BUCKET_COUNT * size_of(u16)
    item_bytes  := len(net.bucket_items) * size_of(i32)
    raw_len     := seg_bytes + count_bytes + item_bytes

    raw := make([]u8, raw_len)
    defer delete(raw)

    off := 0
    if seg_bytes > 0 {
        bytesplit_encode(raw[off : off + seg_bytes], mem.slice_to_bytes(net.segments[:]), size_of(River_Segment))
        off += seg_bytes
    }
    bytesplit_encode(raw[off : off + count_bytes], mem.slice_to_bytes(net.bucket_count), size_of(u16))
    off += count_bytes
    if item_bytes > 0 {
        n := len(net.bucket_items)
        dst := raw[off : off + item_bytes]
        p0, p1, p2, p3 := dst[0*n:1*n], dst[1*n:2*n], dst[2*n:3*n], dst[3*n:4*n]
        prev: i32 = 0
        for v, i in net.bucket_items {
            d := v - prev
            prev = v
            zz := u32((d << 1) ~ (d >> 31))
            p0[i] = u8(zz)
            p1[i] = u8(zz >> 8)
            p2[i] = u8(zz >> 16)
            p3[i] = u8(zz >> 24)
        }
    }

    bound := zlib.compressBound(zlib.uLong(raw_len))
    comp  := make([]u8, bound)
    defer delete(comp)

    comp_len := bound
    if z_res := zlib.compress(raw_data(comp), &comp_len, raw_data(raw), zlib.uLong(raw_len)); z_res != 0 {
        fmt.eprintln("[rivers] ошибка сжатия rivers.bin zlib:", z_res)
        return false
    }

    total := size_of(River_File_Header) + int(comp_len)
    file_bytes := make([]u8, total)
    defer delete(file_bytes)

    (^River_File_Header)(raw_data(file_bytes))^ = River_File_Header{
        magic             = RIVER_FILE_MAGIC,
        version           = RIVER_FILE_VERSION,
        seed              = seed,
        world_edge        = net.world_edge,
        seg_count         = u32(len(net.segments)),
        item_count        = u32(len(net.bucket_items)),
        uncompressed_size = u32(raw_len),
        compressed_size   = u32(comp_len),
    }
    mem.copy(&file_bytes[size_of(River_File_Header)], raw_data(comp), int(comp_len))

    path := river_file_path(save_dir)
    if err := os.write_entire_file(path, file_bytes); err != nil {
        fmt.eprintln("[rivers] не удалось сохранить:", path, err)
        return false
    }
    return true
}

river_network_load :: proc(net: ^River_Network, seed: i32, world_edge: i64, save_dir: string) -> bool {
    path := river_file_path(save_dir)
    if !os.exists(path) do return false

    data, err := os.read_entire_file(path, context.allocator)
    if err != nil do return false
    defer delete(data)

    if len(data) < size_of(River_File_Header) do return false
    hdr := (^River_File_Header)(raw_data(data))^

    if hdr.magic != RIVER_FILE_MAGIC ||
    hdr.version != RIVER_FILE_VERSION ||
    hdr.seed != seed ||
    hdr.world_edge != world_edge {
        return false
    }

    seg_bytes   := int(hdr.seg_count) * size_of(River_Segment)
    count_bytes := RIVER_BUCKET_COUNT * size_of(u16)
    item_bytes  := int(hdr.item_count) * size_of(i32)
    expected    := seg_bytes + count_bytes + item_bytes

    if int(hdr.uncompressed_size) != expected do return false
    comp_start := size_of(River_File_Header)
    comp_end   := comp_start + int(hdr.compressed_size)
    if comp_end > len(data) do return false

    raw := make([]u8, expected)
    defer delete(raw)

    uncomp_len := zlib.uLong(expected)
    if z_res := zlib.uncompress(raw_data(raw), &uncomp_len, raw_data(data[comp_start:comp_end]), zlib.uLong(hdr.compressed_size)); z_res != 0 || int(uncomp_len) != expected {
        return false
    }

    if net.world_edge != world_edge || len(net.bucket_start) != RIVER_BUCKET_COUNT {
        river_network_destroy(net)
        net^ = river_network_make(world_edge)
    } else {
        river_network_clear(net)
    }

    resize(&net.segments, int(hdr.seg_count))
    resize(&net.bucket_items, int(hdr.item_count))

    off := 0
    if seg_bytes > 0 {
        bytesplit_decode(mem.slice_to_bytes(net.segments[:]), raw[off : off + seg_bytes], size_of(River_Segment))
        off += seg_bytes
    }
    bytesplit_decode(mem.slice_to_bytes(net.bucket_count), raw[off : off + count_bytes], size_of(u16))
    off += count_bytes
    acc: i32 = 0
    for i in 0 ..< RIVER_BUCKET_COUNT {
        net.bucket_start[i] = acc
        acc += i32(net.bucket_count[i])
    }
    if item_bytes > 0 {
        n := int(hdr.item_count)
        src := raw[off : off + item_bytes]
        p0, p1, p2, p3 := src[0*n:1*n], src[1*n:2*n], src[2*n:3*n], src[3*n:4*n]
        prev: i32 = 0
        for i in 0 ..< n {
            zz := u32(p0[i]) | (u32(p1[i]) << 8) | (u32(p2[i]) << 16) | (u32(p3[i]) << 24)
            prev += i32((zz >> 1) ~ u32(-i32(zz & 1)))
            net.bucket_items[i] = prev
        }
    }
    return true
}