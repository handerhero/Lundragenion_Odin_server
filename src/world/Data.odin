package world

import "core:c"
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
    coord: ct.Chunk_Coord,
    hdr:   ^ct.Chunk_Header,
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
W_FACE_STRIDE_BLOCKS :: i64(W_FACE_STRIDE_CHUNKS) * ct.CHUNK_EDGE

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
CHUNKS_PER_EDGE   :: CUBE_FACE_EDGE / ct.CHUNK_EDGE
HALF_SEGMENTS     :: SEGMENTS_PER_EDGE / 2
HALF_CHUNKS       :: CHUNKS_PER_EDGE / 2

#assert(WORLD_EDGE % WORLD_SEGMENT_EDGE == 0)
#assert(WORLD_SEGMENT_EDGE % ct.CHUNK_EDGE == 0)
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
    reg_coord:         ct.Chunk_Coord,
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
    coord:             ct.Chunk_Coord,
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

// --- 4D-обёртки блоков, чанков, сегментов и квантовых позиций ---

// --- Адаптер иллюзии плоской декартовой плоскости клиента ---
