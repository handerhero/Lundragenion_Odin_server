package geo

import "base:runtime"
import "core:simd"

F32x8 :: simd.f32x8

// --- Константы мира и гидрологии ---
WORLD_SEGMENT_EDGE :: 4096
WORLD_EDGE         :: 16777216
WORLD_SIZE_M       :: 16_777_216.0
PX_TO_KM           :: 16.384

OCTA_HALF_EDGE     :: WORLD_EDGE / 2
SEGMENTS_PER_EDGE  :: WORLD_EDGE / WORLD_SEGMENT_EDGE // 4096
SEGMENT_COUNT      :: SEGMENTS_PER_EDGE * SEGMENTS_PER_EDGE

CLIMATE_POLE_EQUATOR_SPREAD :: 50.0
CLIMATE_LAPSE_RATE          :: 0.0085
MAX_MOUNTAIN_UPLIFT         :: 3600.0
MAX_OCEAN_DEPTH             :: 1800.0
RIVER_MIN_SEA_FETCH         :: 110

HYDRO_EDGE         :: 1024
RIVER_BUCKET_EDGE  :: 512
RIVER_BUCKET_COUNT :: RIVER_BUCKET_EDGE * RIVER_BUCKET_EDGE

// --- Старый формат (fallback) и реки ---
SEGMENTS_FILE_MAGIC   :: 0x504D4753 // "SGMP"
SEGMENTS_FILE_VERSION :: 3
RIVER_FILE_MAGIC      :: 0x31564952 // "RIV1"
RIVER_FILE_VERSION    :: 1

// --- Новый иерархический формат планеты (GEO1 + GEOS) ---
GEO_FILE_MAGIC     :: 0x314F4547 // "GEO1"
GEO_FILE_VERSION   :: 1
GEO_STATE_MAGIC    :: 0x534F4547 // "GEOS"
GEO_STATE_VERSION  :: 1
GEO_MAX_SECTIONS   :: 32

GEO_L1_EDGE  :: 2048
GEO_L1_HALF  :: GEO_L1_EDGE / 2
GEO_L1_COUNT :: GEO_L1_EDGE * GEO_L1_EDGE
GEO_L1_STEP  :: WORLD_EDGE / GEO_L1_EDGE

GEO_L2_EDGE  :: 1024
GEO_L2_HALF  :: GEO_L2_EDGE / 2
GEO_L2_COUNT :: GEO_L2_EDGE * GEO_L2_EDGE
GEO_L2_STEP  :: WORLD_EDGE / GEO_L2_EDGE

GEO_L3_EDGE  :: 512
GEO_L3_HALF  :: GEO_L3_EDGE / 2
GEO_L3_COUNT :: GEO_L3_EDGE * GEO_L3_EDGE
GEO_L3_STEP  :: WORLD_EDGE / GEO_L3_EDGE

GEO_L4_EDGE  :: 256
GEO_L4_HALF  :: GEO_L4_EDGE / 2
GEO_L4_COUNT :: GEO_L4_EDGE * GEO_L4_EDGE
GEO_L4_STEP  :: WORLD_EDGE / GEO_L4_EDGE

Q_ELEV     :: 16
Q_TECT     :: 4
Q_L2       :: 2
Q_L3       :: 2
Q_PROVINCE :: 4
Q_L4       :: 4

World_Layer_Kind :: enum u8 {
    Iron_Province  = 0,
    Coal_Basin     = 1,
    Copper_Belt    = 2,
    Gold_Belt      = 3,
    Sulfur_Vent    = 4,
    Uranium_Crater = 5,
    Oil_Trap       = 6,
    Mana_Ley       = 7,
    Geothermal     = 8,
    Toxic_Gas      = 9,
}
NUM_WORLD_PROVINCES :: len(World_Layer_Kind)

World_Feature_Kind :: enum u8 {
    Ore_Deposit = 0,
    Mine_Struct = 1,
    Settlement  = 2,
    Phenomenon  = 3,
}

World_Feature :: bit_field u64 {
    fkind:    World_Feature_Kind | 2,
    sub_id:   u16                | 10,
    wx_q:     u32                | 20,
    wz_q:     u32                | 20,
    wy_rel:   u16                | 7,
    radius_q: u8                 | 5,
}
#assert(size_of(World_Feature) == 8)

World_Feature_Attr :: bit_field u8 {
    intensity: u8 | 5,
    shape:     u8 | 3,
}
#assert(size_of(World_Feature_Attr) == 1)

Geo_Section_Desc :: struct #packed {
    raw_size:  u32,
    comp_size: u32,
}

