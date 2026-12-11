package geologial

import "core:c"
import "core:math"

// =============================================================================
// DATA: Константы, перечисления, битовые поля, структуры, таблицы правил и
//       чистые математические примитивы 6-гранной равноугловой кубосферы
//       с 4D-склейкой угловых сингулярностей (без аллокаций и IO).
// =============================================================================

// --- Масштаб планеты (кубосфера 6 x 8,388,608^2) и иерархические разрешения ---

CUBE_FACE_COUNT :: 6
CUBE_FACE_EDGE  :: 8388608 // 2^23 блоков на ребро грани (площадь 6 * 2^46 ≈ 4.22e14, R_eq ≈ 5.80e6 м)
CUBE_FACE_HALF  :: CUBE_FACE_EDGE / 2

WORLD_EDGE         :: CUBE_FACE_EDGE
OCTA_HALF_EDGE     :: CUBE_FACE_HALF
WORLD_SEGMENT_EDGE :: 4096
SEGMENTS_PER_EDGE  :: CUBE_FACE_EDGE / WORLD_SEGMENT_EDGE // 2048 на ребро грани
HALF_SEGMENTS      :: SEGMENTS_PER_EDGE / 2               // 1024

L1_EDGE       :: 1024 // 8192 блока/ячейка (высота с шагом 1м + тектоника)
L1_HALF       :: L1_EDGE / 2
L1_FACE_COUNT :: L1_EDGE * L1_EDGE
L1_COUNT      :: CUBE_FACE_COUNT * L1_FACE_COUNT // 6,291,456 ячеек
L1_STEP       :: CUBE_FACE_EDGE / L1_EDGE        // 8192

L2_EDGE       :: 512  // 16384 блока/ячейка (фундаментальная геология и гидросетка)
L2_HALF       :: L2_EDGE / 2
L2_FACE_COUNT :: L2_EDGE * L2_EDGE
L2_COUNT      :: CUBE_FACE_COUNT * L2_FACE_COUNT // 1,572,864 ячеек
L2_STEP       :: CUBE_FACE_EDGE / L2_EDGE        // 16384

L3_EDGE       :: 256  // 32768 блока/ячейка (океаничность, плодородие, 6 проторесурсов, бакеты L5)
L3_HALF       :: L3_EDGE / 2
L3_FACE_COUNT :: L3_EDGE * L3_EDGE
L3_COUNT      :: CUBE_FACE_COUNT * L3_FACE_COUNT // 393,216 ячеек
L3_STEP       :: CUBE_FACE_EDGE / L3_EDGE        // 32768

L4_EDGE       :: 128  // 65536 блока/ячейка (климат и карст)
L4_HALF       :: L4_EDGE / 2
L4_FACE_COUNT :: L4_EDGE * L4_EDGE
L4_COUNT      :: CUBE_FACE_COUNT * L4_FACE_COUNT // 98,304 ячеек
L4_STEP       :: CUBE_FACE_EDGE / L4_EDGE        // 65536

// --- 4D-пространство для склейки угловых сингулярностей (W-листы Римана) ---

W_CORNER_SHEETS      :: 4  // 4 листа 90°-голономии вокруг каждого угла куба
W_CORNER_SHEETS_MASK :: W_CORNER_SHEETS - 1
W_FACE_STRIDE_CHUNKS :: 16 // шаг граней по оси cw (кратен REGION_EDGE=4; 0..3 листы углов, 4..15 4D-запас)

// --- Квантование для <= 0.5% RMSE ---

Q_ELEV :: 16 // 1м шаг на равнинах/берегах
Q_TECT :: 4  // 6 бит
Q_L2   :: 2  // 7 бит
Q_L3   :: 2  // 7 бит
Q_L4   :: 4  // 6 бит

// --- Тектоника, диффузия, климат и геология ---

TECTONIC_PLATE_COUNT       :: 28
TECTONIC_SPACED_CONTINENTS :: 9
TECTONIC_EXTRA_CONTINENTS  :: 3

MAX_MOUNTAIN_UPLIFT :: 3600.0
MAX_OCEAN_DEPTH     :: 1800.0

DIFFUSION_L1_STEPS     :: 6
DIFFUSION_FLOW_PASSES  :: 5
DIFFUSION_CELL_METERS  :: f32(L1_STEP) // 8192 м на ячейку L1
DIFFUSION_TALUS_MAX_DH :: f32(620.0)   // критический перепад высоты на ячейку L1 до осыпи

FN2_SIMPLEX_SCALE :: f32(100.0)

ABSOLUTE_COLD               : f32 : -272.15
CLIMATE_POLE_EQUATOR_SPREAD :: 50.0
CLIMATE_POLARITY_MEAN       :: 1.0 / 3.0 // точное сферическое среднее от sin^2(lat) = v.z^2
CLIMATE_LAPSE_RATE          :: 0.0085
BLOCK_SIZE_METERS           :: 1.0

// --- Формат файлов на диске ---

GEO_FILE_MAGIC    :: 0x314F4547 // "GEO1"
GEO_FILE_VERSION  :: 4          // v4: 6-гранная кубосфера + 2D MED на грань + ByteSplit + L5 Face-Morton
GEO_STATE_MAGIC   :: 0x534F4547 // "GEOS"
GEO_STATE_VERSION :: 1
GEO_MAX_SECTIONS  :: 32

// --- Грани кубосферы и таблицы переходов ---

Cube_Face :: enum u8 {
    Pos_Z = 0, // Северный полюс (+Z)
    Neg_Z = 1, // Южный полюс    (-Z)
    Pos_X = 2, // 0° меридиан    (+X)
    Neg_X = 3, // 180° меридиан  (-X)
    Pos_Y = 4, // +90° в.д.      (+Y)
    Neg_Y = 5, // -90° в.д.      (-Y)
}

// Направления на грани: 0: +X (Right), 1: +Z (Up/North), 2: -X (Left), 3: -Z (Down/South)
Cube_Edge_Trans :: struct {
    next_face: Cube_Face,
    rot90:     u8, // число поворотов на 90° против ЧС при переходе на соседнюю грань (0..3)
}

