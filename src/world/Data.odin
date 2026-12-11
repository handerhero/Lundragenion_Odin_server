package world

import "core:c"
import ck "../chunk"
import ct "../contracts"
import gen "chunk_generation"
import geo "planet/geoologial"

SEGMENT_SHIFT       :: 12
SEGMENT_EDGE_BLOCKS :: 1 << SEGMENT_SHIFT
SEGMENT_QUANT_SHIFT :: QUANT_SHIFT + SEGMENT_SHIFT
CHUNK_SHIFT         :: ct.CHUNK_SHIFT
CHUNK_EDGE_BLOCKS   :: ct.CHUNK_EDGE
QUANT_SHIFT         :: ct.QUANT_SHIFT
QUANTS_PER_BLOCK    :: ct.QUANTS_PER_BLOCK
CHUNK_QUANT_SHIFT   :: QUANT_SHIFT + CHUNK_SHIFT
QUANTS_PER_CHUNK    :: i64(1) << CHUNK_QUANT_SHIFT
CHUNK_MASK          :: ct.CHUNK_MASK
BLOCKS_PER_QUANT    :: ct.BLOCKS_PER_QUANT

Quant_Pos :: ct.Quant_Pos

Chunk_Cache :: struct {
    valid: bool,
    coord: ck.Chunk_Coord,
    hdr:   ^ck.Chunk_Header,
}

// --- Масштаб кубосферы и 4D-пространство (W) ---

CUBE_FACE_COUNT :: geo.CUBE_FACE_COUNT
CUBE_FACE_EDGE  :: geo.CUBE_FACE_EDGE  // 8,388,608 блоков на ребро грани
CUBE_FACE_HALF  :: geo.CUBE_FACE_HALF  // 4,194,304

WORLD_SEGMENT_EDGE :: geo.WORLD_SEGMENT_EDGE
WORLD_EDGE         :: geo.WORLD_EDGE

WORLD_SIZE_X :: CUBE_FACE_EDGE
WORLD_SIZE_Y :: 65536
WORLD_SIZE_Z :: CUBE_FACE_EDGE

WORLD_MIN_CHUNK_Y :: ct.WORLD_MIN_CHUNK_Y
WORLD_MAX_CHUNK_Y :: ct.WORLD_MAX_CHUNK_Y

W_CORNER_SHEETS      :: geo.W_CORNER_SHEETS      // 4 листа 90°-голономии в углах
W_CORNER_SHEETS_MASK :: geo.W_CORNER_SHEETS_MASK
W_FACE_STRIDE_CHUNKS :: geo.W_FACE_STRIDE_CHUNKS // 16 чанков на грань по оси cw
W_FACE_STRIDE_BLOCKS :: i64(W_FACE_STRIDE_CHUNKS) * ck.CHUNK_EDGE

ABSOLUTE_COLD                     : f32 : geo.ABSOLUTE_COLD
AVG_TEMPERATURE_DEFAULT           : f32 : gen.AVG_TEMPERATURE_DEFAULT
WATER_WORLD_DEFAULT               : u16 : gen.WATER_WORLD_DEFAULT
PLANETARY_ROTATION_PERIOD_DEFAULT : u32 : 216000

Planet_Data :: struct {
    avg_temperature:           f32,
    planetary_rotation_period: u32,
    water_world:               u16,
}

DEFAULT_PLANET :: Planet_Data{
    avg_temperature           = AVG_TEMPERATURE_DEFAULT,
    planetary_rotation_period = PLANETARY_ROTATION_PERIOD_DEFAULT,
    water_world               = WATER_WORLD_DEFAULT,
}

WORLD_GEN_SO_PATH         :: gen.FASTNOISE2_LIB_PATH
WORLD_GEN_NODE_TREE       :: gen.WORLD_GEN_NODE_TREE
WORLD_GEN_SEED            : i32 : 1337
WORLD_GEN_FREQUENCY       : f32 : 0.01
WORLD_GEN_BASE_HEIGHT     : f32 : 64
WORLD_GEN_HEIGHT_AMP      : f32 : 24
WORLD_SEA_LEVEL           :: gen.WORLD_SEA_LEVEL
WORLD_SAVE_DIR            :: "world"
WORLD_SPAWN_RADIUS_XZ     :: 8
WORLD_SPAWN_HEIGHT_CHUNKS :: 4

