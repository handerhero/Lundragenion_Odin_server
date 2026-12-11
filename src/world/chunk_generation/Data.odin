package chunk_generation

import "core:c"
import "core:dynlib"
import "core:math"
import ck "../../chunk"
import ct "../../contracts"
import geo "../planet/geoologial"

HALF_CHUNKS :: (geo.CUBE_FACE_EDGE / ck.CHUNK_EDGE) / 2

// Эквивалентный радиус сферы в блоках (1.0 блок на шаг сетки в центре грани кубосферы)
PLANET_SPHERE_RADIUS :: f64(geo.CUBE_FACE_EDGE) * 2.0 / math.PI

when ODIN_OS == .Windows {
    FASTNOISE2_LIB_PATH :: "Libs/FastNoise2/bin/FastNoise.dll"
} else {
    FASTNOISE2_LIB_PATH :: "Libs/FastNoise2/lib/libFastNoise.so"
}

WORLD_GEN_NODE_TREE :: cstring("DQkGDA==")
WORLD_SEA_LEVEL     :: i32(64)
RIVER_MIN_SEA_FETCH :: u8(110)

AVG_TEMPERATURE_DEFAULT : f32 : 13.0
WATER_WORLD_DEFAULT     : u16 : max(u16) / 2

DEFAULT_GEO_PLANET :: geo.Geo_Planet_Params{
    avg_temperature = AVG_TEMPERATURE_DEFAULT,
    water_world     = WATER_WORLD_DEFAULT,
}

CASCADE_STEPS           :: 4
CASCADE_SHIFT           :: 12 / CASCADE_STEPS
CASCADE_RATIO           :: 1 << CASCADE_SHIFT
CASCADE_TILE            :: 32
CASCADE_TILE_PAD        :: 2
CASCADE_PADDED_TILE     :: CASCADE_TILE + 2 * CASCADE_TILE_PAD
CASCADE_DIFFUSION_STEPS :: 3
CASCADE_WINDOW          :: CASCADE_PADDED_TILE / CASCADE_RATIO + 6
CASCADE_CACHE_SETS      :: 128

#assert(geo.WORLD_SEGMENT_EDGE == 1 << 12)
#assert(12 % CASCADE_STEPS == 0)
#assert(ck.CHUNK_EDGE == CASCADE_TILE)
#assert(CASCADE_RATIO <= CASCADE_TILE)

CASCADE_BASE_AMPLITUDE :: 240.0
CASCADE_HURST          :: 0.85
CASCADE_WAVELENGTH_K   :: 2.0

Height_Tile :: struct {
    h:     [CASCADE_TILE * CASCADE_TILE]f32,
    rough: [CASCADE_TILE * CASCADE_TILE]f32,
    tect:  [CASCADE_TILE * CASCADE_TILE]f32,
    min_h: f32,
    max_h: f32,
}

LANDFORM_WAVELENGTH :: f32(620.0)
TERRACE_STEP_HEIGHT :: f32(13.0)

BEACH_HEIGHT        :: f32(3.0)
SNOW_LINE           :: f32(1100.0)
SLOPE_SCREE_START   :: f32(1.10)
SLOPE_CLIFF_START   :: f32(1.55)

CAVE_GRID_EDGE      :: (ck.CHUNK_EDGE / ck.TILE_EDGE) + 1
CAVE_FREQUENCY      :: f32(0.025)
CAVE_BASE_THRESHOLD :: f32(0.58)

OVERHANG_FREQUENCY  :: f32(0.042)
OVERHANG_MAX_AMP    :: f32(16.0)

POND_CELL_SIZE      :: i64(128)
POND_CHANCE         :: f32(0.28)

BLOCK_AIR   : ck.Block : 0
BLOCK_STONE : ck.Block : 1
BLOCK_DIRT  : ck.Block : 2
BLOCK_GRASS : ck.Block : 3