Cube_Basis :: struct {
    u, v, n: [3]f64,
}

// Все 6 базисов строго правые: cross(u, v) == n
CUBE_FACE_BASIS := [Cube_Face]Cube_Basis{
    .Pos_Z = { u = { 1, 0, 0}, v = { 0, 1, 0}, n = { 0, 0, 1} },
    .Neg_Z = { u = { 1, 0, 0}, v = { 0,-1, 0}, n = { 0, 0,-1} },
    .Pos_X = { u = { 0, 1, 0}, v = { 0, 0, 1}, n = { 1, 0, 0} },
    .Neg_X = { u = { 0,-1, 0}, v = { 0, 0, 1}, n = {-1, 0, 0} },
    .Pos_Y = { u = {-1, 0, 0}, v = { 0, 0, 1}, n = { 0, 1, 0} },
    .Neg_Y = { u = { 1, 0, 0}, v = { 0, 0, 1}, n = { 0,-1, 0} },
}

// Таблица склейки 24 направленных рёбер куба: [face][dir] -> (next_face, rot90)
// Экваториальный пояс (Neg_Y -> Pos_X -> Pos_Y -> Neg_X) сшивается с rot90 == 0
CUBE_EDGE_TABLE := [Cube_Face][4]Cube_Edge_Trans{
    .Pos_Z = { {.Pos_X, 3}, {.Pos_Y, 2}, {.Neg_X, 1}, {.Neg_Y, 0} },
    .Neg_Z = { {.Pos_X, 1}, {.Neg_Y, 0}, {.Neg_X, 3}, {.Pos_Y, 2} },
    .Pos_X = { {.Pos_Y, 0}, {.Pos_Z, 1}, {.Neg_Y, 0}, {.Neg_Z, 3} },
    .Neg_X = { {.Neg_Y, 0}, {.Pos_Z, 3}, {.Pos_Y, 0}, {.Neg_Z, 1} },
    .Pos_Y = { {.Neg_X, 0}, {.Pos_Z, 2}, {.Pos_X, 0}, {.Neg_Z, 2} },
    .Neg_Y = { {.Pos_X, 0}, {.Pos_Z, 0}, {.Neg_X, 0}, {.Neg_Z, 0} },
}

// --- Типы пород, объектов L5, факторов и 48 ископаемых ---

Ore_Packed :: bit_field u32 {
    u_hyd:  u8 | 5, // 0..31 (независимая стохастика гидротерм, база magma*0.60 в L2)
    redox:  u8 | 6, // 0..63 (Eh)
    ph_alk: u8 | 6, // 0..63 (pH)
    silica: u8 | 6, // 0..63 (SiO2)
    u_sal:  u8 | 3, // 0..7  (стохастика солёности)
    plume:  u8 | 6, // 0..63 (мантийные плюмы)
}
#assert(size_of(Ore_Packed) == 4)

Rock_Kind :: enum u8 {
    Granite,
    Shale,
    Limestone,
    Sandstone,
    Basalt,
    Gravel,
}

Geo_Feature_Kind :: enum u8 {
    Ore_Deposit = 0, // крупная рудная линза/жила
    Mine_Struct = 1, // рудник / шахтный комплекс
    Settlement  = 2, // поселение / форт / руины
    Phenomenon  = 3, // аномалия (кристалл маны, ядро эфира)
}

// 64-битный дескриптор объекта (геометрия) — 6 граней x 8.38M блоков с точностью 16 блоков
Geo_Feature :: bit_field u64 {
    fkind:    Geo_Feature_Kind | 2,
    sub_id:   u16              | 10, // Mineral_Kind или ID шаблона структуры
    face:     Cube_Face        | 3,  // 0..5 грань кубосферы
    wx_q:     u32              | 19, // координата X / 16 блоков (0..524287 = 8,388,608)
    wz_q:     u32              | 19, // координата Z / 16 блоков
    wy_rel:   u16              | 6,  // смещение от поверхности ((wy_rel - 48) * 8: -384..+120м)
    radius_q: u8               | 5,  // радиус * 16 блоков (16..512 блоков)
}
#assert(size_of(Geo_Feature) == 8)

Geo_Feature_Attr :: bit_field u8 {
    intensity: u8 | 5, // базовая концентрация или масштаб (0..31)
    shape:     u8 | 3, // 0=эллипсоид, 1=жила, 2=трубка, 3=кольцо
}
#assert(size_of(Geo_Feature_Attr) == 1)

// 19 входных факторов в диапазоне [0.0 .. 1.0]
Factor_Kind :: enum u8 {
    Elev,        // нормализованная высота: 0.42 = уровень моря, 0.0 = -1800м, 1.0 = +3600м
    Ocean_Fetch, // удалённость вглубь океана (0 на суше, 1 в глубоком океане)
    Coast_Prox,  // близость к береговой линии / шельфу
    Tectonic,    // тектонический стресс границ плит
    Rough,       // шероховатость рельефа
    Magma,       // магматическая активность
    Sediment,    // мощность осадочного чехла
    Metamorph,   // степень метаморфизма
    Crust_Age,   // возраст коры
    Humid,       // влажность
    Temp,        // нормализованная температура
    Karst,       // карстовость / карбонатность пород
    Soil_Fert,   // плодородие / биогенность

    Hydro,       // гидротермальная активность
    Redox_Eh,    // окислительно-восстановительный потенциал
    Ph_Alk,      // кислотность/щёлочность среды
    Silica,      // кремнекислотность магмы
    Salinity,    // солёность / эвапоритовый индекс
    Plume,       // глубинные мантийные плюмы
}
NUM_FACTORS :: len(Factor_Kind)

Mineral_Tier :: enum u8 {
    Primitive,
    Industrial,
    Petro_Chem,
    Nuclear_Tech,
    Space_Age,
    Exotic,
}