Geo_File_Header :: struct #packed {
    magic:         u32,
    version:       u32,
    seed:          i32,
    water_world:   u16,
    avg_temp_x100: i16,
    feature_count: u32,
    item_count:    u32,
    section_count: u32,
    sections:      [GEO_MAX_SECTIONS]Geo_Section_Desc,
}

Geo_State_Header :: struct #packed {
    magic:             u32,
    version:           u32,
    seed:              i32,
    feature_count:     u32,
    uncompressed_size: u32,
    compressed_size:   u32,
}

World_Geo_Data :: struct {
    seed:           i32,
    // L1 (2048x2048)
    elev:           []i16,
    tectonic:       []u8,
    // L2 (1024x1024)
    roughness:      []u8,
    magmatism:      []u8,
    sediment:       []u8,
    metamorph:      []u8,
    crust_age:      []u8,
    // L3 (512x512)
    ocean_fetch:    []u8,
    soil_fertility: []u8,
    provinces:      [NUM_WORLD_PROVINCES][]u8,
    // L4 (256x256)
    temp_delta:     []i8,
    humidity:       []u8,
    karst:          []u8,
    // L5 (объекты и CSR 512x512)
    features:       [dynamic]World_Feature,
    feat_attrs:     [dynamic]World_Feature_Attr,
    feat_states:    [dynamic]u8,
    bucket_start:   []i32,
    bucket_count:   []u16,
    bucket_items:   [dynamic]i32,
}

// --- Общие пределы пула государств и генеративной географии ---
MAX_STATES           :: 96
SUB_NODES            :: 4
MAX_NODES            :: MAX_STATES * SUB_NODES
NEUTRAL_STATE_ID     :: u8(255)
DEFAULT_TARGET_CELLS :: 2048
INITIAL_STATES       :: 28
MAX_NEIGHBORS        :: 8
PLANET_RADIUS_KM     :: 4725.0

// --- Базовые перечисления и мета-профили государств (используются также в country и engine) ---
Biome :: enum {
    Coast,
    Desert,
    Forest,
    Plains,
    Mountain,
    Tundra,
}

Government_Type :: enum u8 {
    Absolute_Monarchy,
    Feudal_Monarchy,
    Noble_Oligarchy,
    Merchant_Republic,
    Theocracy,
    Magocracy,
    Military_Junta,
}
GOV_TYPE_COUNT :: 7

State_Meta :: struct {
    id:              int,
    code:            string,
    name:            string,
    px:              int,
    py:              int,
    biome:           Biome,
    pop_k:           f64,
    food_mult:       f64,
    metal_mult:      f64,
    drug_mult:       f64,
    archmages:       f64,
    aggression_bias: f64,
    trade_focus:     f64,
    init_gov:        Government_Type,
    monetization:    f64,
    tech_era:        f64,
    owns_strings:    bool,
}

STATES_META := [14]State_Meta{
    {0,  "S1",  "Пепельная Бухта (Start)",   162, 910, .Coast,    140.0, 1.15, 0.90, 1.25, 0, 0.25, 0.70, .Feudal_Monarchy,   0.55, 1.00, false},
    {1,  "S2",  "Имп. Солнечного Свода",     123, 364, .Desert,   360.0, 1.05, 1.40, 1.50, 1, 0.85, 0.50, .Absolute_Monarchy, 0.82, 1.08, false},
    {2,  "S3",  "Халифат Золотых Дюн",       510,  50, .Desert,   260.0, 0.98, 0.95, 1.20, 1, 0.55, 0.85, .Theocracy,         0.68, 1.05, false},
    {3,  "S4",  "Архонтат Искрящихся Врат",  900, 422, .Desert,   280.0, 1.00, 1.25, 1.10, 1, 0.78, 0.65, .Feudal_Monarchy,   0.65, 1.04, false},
    {4,  "S5",  "Конф. Зелёного Корня",      225, 264, .Forest,   220.0, 1.25, 0.75, 0.80, 0, 0.28, 0.75, .Feudal_Monarchy,   0.45, 0.96, false},
    {5,  "S6",  "Каганат Железных Порогов",  189, 188, .Plains,   210.0, 1.10, 1.35, 0.70, 0, 0.86, 0.45, .Noble_Oligarchy,   0.35, 0.92, false},
    {6,  "S7",  "Конклав Разлома",           372, 311, .Mountain, 180.0, 1.02, 1.20, 1.15, 2, 0.30, 0.60, .Magocracy,         0.65, 1.05, false},
    {7,  "S8",  "Цитадель Закатных Кузниц",  640, 680, .Mountain, 250.0, 1.00, 1.80, 0.80, 1, 0.48, 0.75, .Military_Junta,    0.68, 1.10, false},
    {8,  "S9",  "Талассократия Проливов",    745, 651, .Coast,    240.0, 1.05, 1.30, 1.00, 0, 0.25, 0.98, .Merchant_Republic, 0.90, 1.12, false},
    {9,  "S10", "Лига Изумрудной Дельты",    450, 745, .Plains,   310.0, 1.50, 1.10, 1.20, 1, 0.30, 0.90, .Merchant_Republic, 0.84, 1.10, false},
    {10, "S11", "Царство Стылых Морей",      530, 694, .Tundra,   170.0, 1.14, 0.85, 0.75, 0, 0.58, 0.65, .Feudal_Monarchy,   0.46, 0.95, false},
    {11, "S12", "Полярный Союз Крон-Льда",   566, 336, .Tundra,   140.0, 1.12, 1.15, 1.05, 1, 0.68, 0.50, .Feudal_Monarchy,   0.42, 0.94, false},
    {12, "S13", "Великая Орда Суходола",     887, 596, .Plains,   230.0, 1.05, 0.65, 0.90, 0, 0.94, 0.35, .Military_Junta,    0.22, 0.85, false},
    {13, "S14", "Янтарные Владения Пущ",     858, 431, .Forest,   190.0, 1.18, 0.85, 1.45, 0, 0.35, 0.65, .Feudal_Monarchy,   0.45, 0.96, false},
}