Gen_Block_Palette :: struct {
    air, stone, dirt, grass, sand, snow, water: ck.Block,
    ice, log, leaves, tall_grass:               ck.Block,
    granite, limestone, sandstone, shale, basalt, gravel: ck.Block,
    iron_ore, coal_ore, copper_ore, gold_ore, sulfur_ore: ck.Block,
}

Rock_Strata_Palette :: struct {
    granite:   ck.Block,
    limestone: ck.Block,
    sandstone: ck.Block,
    shale:     ck.Block,
    basalt:    ck.Block,
    gravel:    ck.Block,
}

Resource_Kind :: enum u8 {
    Iron,
    Coal,
    Copper,
    Gold,
    Sulfur,
}

Resource_Report :: struct {
    kind:      Resource_Kind,
    avg_conc:  f32,
    peak_conc: f32,
    prob_hit:  f32,
    depth_min: i32,
    depth_max: i32,
}

Active_Ore_Entry :: struct {
    kind:  geo.Mineral_Kind,
    block: ck.Block,
}

Ore_Block_Binding :: struct {
    kind:       geo.Mineral_Kind,
    block_name: string,
}

@(rodata)
ORE_BINDINGS := [?]Ore_Block_Binding{
    {.Bog_Iron,           "base:iron_ore"},
    {.Iron_BIF,           "base:iron_ore"},
    {.Iron_Skarn,         "base:iron_ore"},
    {.Coal_Bituminous,    "base:coal_ore"},
    {.Peat_Lignite,       "base:coal_ore"},
    {.Native_Copper,      "base:copper_ore"},
    {.Copper_Porph,       "base:copper_ore"},
    {.Gold_Placer,        "base:gold_ore"},
    {.Gold_Vein,          "base:gold_ore"},
    {.Sulfur_Volcanic,    "base:sulfur_ore"},
    {.Tin_Cassiterite,    "base:tin_ore"},
    {.Lead_Galena,        "base:lead_ore"},
    {.Silver_Sulfosalt,   "base:silver_ore"},
    {.Zinc_Sphalerite,    "base:zinc_ore"},
    {.Nickel_Sulfide,     "base:nickel_ore"},
    {.Bauxite_Al,         "base:bauxite_ore"},
    {.Uranium_Roll,       "base:uranium_ore"},
    {.Rock_Salt,          "base:salt_ore"},
    {.Titanium_Rutile,    "base:titanium_ore"},
    {.Platinum_PGM,       "base:platinum_ore"},
    {.Diamond_Kimberlite, "base:diamond_ore"},
    {.Lithium_Pegmatite,  "base:lithium_ore"},
    {.Tungsten_Wolfram,   "base:tungsten_ore"},
    {.Quartz_Crystal,     "base:quartz_ore"},
}

PLANT_MAX_HEIGHT :: i64(12)

Plant_Kind :: enum u8 {
    Oak,
    Birch,
    Pine,
    Jungle,
    Acacia,
    Cherry,
}

Plant_Rule :: struct {
    humidity_range_min:    f32,
    humidity_range_max:    f32,
    temperature_range_min: f32,
    temperature_range_max: f32,
    elevation_range_min:   i32,
    elevation_range_max:   i32,
    soil:                  ct.Category_Id,
}

Plant_Block :: struct {
    kind:       Plant_Kind,
    height:     i32,
    leaf_block: ck.Block,
}