Mineral_Kind :: enum u8 {
// Tier 1: Примитив и бронза (8)
    Flint_Chert = 0,
    Native_Copper,
    Bog_Iron,
    Tin_Cassiterite,
    Lead_Galena,
    Gold_Placer,
    Clay_Kaolin,
    Rock_Salt,

    // Tier 2: Индустриальная эра (12)
    Iron_BIF,
    Iron_Skarn,
    Coal_Bituminous,
    Peat_Lignite,
    Copper_Porph,
    Zinc_Sphalerite,
    Sulfur_Volcanic,
    Gypsum_Evap,
    Limestone_Flux,
    Marble_Stone,
    Silver_Sulfosalt,
    Graphite_Meta,

    // Tier 3: Эпоха нефти, химии и авиации (10)
    Oil_Shelf,
    Natural_Gas,
    Bauxite_Al,
    Nickel_Sulfide,
    Chromite_Cr,
    Manganese_Nod,
    Potash_Sylvite,
    Phosphate_Marine,
    Mercury_Cinnabar,
    Quartz_Crystal,

    // Tier 4: Ядерная и электронная эра (10)
    Uranium_Roll,
    Thorium_Monazite,
    Lithium_Salar,
    Lithium_Pegmatite,
    Cobalt_Crust,
    Tungsten_Wolfram,
    Molybdenum,
    Rare_Earths,
    Gold_Vein,
    Diamond_Kimberlite,

    // Tier 5: Космическая эра и термояд (6)
    Titanium_Rutile,
    Beryllium_Emerald,
    Platinum_PGM,
    Tantalum_Niobium,
    Boron_Borax,
    Helium3_Clathrate,

    // Tier 6: Экзотика (2)
    Mana_Crystal,
    Aether_Core,
}
NUM_MINERALS :: len(Mineral_Kind)

Phase_Constraint :: struct {
    factor:  Factor_Kind,
    center:  f32,
    inv_2s2: f32,
}

MAX_RULE_CONSTRAINTS :: 5

Mineral_Rule :: struct {
    name:        string,
    tier:        Mineral_Tier,
    depth_min:   i16,
    depth_max:   i16,
    count:       u8,
    constraints: [MAX_RULE_CONSTRAINTS]Phase_Constraint,
    gain:        f32,
}

Geo_Planet_Params :: struct {
    avg_temperature: f32,
    water_world:     u16,
}

FN2_GenPositionArray3D_Proc :: #type proc "c" (
node: rawptr, noiseOut: [^]f32, count: c.int,
xPos, yPos, zPos: [^]f32,
xOffset, yOffset, zOffset: f32,
seed: c.int, outMinMax: [^]f32,
)

Geo_Noise_API :: struct {
    node:       rawptr,
    gen_pos_3d: FN2_GenPositionArray3D_Proc,
}

Tectonic_Plate :: struct {
    center:    [3]f32,
    omega:     [3]f32,
    base_elev: f32,
    weight:    f32,
    is_cont:   bool,
}

Cube_Wrap :: struct {
    face:    Cube_Face,
    x, z:    i64,
    w_sheet: i32,
    rot90:   u8,
    ok:      bool,
}
Octa_Wrap :: Cube_Wrap // алиас совместимости

Vec3d :: [3]f64

Geo_Sample :: struct {
    elev:           f32,
    tectonic:       f32,
    roughness:      f32,
    magmatism:      f32,
    sediment:       f32,
    metamorph:      f32,
    crust_age:      f32,
    ocean_fetch:    f32,
    soil_fertility: f32,
    temp_delta_c:   f32,
    humidity:       f32,
    karst:          f32,
    ore_hydro:      f32,
    ore_redox:      f32,
    ore_ph_alk:     f32,
    ore_silica:     f32,
    ore_salinity:   f32,
    ore_plume:      f32,
}

Geo_Report :: struct {
    kind:      Mineral_Kind,
    avg_conc:  f32,
    peak_conc: f32,
    prob_hit:  f32,
    depth_min: i32,
    depth_max: i32,
}

Geo_Hydro_Cell :: struct {
    elev:   f32,
    humid:  f32,
    is_sea: bool,
}

// --- Таблица фазовых преобразований 48 ископаемых ---

@(private = "file") W10 :: f32(1.0 / (2.0 * 0.10 * 0.10))
@(private = "file") W12 :: f32(1.0 / (2.0 * 0.12 * 0.12))
@(private = "file") W14 :: f32(1.0 / (2.0 * 0.14 * 0.14))
@(private = "file") W16 :: f32(1.0 / (2.0 * 0.16 * 0.16))
@(private = "file") W18 :: f32(1.0 / (2.0 * 0.18 * 0.18))
@(private = "file") W20 :: f32(1.0 / (2.0 * 0.20 * 0.20))
@(private = "file") W22 :: f32(1.0 / (2.0 * 0.22 * 0.22))
@(private = "file") W25 :: f32(1.0 / (2.0 * 0.25 * 0.25))