STATE_BASE_PALETTE := [14][3]u8{
    { 70,  95, 140}, {185,  40,  40}, {210, 160,  40}, {130,  55, 175},
    { 45, 140,  70}, {170,  90,  40}, {180,  60, 120}, {120,  45,  45},
    { 30, 165, 175}, { 80, 180,  90}, {135, 185, 220}, {200, 215, 230},
    {205, 130,  50}, {185, 120,  30},
}

// --- World I/O ---
Planet_Data :: struct {
    avg_temperature:           f32,
    planetary_rotation_period: u32,
    water_world:               u16,
}

DEFAULT_PLANET :: Planet_Data{
    avg_temperature           = 13.0,
    planetary_rotation_period = 216000,
    water_world               = max(u16) / 2,
}

Segment_Data :: struct #packed {
    elevation:         i16,
    roughness:         u8,
    tectonic_stress:   u8,
    temperature_delta: i8,
    humidity:          u8,
    ocean_fetch:       u8,
    karst_activity:    u8,
}
#assert(size_of(Segment_Data) == 8)

Segment_Map :: struct {
    data: []Segment_Data,
}

Segment_File_Header :: struct #packed {
    magic:             u32,
    version:           u32,
    seed:              i32,
    segments_per_edge: u32,
    struct_size:       u32,
    water_world:       u16,
    avg_temp_x100:     i16,
    uncompressed_size: u32,
    compressed_size:   u32,
}

River_Segment :: struct {
    x0, z0:   f64,
    x1, z1:   f64,
    wy0, wy1: f32,
    w0, w1:   f32,
    d0, d1:   f32,
    vs0, vs1: f32,
}