OCTA_HALF_EDGE    :: CUBE_FACE_HALF
SEGMENTS_PER_EDGE :: CUBE_FACE_EDGE / WORLD_SEGMENT_EDGE
CHUNKS_PER_EDGE   :: CUBE_FACE_EDGE / ck.CHUNK_EDGE
HALF_SEGMENTS     :: SEGMENTS_PER_EDGE / 2
HALF_CHUNKS       :: CHUNKS_PER_EDGE / 2

#assert(WORLD_EDGE % WORLD_SEGMENT_EDGE == 0)
#assert(WORLD_SEGMENT_EDGE % ck.CHUNK_EDGE == 0)
#assert(WORLD_EDGE % 2 == 0)

Cube_Face :: geo.Cube_Face
Cube_Wrap :: geo.Cube_Wrap
Octa_Wrap :: geo.Octa_Wrap
Vec3d     :: geo.Vec3d

Cube_Wrap_4D :: struct {
    face:    Cube_Face,
    x, z:    i64,
    bw:      i64,
    w_sheet: i32,
    rot90:   u8,
    ok:      bool,
}

// Локальная декартова система координат клиента на поверхности сферы.
// Клиент всегда работает в плоском (dx, dy, dz), а ребра и 4D-листы углов
// транслируются прозрачно без швов и скачков.
Client_Frame_4D :: struct {
    face:     Cube_Face,
    origin_x: i64, // якорь на грани (блоки)
    origin_z: i64,
    w_sheet:  i32, // текущий 4D-лист Римана (0..3)
    rot90:    u8,  // поворот локальной плоскости клиента относительно грани (0..3)
}

Spawn_Target :: struct {
    face: Cube_Face,
    x, z: i64, // сегмент или блок в зависимости от функции
    bw:   i64,
}

REGION_SHIFT      :: 2
REGION_EDGE       :: 1 << REGION_SHIFT
CHUNKS_PER_REGION :: REGION_EDGE * REGION_EDGE * REGION_EDGE * REGION_EDGE // 4D-регион 4x4x4x4
REGION_MAGIC      :: 0x314E4752
REGION_MAGIC_V2   :: 0x324E4752
REGION_MAGIC_V3_4D:: 0x334E4752 // 4D-регионы с учётом cw

#assert(W_FACE_STRIDE_CHUNKS % REGION_EDGE == 0)

Region_File_Header :: struct #packed {
    magic:             u32,
    reg_coord:         ck.Chunk_Coord,
    chunk_count:       u32,
    uncompressed_size: u32,
    compressed_size:   u32,
}

CHUNK_FILE_MAGIC       :: 0x464B4E43
CHUNK_FILE_VERSION_RAW :: 1
CHUNK_FILE_VERSION     :: 2

Chunk_File_Header :: struct #packed {
    magic:             u32,
    format_version:    u32,
    coord:             ck.Chunk_Coord,
    chunk_version:     u32,
    flags:             u32,
    uncompressed_size: u32,
    compressed_size:   u32,
}

BMP_File_Header :: struct #packed {
    bf_type:      u16,
    bf_size:      u32,
    bf_reserved1: u16,
    bf_reserved2: u16,
    bf_off_bits:  u32,
}
#assert(size_of(BMP_File_Header) == 14)

BMP_Info_Header :: struct #packed {
    bi_size:             u32,
    bi_width:            i32,
    bi_height:           i32,
    bi_planes:           u16,
    bi_bit_count:        u16,
    bi_compression:      u32,
    bi_size_image:       u32,
    bi_x_pels_per_meter: i32,
    bi_y_pels_per_meter: i32,
    bi_clr_used:         u32,
    bi_clr_important:    u32,
}
#assert(size_of(BMP_Info_Header) == 40)

when ODIN_OS == .Windows {
    foreign import lz4_lib "../../Libs/lz4/liblz4_static.lib"
} else {
    foreign import lz4_lib "system:lz4"
}