MINERAL_TABLE := [Mineral_Kind]Mineral_Rule{
// === Tier 1: Примитив и бронза ===
    .Flint_Chert = {
        name = "Flint/Chert", tier = .Primitive, depth_min = 0, depth_max = 30, count = 4, gain = 1.15,
        constraints = { {.Sediment, 0.72, W22}, {.Karst, 0.65, W25}, {.Ph_Alk, 0.60, W25}, {.Elev, 0.50, W22}, {} },
    },
    .Native_Copper = {
        name = "Native Copper", tier = .Primitive, depth_min = 2, depth_max = 40, count = 4, gain = 1.25,
        constraints = { {.Magma, 0.68, W22}, {.Hydro, 0.70, W22}, {.Redox_Eh, 0.60, W25}, {.Elev, 0.54, W20}, {} },
    },
    .Bog_Iron = {
        name = "Bog Iron", tier = .Primitive, depth_min = 0, depth_max = 14, count = 4, gain = 1.20,
        constraints = { {.Humid, 0.86, W18}, {.Soil_Fert, 0.75, W22}, {.Elev, 0.46, W14}, {.Redox_Eh, 0.35, W22}, {} },
    },
    .Tin_Cassiterite = {
        name = "Tin (Cassiterite)", tier = .Primitive, depth_min = 8, depth_max = 80, count = 5, gain = 1.40,
        constraints = { {.Silica, 0.90, W16}, {.Metamorph, 0.75, W20}, {.Crust_Age, 0.65, W22}, {.Redox_Eh, 0.22, W20}, {.Elev, 0.65, W22} },
    },
    .Lead_Galena = {
        name = "Lead (Galena)", tier = .Primitive, depth_min = 10, depth_max = 85, count = 4, gain = 1.20,
        constraints = { {.Karst, 0.80, W20}, {.Ph_Alk, 0.76, W20}, {.Hydro, 0.58, W22}, {.Sediment, 0.70, W22}, {} },
    },
    .Gold_Placer = {
        name = "Placer Gold", tier = .Primitive, depth_min = 0, depth_max = 12, count = 5, gain = 1.15,
        constraints = { {.Soil_Fert, 0.60, W22}, {.Sediment, 0.75, W20}, {.Elev, 0.46, W12}, {.Rough, 0.25, W20}, {.Crust_Age, 0.70, W25} },
    },
    .Clay_Kaolin = {
        name = "Kaolin Clay", tier = .Primitive, depth_min = 0, depth_max = 18, count = 4, gain = 1.20,
        constraints = { {.Humid, 0.82, W20}, {.Silica, 0.82, W20}, {.Sediment, 0.65, W22}, {.Temp, 0.68, W25}, {} },
    },
    .Rock_Salt = {
        name = "Rock Salt", tier = .Primitive, depth_min = 4, depth_max = 75, count = 5, gain = 1.45,
        constraints = { {.Salinity, 0.88, W18}, {.Sediment, 0.80, W18}, {.Elev, 0.44, W14}, {.Magma, 0.05, W16}, {.Humid, 0.15, W18} },
    },

    // === Tier 2: Индустриальная эра ===
    .Iron_BIF = {
        name = "Banded Iron (BIF)", tier = .Industrial, depth_min = 15, depth_max = 120, count = 5, gain = 1.20,
        constraints = { {.Crust_Age, 0.88, W18}, {.Sediment, 0.55, W20}, {.Redox_Eh, 0.45, W18}, {.Magma, 0.10, W20}, {.Elev, 0.50, W20} },
    },
    .Iron_Skarn = {
        name = "Magnetite Skarn", tier = .Industrial, depth_min = 20, depth_max = 130, count = 4, gain = 1.35,
        constraints = { {.Magma, 0.75, W20}, {.Karst, 0.75, W22}, {.Ph_Alk, 0.75, W20}, {.Hydro, 0.70, W22}, {} },
    },
    .Coal_Bituminous = {
        name = "Bituminous Coal", tier = .Industrial, depth_min = 10, depth_max = 70, count = 5, gain = 1.30,
        constraints = { {.Sediment, 0.85, W18}, {.Soil_Fert, 0.82, W20}, {.Humid, 0.82, W18}, {.Redox_Eh, 0.15, W18}, {.Elev, 0.48, W12} },
    },
    .Peat_Lignite = {
        name = "Peat/Lignite", tier = .Industrial, depth_min = 0, depth_max = 18, count = 5, gain = 1.30,
        constraints = { {.Humid, 0.90, W16}, {.Temp, 0.28, W18}, {.Soil_Fert, 0.65, W22}, {.Elev, 0.45, W12}, {.Redox_Eh, 0.15, W18} },
    },
    .Copper_Porph = {
        name = "Porphyry Copper", tier = .Industrial, depth_min = 15, depth_max = 110, count = 4, gain = 1.35,
        constraints = { {.Magma, 0.80, W20}, {.Hydro, 0.78, W20}, {.Silica, 0.55, W20}, {.Tectonic, 0.80, W22}, {} },
    },
    .Zinc_Sphalerite = {
        name = "Zinc (Sphalerite)", tier = .Industrial, depth_min = 18, depth_max = 100, count = 5, gain = 1.25,
        constraints = { {.Karst, 0.82, W20}, {.Hydro, 0.62, W22}, {.Ph_Alk, 0.70, W20}, {.Tectonic, 0.45, W22}, {.Temp, 0.45, W25} },
    },
    .Sulfur_Volcanic = {
        name = "Native Sulfur", tier = .Industrial, depth_min = 5, depth_max = 95, count = 4, gain = 1.50,
        constraints = { {.Magma, 0.88, W18}, {.Ph_Alk, 0.12, W18}, {.Hydro, 0.78, W20}, {.Sediment, 0.10, W18}, {} },
    },
    .Gypsum_Evap = {
        name = "Gypsum", tier = .Industrial, depth_min = 2, depth_max = 50, count = 4, gain = 1.25,
        constraints = { {.Salinity, 0.70, W20}, {.Karst, 0.65, W22}, {.Sediment, 0.75, W20}, {.Humid, 0.25, W20}, {} },
    },
    .Limestone_Flux = {
        name = "Flux Limestone", tier = .Industrial, depth_min = 2, depth_max = 60, count = 4, gain = 1.20,
        constraints = { {.Karst, 0.85, W18}, {.Ph_Alk, 0.82, W18}, {.Sediment, 0.78, W20}, {.Magma, 0.08, W18}, {} },
    },
    .Marble_Stone = {
        name = "Marble", tier = .Industrial, depth_min = 12, depth_max = 90, count = 4, gain = 1.45,
        constraints = { {.Karst, 0.78, W20}, {.Metamorph, 0.78, W18}, {.Ph_Alk, 0.82, W18}, {.Sediment, 0.60, W22}, {} },
    },
    .Silver_Sulfosalt = {
        name = "Silver Ore", tier = .Industrial, depth_min = 25, depth_max = 140, count = 5, gain = 1.30,
        constraints = { {.Hydro, 0.72, W20}, {.Ph_Alk, 0.75, W20}, {.Karst, 0.68, W22}, {.Magma, 0.60, W22}, {.Temp, 0.40, W25} },
    },
    .Graphite_Meta = {
        name = "Graphite", tier = .Industrial, depth_min = 40, depth_max = 160, count = 4, gain = 1.75,
        constraints = { {.Metamorph, 0.88, W16}, {.Sediment, 0.65, W20}, {.Redox_Eh, 0.15, W18}, {.Crust_Age, 0.75, W20}, {} },
    },

    // === Tier 3: Нефть, химия и авиация ===
    .Oil_Shelf = {
        name = "Crude Oil", tier = .Petro_Chem, depth_min = 35, depth_max = 150, count = 5, gain = 1.45,
        constraints = { {.Sediment, 0.90, W16}, {.Coast_Prox, 0.75, W25}, {.Elev, 0.35, W14}, {.Redox_Eh, 0.10, W16}, {.Metamorph, 0.10, W18} },
    },
    .Natural_Gas = {
        name = "Natural Gas", tier = .Petro_Chem, depth_min = 60, depth_max = 210, count = 5, gain = 1.40,
        constraints = { {.Sediment, 0.88, W18}, {.Redox_Eh, 0.08, W16}, {.Crust_Age, 0.55, W22}, {.Elev, 0.42, W18}, {.Metamorph, 0.30, W22} },
    },
    .Bauxite_Al = {
        name = "Bauxite (Aluminum)", tier = .Petro_Chem, depth_min = 0, depth_max = 22, count = 5, gain = 1.65,
        constraints = { {.Temp, 0.88, W16}, {.Humid, 0.88, W16}, {.Redox_Eh, 0.85, W18}, {.Silica, 0.82, W18}, {.Rough, 0.18, W18} },
    },
    .Nickel_Sulfide = {
        name = "Nickel Sulfide", tier = .Petro_Chem, depth_min = 30, depth_max = 170, count = 4, gain = 1.45,
        constraints = { {.Silica, 0.10, W18}, {.Plume, 0.82, W20}, {.Magma, 0.75, W22}, {.Crust_Age, 0.70, W22}, {} },
    },
    .Chromite_Cr = {
        name = "Chromite", tier = .Petro_Chem, depth_min = 35, depth_max = 180, count = 4, gain = 1.50,
        constraints = { {.Silica, 0.08, W16}, {.Crust_Age, 0.85, W18}, {.Rough, 0.65, W22}, {.Plume, 0.65, W22}, {} },
    },
    .Manganese_Nod = {
        name = "Manganese", tier = .Petro_Chem, depth_min = 5, depth_max = 60, count = 4, gain = 1.35,
        constraints = { {.Ocean_Fetch, 0.65, W22}, {.Elev, 0.32, W16}, {.Redox_Eh, 0.72, W20}, {.Sediment, 0.55, W22}, {} },
    },
    .Potash_Sylvite = {
        name = "Potash (Sylvite)", tier = .Petro_Chem, depth_min = 15, depth_max = 95, count = 4, gain = 1.40,
        constraints = { {.Salinity, 0.85, W18}, {.Coast_Prox, 0.70, W25}, {.Temp, 0.80, W20}, {.Ph_Alk, 0.75, W20}, {} },
    },
    .Phosphate_Marine = {
        name = "Phosphorite", tier = .Petro_Chem, depth_min = 6, depth_max = 65, count = 4, gain = 1.35,
        constraints = { {.Ocean_Fetch, 0.55, W22}, {.Elev, 0.35, W14}, {.Temp, 0.30, W20}, {.Redox_Eh, 0.28, W20}, {} },
    },
    .Mercury_Cinnabar = {
        name = "Cinnabar (Mercury)", tier = .Petro_Chem, depth_min = 12, depth_max = 80, count = 4, gain = 1.35,
        constraints = { {.Hydro, 0.68, W20}, {.Ph_Alk, 0.22, W20}, {.Sediment, 0.55, W22}, {.Temp, 0.55, W25}, {} },
    },
    .Quartz_Crystal = {
        name = "Pure Quartz", tier = .Petro_Chem, depth_min = 15, depth_max = 120, count = 4, gain = 1.25,
        constraints = { {.Silica, 0.85, W18}, {.Hydro, 0.65, W22}, {.Karst, 0.60, W22}, {.Crust_Age, 0.55, W25}, {} },
    },

    // === Tier 4: Ядерная и электронная эра ===
    .Uranium_Roll = {
        name = "Uraninite", tier = .Nuclear_Tech, depth_min = 45, depth_max = 185, count = 4, gain = 1.40,
        constraints = { {.Silica, 0.82, W18}, {.Crust_Age, 0.75, W20}, {.Redox_Eh, 0.50, W14}, {.Sediment, 0.55, W20}, {} },
    },
    .Thorium_Monazite = {
        name = "Thorium (Monazite)", tier = .Nuclear_Tech, depth_min = 25, depth_max = 150, count = 4, gain = 1.45,
        constraints = { {.Crust_Age, 0.90, W16}, {.Silica, 0.85, W18}, {.Plume, 0.50, W25}, {.Humid, 0.30, W25}, {} },
    },
    .Lithium_Salar = {
        name = "Lithium Brine", tier = .Nuclear_Tech, depth_min = 0, depth_max = 25, count = 4, gain = 1.50,
        constraints = { {.Salinity, 0.82, W18}, {.Hydro, 0.68, W22}, {.Elev, 0.68, W18}, {.Silica, 0.72, W22}, {} },
    },
    .Lithium_Pegmatite = {
        name = "Spodumene (Lithium)", tier = .Nuclear_Tech, depth_min = 35, depth_max = 160, count = 4, gain = 1.70,
        constraints = { {.Metamorph, 0.85, W18}, {.Silica, 0.90, W16}, {.Tectonic, 0.75, W22}, {.Crust_Age, 0.75, W20}, {} },
    },
    .Cobalt_Crust = {
        name = "Cobalt", tier = .Nuclear_Tech, depth_min = 10, depth_max = 130, count = 4, gain = 1.45,
        constraints = { {.Ocean_Fetch, 0.75, W22}, {.Elev, 0.22, W16}, {.Redox_Eh, 0.72, W22}, {.Plume, 0.55, W25}, {} },
    },
    .Tungsten_Wolfram = {
        name = "Wolframite (Tungsten)", tier = .Nuclear_Tech, depth_min = 50, depth_max = 190, count = 4, gain = 1.65,
        constraints = { {.Silica, 0.88, W18}, {.Metamorph, 0.82, W18}, {.Karst, 0.65, W22}, {.Magma, 0.55, W22}, {} },
    },
    .Molybdenum = {
        name = "Molybdenite", tier = .Nuclear_Tech, depth_min = 40, depth_max = 175, count = 4, gain = 1.50,
        constraints = { {.Magma, 0.75, W20}, {.Silica, 0.78, W18}, {.Hydro, 0.80, W20}, {.Tectonic, 0.70, W22}, {} },
    },
    .Rare_Earths = {
        name = "Rare Earths (REE)", tier = .Nuclear_Tech, depth_min = 30, depth_max = 170, count = 4, gain = 1.45,
        constraints = { {.Ph_Alk, 0.85, W18}, {.Plume, 0.80, W22}, {.Crust_Age, 0.75, W22}, {.Silica, 0.35, W22}, {} },
    },
    .Gold_Vein = {
        name = "Vein Gold", tier = .Nuclear_Tech, depth_min = 45, depth_max = 200, count = 4, gain = 1.65,
        constraints = { {.Hydro, 0.85, W20}, {.Silica, 0.78, W20}, {.Metamorph, 0.68, W22}, {.Tectonic, 0.75, W22}, {} },
    },
    .Diamond_Kimberlite = {
        name = "Kimberlite Diamond", tier = .Nuclear_Tech, depth_min = 85, depth_max = 250, count = 4, gain = 1.75,
        constraints = { {.Crust_Age, 0.90, W16}, {.Plume, 0.85, W18}, {.Silica, 0.12, W18}, {.Sediment, 0.12, W18}, {} },
    },

    // === Tier 5: Космическая эра и термояд ===
    .Titanium_Rutile = {
        name = "Titanium (Rutile)", tier = .Space_Age, depth_min = 0, depth_max = 45, count = 4, gain = 1.35,
        constraints = { {.Coast_Prox, 0.88, W20}, {.Elev, 0.44, W10}, {.Silica, 0.75, W22}, {.Temp, 0.75, W22}, {} },
    },
    .Beryllium_Emerald = {
        name = "Beryllium (Emerald)", tier = .Space_Age, depth_min = 60, depth_max = 210, count = 4, gain = 1.60,
        constraints = { {.Metamorph, 0.78, W20}, {.Karst, 0.70, W22}, {.Silica, 0.82, W18}, {.Plume, 0.65, W22}, {} },
    },
    .Platinum_PGM = {
        name = "Platinum (PGM)", tier = .Space_Age, depth_min = 75, depth_max = 240, count = 4, gain = 1.75,
        constraints = { {.Silica, 0.06, W16}, {.Crust_Age, 0.82, W18}, {.Plume, 0.78, W20}, {.Rough, 0.65, W22}, {} },
    },
    .Tantalum_Niobium = {
        name = "Tantalum/Niobium", tier = .Space_Age, depth_min = 65, depth_max = 220, count = 4, gain = 1.70,
        constraints = { {.Ph_Alk, 0.82, W18}, {.Plume, 0.82, W20}, {.Silica, 0.68, W20}, {.Crust_Age, 0.78, W20}, {} },
    },
    .Boron_Borax = {
        name = "Boron (Borax)", tier = .Space_Age, depth_min = 2, depth_max = 45, count = 4, gain = 1.50,
        constraints = { {.Salinity, 0.85, W18}, {.Magma, 0.65, W22}, {.Ph_Alk, 0.82, W18}, {.Humid, 0.15, W18}, {} },
    },
    .Helium3_Clathrate = {
        name = "Gas Clathrate / He3", tier = .Space_Age, depth_min = 20, depth_max = 160, count = 4, gain = 1.55,
        constraints = { {.Ocean_Fetch, 0.80, W22}, {.Temp, 0.15, W18}, {.Redox_Eh, 0.12, W18}, {.Sediment, 0.75, W22}, {} },
    },

    // === Tier 6: Экзотика ===
    .Mana_Crystal = {
        name = "Mana Crystal", tier = .Exotic, depth_min = 10, depth_max = 180, count = 4, gain = 1.65,
        constraints = { {.Hydro, 0.80, W20}, {.Metamorph, 0.75, W20}, {.Plume, 0.75, W22}, {.Karst, 0.65, W22}, {} },
    },
    .Aether_Core = {
        name = "Aether Core", tier = .Exotic, depth_min = 110, depth_max = 260, count = 4, gain = 1.80,
        constraints = { {.Plume, 0.88, W18}, {.Magma, 0.82, W18}, {.Tectonic, 0.85, W20}, {.Silica, 0.18, W20}, {} },
    },
}

