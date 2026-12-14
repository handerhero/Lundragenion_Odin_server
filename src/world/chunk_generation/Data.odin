package chunk_generation

import "core:math"
import ct "../../contracts"
import geo "../planet/geoologial"

HALF_CHUNKS :: (geo.CUBE_FACE_EDGE / ct.CHUNK_EDGE) / 2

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
#assert(ct.CHUNK_EDGE == CASCADE_TILE)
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

CAVE_GRID_EDGE      :: (ct.CHUNK_EDGE / ct.TILE_EDGE) + 1
CAVE_FREQUENCY      :: f32(0.025)
CAVE_BASE_THRESHOLD :: f32(0.58)

OVERHANG_FREQUENCY  :: f32(0.042)
OVERHANG_MAX_AMP    :: f32(16.0)

POND_CELL_SIZE      :: i64(128)
POND_CHANCE         :: f32(0.28)

BLOCK_AIR   : ct.Block : 0
BLOCK_STONE : ct.Block : 1
BLOCK_DIRT  : ct.Block : 2
BLOCK_GRASS : ct.Block : 3

Gen_Block_Palette :: struct {
    air, stone, dirt, grass, sand, snow, water: ct.Block,
    ice, log, leaves, tall_grass:               ct.Block,
    granite, limestone, sandstone, shale, basalt, gravel: ct.Block,
    iron_ore, coal_ore, copper_ore, gold_ore, sulfur_ore: ct.Block,
}

Rock_Strata_Palette :: struct {
    granite:   ct.Block,
    limestone: ct.Block,
    sandstone: ct.Block,
    shale:     ct.Block,
    basalt:    ct.Block,
    gravel:    ct.Block,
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
    block: ct.Block,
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
    leaf_block: ct.Block,
}

Chunk_Column_Scratch :: struct {
    surf:        [ct.CHUNK_EDGE * ct.CHUNK_EDGE]i64,
    water_y:     [ct.CHUNK_EDGE * ct.CHUNK_EDGE]i64,
    slope:       [ct.CHUNK_EDGE * ct.CHUNK_EDGE]f32,
    overhang:    [ct.CHUNK_EDGE * ct.CHUNK_EDGE]f32,
    temp_c:      [ct.CHUNK_EDGE * ct.CHUNK_EDGE]f32,
    top:         [ct.CHUNK_EDGE * ct.CHUNK_EDGE]ct.Block,
    filler:      [ct.CHUNK_EDGE * ct.CHUNK_EDGE]ct.Block,
    karst:       [ct.CHUNK_EDGE * ct.CHUNK_EDGE]f32,
    geo_cols:    [ct.CHUNK_EDGE * ct.CHUNK_EDGE]geo.Geo_Sample,
    max_karst:   f32,
    max_tect:    f32,
    max_overh:   f32,
    max_water_y: i64,
}

World_Gen_Params :: struct {
    seed:        i32,
    frequency:   f32,
    base_height: f32,
    height_amp:  f32,
    planet:      geo.Geo_Planet_Params,
    cascade:     ^Height_Cascade,
    sea_level:   i32,
    blocks:      Gen_Block_Palette,
}