foreign lz4_lib {
    LZ4_compressBound    :: proc(inputSize: c.int) -> c.int ---
    LZ4_compress_default :: proc(src: [^]u8, dst: [^]u8, srcSize: c.int, dstCapacity: c.int) -> c.int ---
    LZ4_decompress_safe  :: proc(src: [^]u8, dst: [^]u8, compressedSize: c.int, dstCapacity: c.int) -> c.int ---
}

Height_Cascade      :: gen.Height_Cascade
Height_Tile         :: gen.Height_Tile
WorldGenParams      :: gen.World_Gen_Params
Gen_Block_Palette   :: gen.Gen_Block_Palette
Rock_Strata_Palette :: gen.Rock_Strata_Palette
Resource_Kind       :: gen.Resource_Kind
Resource_Report     :: gen.Resource_Report
Plant_Kind          :: gen.Plant_Kind
Plant_Rule          :: gen.Plant_Rule
Plant_Block         :: gen.Plant_Block

BLOCK_AIR   :: gen.BLOCK_AIR
BLOCK_STONE :: gen.BLOCK_STONE
BLOCK_DIRT  :: gen.BLOCK_DIRT
BLOCK_GRASS :: gen.BLOCK_GRASS

// --- Упаковка / распаковка 4D-координаты W (грань + 4D-лист + локальный W) ---

cube_pack_bw :: #force_inline proc "contextless" (face: Cube_Face, w_local: i64 = 0) -> i64 {
    return i64(face) * W_FACE_STRIDE_BLOCKS + w_local
}

cube_unpack_bw :: #force_inline proc "contextless" (bw: i64) -> (face: Cube_Face, w_local: i64) {
    raw_f := geo.octa_floor_div(bw, W_FACE_STRIDE_BLOCKS)
    w_local = bw - raw_f * W_FACE_STRIDE_BLOCKS
    f_idx := ((raw_f % CUBE_FACE_COUNT) + CUBE_FACE_COUNT) % CUBE_FACE_COUNT
    face = Cube_Face(f_idx)
    return
}

cube_pack_cw :: #force_inline proc "contextless" (face: Cube_Face, w_sheet: i32 = 0) -> i32 {
    return i32(face) * W_FACE_STRIDE_CHUNKS + w_sheet
}

cube_unpack_cw :: #force_inline proc "contextless" (cw: i32) -> (face: Cube_Face, w_sheet: i32) {
    raw_f := geo.octa_floor_div(i64(cw), W_FACE_STRIDE_CHUNKS)
    w_sheet = cw - i32(raw_f) * W_FACE_STRIDE_CHUNKS
    f_idx := ((raw_f % CUBE_FACE_COUNT) + CUBE_FACE_COUNT) % CUBE_FACE_COUNT
    face = Cube_Face(f_idx)
    return
}

// --- 4D-обёртки блоков, чанков, сегментов и квантовых позиций ---

cube_wrap_block_4d :: proc "contextless" (bx, bz, bw: i64) -> Cube_Wrap_4D {
    face, w_local := cube_unpack_bw(bw)
    w_chunk := i32(geo.octa_floor_div(w_local, ck.CHUNK_EDGE))
    w_in_chunk := w_local - i64(w_chunk) * ck.CHUNK_EDGE
    sh := w_chunk & W_CORNER_SHEETS_MASK

    if bx >= -CUBE_FACE_HALF && bx < CUBE_FACE_HALF && bz >= -CUBE_FACE_HALF && bz < CUBE_FACE_HALF {
        return Cube_Wrap_4D{
            face    = face,
            x       = bx,
            z       = bz,
            bw      = cube_pack_bw(face, w_local),
            w_sheet = sh,
            rot90   = 0,
            ok      = true,
        }
    }

    w := geo.cube_wrap_cell_4d(face, bx, bz, sh, CUBE_FACE_HALF)
    upper_w := w_chunk & ~i32(W_CORNER_SHEETS_MASK)
    new_w_local := i64(upper_w | w.w_sheet) * ck.CHUNK_EDGE + w_in_chunk
    return Cube_Wrap_4D{
        face    = w.face,
        x       = w.x,
        z       = w.z,
        bw      = cube_pack_bw(w.face, new_w_local),
        w_sheet = w.w_sheet,
        rot90   = w.rot90,
        ok      = w.ok,
    }
}