// --- Чистые математические, кубосферические, 4D и индексные функции ---

smoothstep_f32 :: #force_inline proc "contextless" (edge0, edge1, x: f32) -> f32 {
    t := clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)
}

fast_tanh_f32 :: #force_inline proc "contextless" (x: f32) -> f32 {
    c := clamp(x, -8.0, 8.0)
    e2 := math.exp(2.0 * c)
    return (e2 - 1.0) / (e2 + 1.0)
}

vec3_norm :: #force_inline proc "contextless" (v: [3]f32) -> [3]f32 {
    l := math.sqrt(v[0]*v[0] + v[1]*v[1] + v[2]*v[2])
    if l < 1e-8 do return {0, 0, 1}
    inv := 1.0 / l
    return {v[0] * inv, v[1] * inv, v[2] * inv}
}

vec3_cross :: #force_inline proc "contextless" (a, b: [3]f32) -> [3]f32 {
    return {
        a[1]*b[2] - a[2]*b[1],
        a[2]*b[0] - a[0]*b[2],
        a[0]*b[1] - a[1]*b[0],
    }
}

bilerp_f32 :: #force_inline proc "contextless" (a, b, c, d, tx, tz: f32) -> f32 {
    v0 := a + (b - a) * tx
    v1 := c + (d - c) * tx
    return v0 + (v1 - v0) * tz
}