Chunk_Column_Scratch :: struct {
    surf:        [ck.CHUNK_EDGE * ck.CHUNK_EDGE]i64,
    water_y:     [ck.CHUNK_EDGE * ck.CHUNK_EDGE]i64,
    slope:       [ck.CHUNK_EDGE * ck.CHUNK_EDGE]f32,
    overhang:    [ck.CHUNK_EDGE * ck.CHUNK_EDGE]f32,
    temp_c:      [ck.CHUNK_EDGE * ck.CHUNK_EDGE]f32,
    top:         [ck.CHUNK_EDGE * ck.CHUNK_EDGE]ck.Block,
    filler:      [ck.CHUNK_EDGE * ck.CHUNK_EDGE]ck.Block,
    karst:       [ck.CHUNK_EDGE * ck.CHUNK_EDGE]f32,
    geo_cols:    [ck.CHUNK_EDGE * ck.CHUNK_EDGE]geo.Geo_Sample,
    max_karst:   f32,
    max_tect:    f32,
    max_overh:   f32,
    max_water_y: i64,
}

FN2_SIMPLEX_SCALE :: geo.FN2_SIMPLEX_SCALE
FN2_Node :: rawptr

FN2_NewFromEncodedNodeTree_Proc :: #type proc "c" (encodedNodeTree: cstring, maxFeatureSet: u32) -> FN2_Node
FN2_DeleteNodeRef_Proc          :: #type proc "c" (node: FN2_Node)
FN2_GetActiveFeatureSet_Proc    :: #type proc "c" (node: FN2_Node) -> u32
FN2_GenUniformGrid2D_Proc       :: #type proc "c" (
node: FN2_Node, noiseOut: [^]f32,
xOffset, yOffset: f32,
xCount, yCount: c.int,
xStepSize, yStepSize: f32,
seed: c.int, outMinMax: [^]f32,
)
FN2_GenUniformGrid3D_Proc       :: #type proc "c" (
node: FN2_Node, noiseOut: [^]f32,
xOffset, yOffset, zOffset: f32,
xCount, yCount, zCount: c.int,
xStepSize, yStepSize, zStepSize: f32,
seed: c.int, outMinMax: [^]f32,
)

FastNoise2_Lib :: struct {
    handle:                 dynlib.Library,
    new_from_tree:          FN2_NewFromEncodedNodeTree_Proc,
    delete_node:            FN2_DeleteNodeRef_Proc,
    get_active_feature_set: FN2_GetActiveFeatureSet_Proc,
    gen_uniform_grid_2d:    FN2_GenUniformGrid2D_Proc,
    gen_uniform_grid_3d:    FN2_GenUniformGrid3D_Proc,
}

FN2_GetMetadataCount_Proc   :: #type proc "c" () -> c.int
FN2_GetMetadataName_Proc    :: #type proc "c" (id: c.int) -> cstring
FN2_NewFromMetadata_Proc    :: #type proc "c" (id: c.int, maxFeatureSet: u32) -> FN2_Node
FN2_GenPositionArray3D_Proc :: geo.FN2_GenPositionArray3D_Proc

FN2_Meta :: struct {
    get_count:             FN2_GetMetadataCount_Proc,
    get_name:              FN2_GetMetadataName_Proc,
    new_from_metadata:     FN2_NewFromMetadata_Proc,
    gen_position_array_3d: FN2_GenPositionArray3D_Proc,
}

World_Gen_Params :: struct {
    node:        FN2_Node,
    seed:        i32,
    frequency:   f32,
    base_height: f32,
    height_amp:  f32,
    planet:      geo.Geo_Planet_Params,
    cascade:     ^Height_Cascade,
    sea_level:   i32,
    blocks:      Gen_Block_Palette,
}

cascade_unpack_cw :: #force_inline proc "contextless" (cw: i32) -> (face: geo.Cube_Face, w_sheet: i32) {
    raw_f := geo.octa_floor_div(i64(cw), geo.W_FACE_STRIDE_CHUNKS)
    w_sheet = cw - i32(raw_f) * geo.W_FACE_STRIDE_CHUNKS
    f_idx := ((raw_f % geo.CUBE_FACE_COUNT) + geo.CUBE_FACE_COUNT) % geo.CUBE_FACE_COUNT
    face = geo.Cube_Face(f_idx)
    return
}