cube_wrap_chunk_4d :: proc "contextless" (cx, cz, cw: i32) -> Cube_Wrap_4D {
    face, w_local_c := cube_unpack_cw(cw)
    sh := w_local_c & W_CORNER_SHEETS_MASK
    w := geo.cube_wrap_cell_4d(face, i64(cx), i64(cz), sh, HALF_CHUNKS)
    upper_w := w_local_c & ~i32(W_CORNER_SHEETS_MASK)
    new_cw := cube_pack_cw(w.face, upper_w | w.w_sheet)
    return Cube_Wrap_4D{
        face    = w.face,
        x       = w.x,
        z       = w.z,
        bw      = i64(new_cw) * ck.CHUNK_EDGE,
        w_sheet = w.w_sheet,
        rot90   = w.rot90,
        ok      = w.ok,
    }
}

cube_wrap_segment :: #force_inline proc "contextless" (face: Cube_Face, sx, sz: i64, w_sheet: i32 = 0) -> Cube_Wrap {
    return geo.cube_wrap_cell_4d(face, sx, sz, w_sheet, HALF_SEGMENTS)
}

// Бесшовный перенос 4D-позиции сущности через рёбра и 4D-листы углов кубосферы
cube_wrap_quant_pos_4d :: proc "contextless" (pos: ^Quant_Pos) -> (face: Cube_Face, rot90: u8, wrapped: bool) {
    bx := pos[0] >> QUANT_SHIFT
    bz := pos[2] >> QUANT_SHIFT
    bw := pos[3] >> QUANT_SHIFT
    face, _ = cube_unpack_bw(bw)

    if bx >= -CUBE_FACE_HALF && bx < CUBE_FACE_HALF && bz >= -CUBE_FACE_HALF && bz < CUBE_FACE_HALF {
        return face, 0, false
    }

    sub_x := pos[0] - (bx << QUANT_SHIFT)
    sub_z := pos[2] - (bz << QUANT_SHIFT)
    sub_w := pos[3] - (bw << QUANT_SHIFT)

    w := cube_wrap_block_4d(bx, bz, bw)
    if !w.ok do return face, 0, false

    // При повороте на rot90*90° нужно повернуть и суб-квантовое смещение внутри блока
    rsx, rsz: i64
    switch w.rot90 & 3 {
    case 0: rsx, rsz = sub_x, sub_z
    case 1: rsx, rsz = (QUANTS_PER_BLOCK - 1) - sub_z, sub_x
    case 2: rsx, rsz = (QUANTS_PER_BLOCK - 1) - sub_x, (QUANTS_PER_BLOCK - 1) - sub_z
    case:   rsx, rsz = sub_z, (QUANTS_PER_BLOCK - 1) - sub_x
    }

    pos[0] = (w.x << QUANT_SHIFT) + rsx
    pos[2] = (w.z << QUANT_SHIFT) + rsz
    pos[3] = (w.bw << QUANT_SHIFT) + sub_w
    return w.face, w.rot90, true
}

// --- Адаптер иллюзии плоской декартовой плоскости клиента ---

// Переводит локальное декартово смещение (dx, dz) относительно якоря клиента в глобальный 4D-блок
client_local_to_world_4d :: #force_inline proc "contextless" (frame: Client_Frame_4D, dx, dz: i64) -> Cube_Wrap_4D {
    rx, rz := geo.cube_rot_vec(dx, dz, frame.rot90)
    bw := cube_pack_bw(frame.face, i64(frame.w_sheet) * ck.CHUNK_EDGE)
    res := cube_wrap_block_4d(frame.origin_x + rx, frame.origin_z + rz, bw)
    res.rot90 = (frame.rot90 + res.rot90) & 3
    return res
}