cubic4_f32 :: #force_inline proc "contextless" (p0, p1, p2, p3, t: f32) -> f32 {
    return p1 + 0.5 * t * (p2 - p0 + t * (2*p0 - 5*p1 + 4*p2 - p3 + t * (3*(p1 - p2) + p3 - p0)))
}

elev_encode :: #force_inline proc "contextless" (h: f32) -> i16 {
    q: f32
    if h > 512.0 {
        q = 8192.0 + (h - 512.0) * 2.0
    } else if h < -256.0 {
        q = -4096.0 + (h + 256.0) * 2.0
    } else {
        q = h * 16.0
    }
    return i16(clamp(math.round(q), -32000.0, 32000.0))
}

elev_decode :: #force_inline proc "contextless" (q: i16) -> f32 {
    if q > 8192  do return 512.0  + f32(q - 8192) * 0.5
    if q < -4096 do return -256.0 + f32(q + 4096) * 0.5
    return f32(q) * 0.0625
}

octa_floor_div :: #force_inline proc "contextless" (a, b: i64) -> i64 {
    q := a / b
    if a % b != 0 && (a < 0) != (b < 0) do q -= 1
    return q
}

cube_rot_cell :: #force_inline proc "contextless" (x, z: i64, rot90: u8) -> (rx, rz: i64) {
    switch rot90 & 3 {
    case 0: return x, z
    case 1: return -z - 1, x
    case 2: return -x - 1, -z - 1
    case:   return z, -x - 1
    }
}