River_Network :: struct {
    world_edge:    i64,
    half_edge:     i64,
    cell_blocks:   f64,
    bucket_blocks: i64,
    segments:      [dynamic]River_Segment,
    bucket_start:  []i32,
    bucket_count:  []u16,
    bucket_items:  [dynamic]i32,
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

Elev_Decode_Proc :: proc(raw: i16) -> f32

World_Desc :: struct {
    planet:      Planet_Data,
    geo_data:    ^World_Geo_Data, // Новый формат planet_geo.bin (приоритетный)
    segments:    ^Segment_Map,    // Старый segments.bin (fallback)
    rivers:      ^River_Network,
    elev_decode: Elev_Decode_Proc,
    owns_memory: bool,
}

State_Geo_Sample :: struct {
    valid:             bool,
    mean_elev_m:       f64,
    mean_roughness:    f64,
    mean_tectonic:     f64,
    mean_humidity:     f64,
    mean_karst:        f64,
    mean_temp_delta_c: f64,
    max_ocean_fetch:   u8,
    has_sea_access:    bool,
    river_irrigation:  f64,
    // Новые геологические метрики
    mean_magmatism:    f64,
    mean_sediment:     f64,
    mean_metamorph:    f64,
    mean_crust_age:    f64,
    mean_soil_fert:    f64,
    mean_metal_rich:   f64,
    mean_fuel_rich:    f64,
    mean_mana_ley:     f64,
}

Terrain_Cell_Sample :: struct {
    elev_m:         f32,
    roughness:      f32,
    tectonic:       f32,
    humidity:       f32,
    karst:          f32,
    coastal:        bool,
    // Новые поля геологической опоры
    magmatism:      f32,
    sediment:       f32,
    metamorph:      f32,
    crust_age:      f32,
    soil_fertility: f32,
    iron:           f32,
    coal:           f32,
    copper:         f32,
    gold:           f32,
    oil:            f32,
    mana_ley:       f32,
}

// --- Уровень 1: Планетарная сетка AVX2 (512x512, 1-в-1 с L3!) ---
PG_EDGE  :: 512
PG_COUNT :: PG_EDGE * PG_EDGE

Planet_Grid :: struct {
    base_temp:      [PG_COUNT]f32,
    base_humid:     [PG_COUNT]f32,
    elev_m:         [PG_COUNT]f32,
    roughness:      [PG_COUNT]f32,
    tectonic:       [PG_COUNT]f32,
    karst:          [PG_COUNT]f32,
    river_irrig:    [PG_COUNT]f32,
    land_mask:      [PG_COUNT]f32,
    lat_deg:        [PG_COUNT]f32,
    state_id:       [PG_COUNT]u8,

    // Новые статические опоры из GEO1 (на 512x512)
    magmatism:      [PG_COUNT]f32,
    sediment:       [PG_COUNT]f32,
    metamorph:      [PG_COUNT]f32,
    crust_age:      [PG_COUNT]f32,
    base_soil_fert: [PG_COUNT]f32,
    base_mana_ley:  [PG_COUNT]f32,
    metal_rich:     [PG_COUNT]f32,

    temp_a, temp_b:     [PG_COUNT]f32,
    rain_a, rain_b:     [PG_COUNT]f32,
    fert_a, fert_b:     [PG_COUNT]f32,
    bandit_a, bandit_b: [PG_COUNT]f32,
    mana_a, mana_b:     [PG_COUNT]f32,
    front_is_a:         bool,
}

State_Grid_Accum :: struct {
    sum_temp:   [MAX_STATES]f64,
    sum_rain:   [MAX_STATES]f64,
    sum_fert:   [MAX_STATES]f64,
    sum_bandit: [MAX_STATES]f64,
    sum_mana:   [MAX_STATES]f64,
    count:      [MAX_STATES]int,
    _pad:       [8]u64,
}

// --- Уровень 2: Детальный регион игрока (128x128 + 2048 агентов) ---
PR_EDGE         :: 128
PR_COUNT        :: PR_EDGE * PR_EDGE
MAX_PLAYER_REGS :: 4
LOCAL_SETTL     :: 24
LOCAL_AGENTS    :: 2048

Settl_Kind :: enum u8 {
    Capital,
    Farmstead,
    Mine,
    Port,
    Watchtower,
    Bandit_Lair,
}

Local_Settlement :: struct {
    kind:        Settl_Kind,
    gx, gy:      int,
    pop:         f32,
    food_stock:  f32,
    metal_stock: f32,
    prosperity:  f32,
    garrison:    f32,
    unrest:      f32,
    crime:       f32,
    food_prod:   f32,
    metal_prod:  f32,
    has_river:   bool,
    feature_id:  i32, // -1 если процедурное, >= 0 ссылка на реальный L5 объект в World_Geo_Data!
}

Agent_Kind :: enum u8 {
    Caravan,
    Patrol,
    Bandit,
}

Region_Feedback :: struct {
    food_yield_mult:  f64,
    metal_yield_mult: f64,
    local_crime:      f64,
    local_unrest:     f64,
    caravan_trade:    f64,
    raids_today:      int,
    intercepts_today: int,
    active_caravans:  int,
    active_bandits:   int,
    mean_prosperity:  f64,
    mean_mana:        f64,
}

Player_Region :: struct {
    active:     bool,
    name:       string,
    host_state: int,
    center_px:  int,
    center_py:  int,
    seg_x0:     int,
    seg_z0:     int,

    rng_state:  runtime.Default_Random_State,
    rng:        runtime.Random_Generator,

    elev_m:     [PR_COUNT]f32,
    roughness:  [PR_COUNT]f32,
    tectonic:   [PR_COUNT]f32,
    karst:      [PR_COUNT]f32,
    river_w:    [PR_COUNT]f32,
    speed_fac:  [PR_COUNT]f32,

    // Новые геологические опоры региона
    magma:      [PR_COUNT]f32,
    sediment:   [PR_COUNT]f32,
    iron_rich:  [PR_COUNT]f32,
    gold_rich:  [PR_COUNT]f32,
    coal_rich:  [PR_COUNT]f32,
    mana_ley:   [PR_COUNT]f32,

    fert, fert_tmp:     [PR_COUNT]f32,
    bandit, bandit_tmp: [PR_COUNT]f32,
    prosp, prosp_tmp:   [PR_COUNT]f32,
    mana, mana_tmp:     [PR_COUNT]f32,
    patrol_cov:         [PR_COUNT]f32,

    settlements: [LOCAL_SETTL]Local_Settlement,

    ax, ay, atx, aty:    [LOCAL_AGENTS]f32,
    aspeed, acargo, ahp: [LOCAL_AGENTS]f32,
    akind:               [LOCAL_AGENTS]Agent_Kind,
    ahome:               [LOCAL_AGENTS]i16,
    adest:               [LOCAL_AGENTS]i16,
    acargo_g:            [LOCAL_AGENTS]u8,
    aalive:              [LOCAL_AGENTS]u8,

    feedback: Region_Feedback,
}

// --- Уровень 3: Генеративная политическая география (~2048+ ячеек) ---
Province_Flag :: enum u8 {
    Capital,
    Coastal,
    Mountain_Pass,
    Fortified,
    Encircled,
}

Province_Node :: struct {
    id:             u32,
    state_id:       u8,
    owner:          u8,
    occupier:       i16,
    culture_id:     u8,

    lat_rad:        f32,
    lon_rad:        f32,
    sx, sy, sz:     f32,

    map_x:          u16,
    map_y:          u16,

    neighbors:      [MAX_NEIGHBORS]u32,
    border_km:      [MAX_NEIGHBORS]f32,
    num_neighbors:  u8,

    elev_m:         f32,
    roughness:      f32,
    tectonic:       f32,
    humidity:       f32,
    karst:          f32,

    // Новая геология на ячейке провинции
    magmatism:      f32,
    sediment:       f32,
    metamorph:      f32,
    crust_age:      f32,
    soil_fertility: f32,
    metal_index:    f32, // руды (железо + медь + золото)
    fuel_index:     f32, // уголь + нефть + геотермия
    mana_index:     f32, // лейлинии + магматизм

    area_km2:       f32,
    land_cap:       f32,
    population:     f32,
    tax_capacity:   f32,

    control:        f32,
    garrison:       f32,
    fort_level:     f32,
    devastation:    f32,
    supply_ratio:   f32,
    separatism:     f32,

    flags:          bit_set[Province_Flag; u8],
}

War_Loot_Event :: struct {
    from_s:      int,
    to_s:        int,
    nominal_cap: f64,
    prov_id:     u32,
    is_capital:  bool,
}

Conquest_Pair :: struct {
    victim:    int,
    conqueror: int,
}

Separatist_Plan :: struct {
    ok:          bool,
    parent:      int,
    seed_cell:   int,
    pop_share:   f64,
    rebel_cells: [dynamic]int,
}

State_Geo_Totals :: struct {
    population:      [MAX_STATES]f64,
    land_cap:        [MAX_STATES]f64,
    owned_count:     [MAX_STATES]int,
    has_coast:       [MAX_STATES]bool,
    metal_potential: [MAX_STATES]f64,
    fuel_potential:  [MAX_STATES]f64,
    mana_potential:  [MAX_STATES]f64,
}

Border_Intel :: struct {
    has_land:            [MAX_STATES][MAX_STATES]bool,
    irredentist_cells:   [MAX_STATES][MAX_STATES]u16,
    border_wealth_ratio: [MAX_STATES][MAX_STATES]f32,
    border_mana:         [MAX_STATES][MAX_STATES]f32,
    border_land_ratio:   [MAX_STATES][MAX_STATES]f32,
}

Geo_Map :: struct {
    provinces:   [dynamic]Province_Node,
    loot_events: [dynamic]War_Loot_Event,
    conquests:   [dynamic]Conquest_Pair,
    sep_plan:    Separatist_Plan,
    border:      Border_Intel,
}

BMP_Header :: struct #packed {
    magic:            [2]u8,
    file_size:        u32,
    reserved:         u32,
    data_offset:      u32,
    header_size:      u32,
    width:            i32,
    height:           i32,
    planes:           u16,
    bpp:              u16,
    compression:      u32,
    image_size:       u32,
    x_ppm:            i32,
    y_ppm:            i32,
    colors_used:      u32,
    colors_important: u32,
}
#assert(size_of(BMP_Header) == 54)