// Сдвигает якорь клиента при движении на (step_dx, step_dz) по его декартовой плоскости.
// Если шаг переносит через ребро куба — грань и rot90 обновляются незаметно для клиента.
client_advance_frame_4d :: proc "contextless" (frame: ^Client_Frame_4D, step_dx, step_dz: i64) -> (crossed_edge: bool, rot_delta: u8) {
    if step_dx == 0 && step_dz == 0 do return false, 0

    // Последовательный перенос по X, затем по Z сохраняет общий 3D-лист (w_sheet=0) при обходе углов,
    // оставляя 4D-листы для перекрывающегося углового квадранта Q4 и прямого движения по W.
    rx, rz := geo.cube_rot_vec(step_dx, 0, frame.rot90)
    bw := cube_pack_bw(frame.face, i64(frame.w_sheet) * ck.CHUNK_EDGE)
    w1 := cube_wrap_block_4d(frame.origin_x + rx, frame.origin_z + rz, bw)
    if w1.ok {
        if w1.face != frame.face || w1.rot90 != 0 do crossed_edge = true
        frame.face     = w1.face
        frame.origin_x = w1.x
        frame.origin_z = w1.z
        frame.w_sheet  = w1.w_sheet
        frame.rot90    = (frame.rot90 + w1.rot90) & 3
        rot_delta      = (rot_delta + w1.rot90) & 3
    }

    rx2, rz2 := geo.cube_rot_vec(0, step_dz, frame.rot90)
    bw2 := cube_pack_bw(frame.face, i64(frame.w_sheet) * ck.CHUNK_EDGE)
    w2 := cube_wrap_block_4d(frame.origin_x + rx2, frame.origin_z + rz2, bw2)
    if w2.ok {
        if w2.face != frame.face || w2.rot90 != 0 do crossed_edge = true
        frame.face     = w2.face
        frame.origin_x = w2.x
        frame.origin_z = w2.z
        frame.w_sheet  = w2.w_sheet
        frame.rot90    = (frame.rot90 + w2.rot90) & 3
        rot_delta      = (rot_delta + w2.rot90) & 3
    }
    return
}

octa_block_to_chunk   :: #force_inline proc "contextless" (x, z: i64) -> (cx, cz: i64) { return geo.octa_floor_div(x, ck.CHUNK_EDGE), geo.octa_floor_div(z, ck.CHUNK_EDGE) }
octa_block_to_segment :: #force_inline proc "contextless" (x, z: i64) -> (sx, sz: i64) { return geo.octa_floor_div(x, WORLD_SEGMENT_EDGE), geo.octa_floor_div(z, WORLD_SEGMENT_EDGE) }

cube_encode :: #force_inline proc "contextless" (v: Vec3d) -> (face: Cube_Face, px, pz: f64) { return geo.cube_encode(v) }
cube_decode :: #force_inline proc "contextless" (face: Cube_Face, px, pz: f64) -> Vec3d { return geo.cube_decode(face, px, pz) }

climate_temperature :: proc{
    climate_temperature_face,
    climate_temperature_4d,
}

climate_temperature_face :: proc "contextless" (planet: Planet_Data, face: Cube_Face, x, y, z: i64, sea_level: i32 = WORLD_SEA_LEVEL) -> f32 {
    altitude_m := f64(y - i64(sea_level)) * geo.BLOCK_SIZE_METERS
    gp := geo.Geo_Planet_Params{avg_temperature = planet.avg_temperature, water_world = planet.water_world}
    t := geo.climate_sea_level_temperature(gp, face, x, z)
    if altitude_m > 0 do t -= f32(altitude_m * geo.CLIMATE_LAPSE_RATE)
    return max(t, ABSOLUTE_COLD)
}

climate_temperature_4d :: proc "contextless" (planet: Planet_Data, x, y, z, bw: i64, sea_level: i32 = WORLD_SEA_LEVEL) -> f32 {
    w := cube_wrap_block_4d(x, z, bw)
    return climate_temperature_face(planet, w.face, w.x, y, w.z, sea_level)
}

chunk_to_region_coord :: #force_inline proc "contextless" (coord: ck.Chunk_Coord) -> ck.Chunk_Coord {
    return {coord.x >> REGION_SHIFT, coord.y >> REGION_SHIFT, coord.z >> REGION_SHIFT, coord.w >> REGION_SHIFT}
}