cube_rot_vec :: #force_inline proc "contextless" (dx, dz: i64, rot90: u8) -> (rx, rz: i64) {
    switch rot90 & 3 {
    case 0: return dx, dz
    case 1: return -dz, dx
    case 2: return -dx, -dz
    case:   return dz, -dx
    }
}

// Сферически-непрерывная обёртка ячейки по граням кубосферы (без изменения 4D-листа)
cube_wrap_cell :: proc "contextless" (face: Cube_Face, x, z, half: i64) -> Cube_Wrap {
    return cube_wrap_cell_4d(face, x, z, 0, half)
}

// Полная 4D-обёртка ячейки: 12 рёбер склеиваются изометрически, а 8 углов (out_x && out_z)
// разводятся по 4D-листам Римана w_sheet ∈ [0..3], устраняя коническую сингулярность 270° vs 360°
cube_wrap_cell_4d :: proc "contextless" (face: Cube_Face, x, z: i64, w_sheet: i32, half: i64) -> Cube_Wrap {
    f := face
    nx, nz := x, z
    sh := w_sheet & W_CORNER_SHEETS_MASK
    rot_tot: u8 = 0
    edge := half * 2

    for _ in 0 ..< 8 {
        out_x := nx >= half || nx < -half
        out_z := nz >= half || nz < -half
        if !out_x && !out_z {
            return Cube_Wrap{f, nx, nz, sh, rot_tot, true}
        }

        if out_x && out_z {
            ox := (nx - half) if nx >= half else (-half - 1 - nx)
            oz := (nz - half) if nz >= half else (-half - 1 - nz)
            if ox >= oz {
                dir := 0 if nx >= half else 2
                tr := CUBE_EDGE_TABLE[f][dir]
                tx := nx - edge if nx >= half else nx + edge
                nx, nz = cube_rot_cell(tx, nz, tr.rot90)
                f = tr.next_face
                rot_tot = (rot_tot + tr.rot90) & 3
                sh = (sh + 1) & W_CORNER_SHEETS_MASK
            } else {
                dir := 1 if nz >= half else 3
                tr := CUBE_EDGE_TABLE[f][dir]
                tz := nz - edge if nz >= half else nz + edge
                nx, nz = cube_rot_cell(nx, tz, tr.rot90)
                f = tr.next_face
                rot_tot = (rot_tot + tr.rot90) & 3
                sh = (sh - 1) & W_CORNER_SHEETS_MASK
            }
            continue
        }

        if nx >= half {
            tr := CUBE_EDGE_TABLE[f][0]
            nx, nz = cube_rot_cell(nx - edge, nz, tr.rot90)
            f = tr.next_face
            rot_tot = (rot_tot + tr.rot90) & 3
        } else if nx < -half {
            tr := CUBE_EDGE_TABLE[f][2]
            nx, nz = cube_rot_cell(nx + edge, nz, tr.rot90)
            f = tr.next_face
            rot_tot = (rot_tot + tr.rot90) & 3
        } else if nz >= half {
            tr := CUBE_EDGE_TABLE[f][1]
            nx, nz = cube_rot_cell(nx, nz - edge, tr.rot90)
            f = tr.next_face
            rot_tot = (rot_tot + tr.rot90) & 3
        } else {
            tr := CUBE_EDGE_TABLE[f][3]
            nx, nz = cube_rot_cell(nx, nz + edge, tr.rot90)
            f = tr.next_face
            rot_tot = (rot_tot + tr.rot90) & 3
        }
    }
    return Cube_Wrap{f, nx, nz, sh, rot_tot, false}
}

// Обратная развёртка координат соседней грани в касательную плоскость ref_face (для L5 через рёбра)
cube_unwrap_neighbor :: proc "contextless" (
ref_face, target_face: Cube_Face,
tx, tz, half: i64,
) -> (ux, uz: i64, ok: bool) {
    if ref_face == target_face do return tx, tz, true
    edge := half * 2
    for d in 0 ..< 4 {
        tr := CUBE_EDGE_TABLE[ref_face][d]
        if tr.next_face != target_face do continue
        rx, rz := cube_rot_cell(tx, tz, (4 - tr.rot90) & 3)
        switch d {
        case 0: rx += edge
        case 1: rz += edge
        case 2: rx -= edge
        case:   rz -= edge
        }
        return rx, rz, true
    }
    return 0, 0, false
}

