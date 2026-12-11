package rivers

import geo "../geoologial"

// --- Константы гидрологии и пространственного индекса (6 граней кубосферы) ---

HYDRO_EDGE       :: geo.L2_EDGE // 512 ячеек на ребро грани (1:1 с L2)
HYDRO_HALF       :: HYDRO_EDGE / 2
HYDRO_FACE_COUNT :: HYDRO_EDGE * HYDRO_EDGE
HYDRO_COUNT      :: geo.CUBE_FACE_COUNT * HYDRO_FACE_COUNT // 1,572,864 ячеек

RIVER_BUCKET_EDGE       :: geo.L3_EDGE // 256 бакетов на ребро грани (1:1 с L3)
RIVER_BUCKET_HALF       :: RIVER_BUCKET_EDGE / 2
RIVER_BUCKET_FACE_COUNT :: RIVER_BUCKET_EDGE * RIVER_BUCKET_EDGE
RIVER_BUCKET_COUNT      :: geo.CUBE_FACE_COUNT * RIVER_BUCKET_FACE_COUNT

RIVER_FILE_MAGIC   :: 0x31564952 // "RIV1"
RIVER_FILE_VERSION :: 3          // v3: 6-гранная кубосфера + face в River_Segment

// --- Параметры генерации и вырезания рек ---

River_Gen_Params :: struct {
    min_source_elev:  f32,
    min_source_humid: f32,
    source_spacing:   int,
    min_path_cells:   int,
    meander_amp:      f64,
}

DEFAULT_RIVER_PARAMS :: River_Gen_Params{
    min_source_elev  = 380.0,
    min_source_humid = 0.22,
    source_spacing   = 7,
    min_path_cells   = 5,
    meander_amp      = 85.0,
}

// --- Входные данные и структуры сети ---

Hydro_Cell :: struct {
    elev:   f32,
    humid:  f32,
    is_sea: bool,
}

River_Segment :: struct {
    face:     geo.Cube_Face, // грань кубосферы
    x0, z0:   f64,           // локальные мировые координаты на грани (блоки)
    x1, z1:   f64,
    wy0, wy1: f32,
    w0, w1:   f32,
    d0, d1:   f32,
    vs0, vs1: f32,
}

River_Sample :: struct {
    out_h:     f32,
    water_y:   f32,
    has_water: bool,
    in_valley: bool,
}

River_Network :: struct {
    world_edge:    i64, // CUBE_FACE_EDGE (8,388,608)
    half_edge:     i64, // CUBE_FACE_HALF (4,194,304)
    cell_blocks:   f64,
    bucket_blocks: i64,
    segments:      [dynamic]River_Segment,
    bucket_start:  []i32,
    bucket_count:  []u16,
    bucket_items:  [dynamic]i32,
}

@(private = "package")
PF_Node :: struct {
    spill: f32,
    hops:  u32,
    idx:   i32,
}

River_File_Header :: struct #packed {
    magic:             u32,
    version:           u32,
    seed:              i32,
    world_edge:        i64,
    seg_count:         u32,
    item_count:        u32,
    uncompressed_size: u32,
    compressed_size:   u32,
}