cascade_spacing :: #force_inline proc "contextless" (level: int) -> i64 {
    return geo.WORLD_SEGMENT_EDGE >> uint(CASCADE_SHIFT * level)
}

cascade_half_cells :: #force_inline proc "contextless" (level: int) -> i64 {
    return geo.CUBE_FACE_HALF / cascade_spacing(level)
}

cascade_amplitude :: proc(level: int) -> f64 {
    return CASCADE_BASE_AMPLITUDE * math.pow(f64(CASCADE_RATIO), -CASCADE_HURST * f64(level - 1))
}

smooth_terrace_f32 :: #force_inline proc "contextless" (h, step: f32) -> f32 {
    scaled := h / step
    base   := math.floor(scaled)
    frac   := scaled - base
    shelf  := geo.smoothstep_f32(0.68, 0.98, frac)
    return (base + shelf) * step
}

landform_shape_detail :: #force_inline proc "contextless" (n, lf, rp, tp: f32) -> (detail_out, amp_scale: f32) {
    orogeny   := geo.smoothstep_f32(0.22, 0.60, max(rp, tp))
    w_crag    := geo.smoothstep_f32(0.15, 0.45, lf) * orogeny
    w_terrace := clamp(geo.smoothstep_f32(-0.20, 0.25, lf) - w_crag, 0.0, 1.0) * orogeny
    w_plain   := clamp(1.0 - w_crag - w_terrace, 0.0, 1.0)

    ridged := 1.0 - 2.0 * abs(n)
    detail_out = n * (1.0 - w_crag * 0.75) + ridged * (w_crag * 0.75)
    amp_scale  = w_plain * 0.65 + w_terrace * 0.92 + w_crag * 1.28
    return
}

pond_hash64 :: #force_inline proc "contextless" (seed: i32, face: geo.Cube_Face, cx, cz: i64) -> u64 {
    z := u64(seed) * 0x9E3779B97F4A7C15
    z ~= u64(face) * 0x517CC1B727220A95
    z ~= u64(cx)   * 0x94D049BB133111EB
    z ~= u64(cz)   * 0xD6E8FEB86659FD93
    z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
    z = (z ~ (z >> 27)) * 0x94D049BB133111EB
    return z ~ (z >> 31)
}

pond_rand_f32 :: #force_inline proc "contextless" (h: ^u64) -> f32 {
    h^ = (h^ ~ (h^ >> 30)) * 0xBF58476D1CE4E5B9
    return f32(h^ & 0xFFFFFF) / f32(0x1000000)
}

trilerp_grid :: #force_inline proc "contextless" (v000, v100, v010, v110, v001, v101, v011, v111, fx, fy, fz: f32) -> f32 {
    a00 := v000 + (v100 - v000) * fx
    a10 := v010 + (v110 - v010) * fx
    a01 := v001 + (v101 - v001) * fx
    a11 := v011 + (v111 - v011) * fx
    b0  := a00 + (a10 - a00) * fy
    b1  := a01 + (a11 - a01) * fy
    return b0 + (b1 - b0) * fz
}

rock_kind_to_block :: #force_inline proc "contextless" (pal: ^Rock_Strata_Palette, rk: geo.Rock_Kind) -> ck.Block {
    switch rk {
    case .Granite:   return pal.granite
    case .Shale:     return pal.shale
    case .Limestone: return pal.limestone
    case .Sandstone: return pal.sandstone
    case .Basalt:    return pal.basalt
    case .Gravel:    return pal.gravel
    }
    return pal.granite
}

resource_to_geo :: #force_inline proc "contextless" (k: Resource_Kind) -> geo.Mineral_Kind {
    switch k {
    case .Iron:   return .Iron_BIF
    case .Coal:   return .Coal_Bituminous
    case .Copper: return .Copper_Porph
    case .Gold:   return .Gold_Vein
    case .Sulfur: return .Sulfur_Volcanic
    }
    return .Iron_BIF
}