cube_norm :: #force_inline proc "contextless" (x, z: f64) -> (px, pz: f64) {
    return x / CUBE_FACE_HALF, z / CUBE_FACE_HALF
}

// Равноугловая (equi-angular) проекция кубосферы -> единичная сфера S^2
cube_decode :: proc "contextless" (face: Cube_Face, px, pz: f64) -> Vec3d {
    b := CUBE_FACE_BASIS[face]
    tx := math.tan(clamp(px, -1.25, 1.25) * (math.PI * 0.25))
    tz := math.tan(clamp(pz, -1.25, 1.25) * (math.PI * 0.25))
    vx := b.n[0] + b.u[0]*tx + b.v[0]*tz
    vy := b.n[1] + b.u[1]*tx + b.v[1]*tz
    vz := b.n[2] + b.u[2]*tx + b.v[2]*tz
    inv := 1.0 / math.sqrt(vx*vx + vy*vy + vz*vz)
    return {vx * inv, vy * inv, vz * inv}
}

// Обратная равноугловая проекция единичной сферы S^2 -> (face, px, pz ∈ [-1..1])
cube_encode :: proc "contextless" (v: Vec3d) -> (face: Cube_Face, px, pz: f64) {
    ax, ay, az := abs(v[0]), abs(v[1]), abs(v[2])
    if az >= ax && az >= ay {
        face = .Pos_Z if v[2] >= 0 else .Neg_Z
    } else if ax >= ay && ax >= az {
        face = .Pos_X if v[0] >= 0 else .Neg_X
    } else {
        face = .Pos_Y if v[1] >= 0 else .Neg_Y
    }
    b := CUBE_FACE_BASIS[face]
    dn := v[0]*b.n[0] + v[1]*b.n[1] + v[2]*b.n[2]
    if dn < 1e-12 do return face, 0, 0
    du := (v[0]*b.u[0] + v[1]*b.u[1] + v[2]*b.u[2]) / dn
    dv := (v[0]*b.v[0] + v[1]*b.v[1] + v[2]*b.v[2]) / dn
    INV_PI4 :: 4.0 / math.PI
    px = math.atan(du) * INV_PI4
    pz = math.atan(dv) * INV_PI4
    return
}

cube_block_polarity :: #force_inline proc "contextless" (face: Cube_Face, x, z: i64) -> f64 {
    px, pz := cube_norm(f64(x) + 0.5, f64(z) + 0.5)
    v := cube_decode(face, px, pz)
    return v[2] * v[2]
}

climate_sea_level_temperature :: proc "contextless" (planet: Geo_Planet_Params, face: Cube_Face, x, z: i64) -> f32 {
    pol := cube_block_polarity(face, x, z)
    return planet.avg_temperature + f32((CLIMATE_POLARITY_MEAN - pol) * CLIMATE_POLE_EQUATOR_SPREAD)
}

// Мортон 2D (до 19 бит на ось = 38 бит) + 3 бита грани = 41 бит
morton_2d :: #force_inline proc "contextless" (x, z: u32) -> u64 {
    part1by1 :: #force_inline proc "contextless" (n: u32) -> u64 {
        v := u64(n & 0xFFFFF)
        v = (v | (v << 16)) & 0x0000_FFFF_0000_FFFF
        v = (v | (v << 8))  & 0x00FF_00FF_00FF_00FF
        v = (v | (v << 4))  & 0x0F0F_0F0F_0F0F_0F0F
        v = (v | (v << 2))  & 0x3333_3333_3333_3333
        v = (v | (v << 1))  & 0x5555_5555_5555_5555
        return v
    }
    return part1by1(x) | (part1by1(z) << 1)
}

morton_face_2d :: #force_inline proc "contextless" (face: Cube_Face, x, z: u32) -> u64 {
    return (u64(face) << 38) | morton_2d(x, z)
}

// Индексы в плоских массивах уровней (6 граней последовательно)
l1_idx :: #force_inline proc "contextless" (face: Cube_Face, x, z: i64) -> int {
    return int(face) * L1_FACE_COUNT + int(z + L1_HALF) * L1_EDGE + int(x + L1_HALF)
}
l2_idx :: #force_inline proc "contextless" (face: Cube_Face, x, z: i64) -> int {
    return int(face) * L2_FACE_COUNT + int(z + L2_HALF) * L2_EDGE + int(x + L2_HALF)
}
l3_idx :: #force_inline proc "contextless" (face: Cube_Face, x, z: i64) -> int {
    return int(face) * L3_FACE_COUNT + int(z + L3_HALF) * L3_EDGE + int(x + L3_HALF)
}
l4_idx :: #force_inline proc "contextless" (face: Cube_Face, x, z: i64) -> int {
    return int(face) * L4_FACE_COUNT + int(z + L4_HALF) * L4_EDGE + int(x + L4_HALF)
}

// Упаковка/распаковка координаты Geo_Feature (16-блочная сетка на грани 8.38M)
geo_block_to_wq :: #force_inline proc "contextless" (gx: i64) -> u32 {
    return u32(clamp((gx + CUBE_FACE_HALF) >> 4, 0, (1 << 19) - 1))
}

geo_wq_to_block :: #force_inline proc "contextless" (wq: u32) -> i64 {
    return (i64(wq) << 4) - CUBE_FACE_HALF + 8
}

// Упаковка/распаковка смещения от поверхности для 6-битного wy_rel (шаг 8 блоков, 48 = 0м)
geo_wy_rel_pack :: #force_inline proc "contextless" (wy_rel_blocks: f32) -> u16 {
    return u16(clamp(i32(math.round(wy_rel_blocks / 8.0)) + 48, 0, 63))
}

geo_wy_rel_unpack :: #force_inline proc "contextless" (wy_rel: u16) -> i64 {
    return (i64(wy_rel) - 48) * 8
}