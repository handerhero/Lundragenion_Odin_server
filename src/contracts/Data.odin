package contracts

import "core:mem"

// --- Блоки, теги и схема ---
Block        :: u16
Tag_Id       :: distinct u8
Component_Id :: distinct u16
Category_Id  :: distinct u16

MAX_TAGS :: 128
Tag_Mask :: [MAX_TAGS / 64]u64

Hot_Block_Props :: struct {
    tags:        Tag_Mask,
    light_emit:  u8,
    light_block: u8,
}

Block_Core_Ids :: struct {
    air, stone, dirt, grass, sand, snow, water: Block,
}

Block_Core_Tags :: struct {
    solid, opaque, liquid, falling, flammable, climbable, replaceable, light_source: Tag_Id,
}

Blocks_Read_View :: struct {
    hot:       []Hot_Block_Props,
    core_ids:  Block_Core_Ids,
    core_tags: Block_Core_Tags,
}

// --- Чанки и квантовое пространство ---
CHUNK_EDGE        :: 32
CHUNK_SHIFT       :: 5
CHUNK_MASK        :: i64(CHUNK_EDGE - 1)
CHUNK_BLOCK_COUNT :: CHUNK_EDGE * CHUNK_EDGE * CHUNK_EDGE

QUANT_SHIFT       :: 40
QUANTS_PER_BLOCK  :: i64(1) << QUANT_SHIFT
BLOCKS_PER_QUANT  :: 1.0 / f64(QUANTS_PER_BLOCK)

WORLD_MIN_CHUNK_Y :: -1023
WORLD_MAX_CHUNK_Y :: 1024

Quant_Pos   :: [4]i64
Chunk_Coord :: [4]i32

// --- Инвентарь и статы ---
// --- Расширенная схема слотов, экипировки, крафта и статистики ---
Body_Slot :: enum u8 {
    Head      = 0,
    Torso     = 1,
    Hands     = 2,
    Legs      = 3,
    Feet      = 4,
    Main_Hand = 5,
    Off_Hand  = 6,
}

Slot_Region :: enum u8 {
    Hotbar           = 0,
    Main             = 1,
    Body             = 2,
    Artifact         = 3,
    Backpack_Equip   = 4,
    Backpack_Storage = 5,
    Craft_Input      = 6,
    Container        = 7,
    Custom           = 8,
}

Item_Slot_Tag :: enum u8 {
    Common_Item = 0,
    Material,
    Tool,
    Block_Item,
    Head,
    Torso,
    Hands,
    Legs,
    Feet,
    Main_Hand,
    Off_Hand,
    Artifact,
    Backpack,
}

Slot_Accept_Mask :: bit_set[Item_Slot_Tag; u32]

Ext_Id :: distinct u32
INVALID_EXT_ID :: Ext_Id(0)

Slot_Ref :: struct {
    ext:   Ext_Id,
    index: u16,
}

Ext_Kind :: enum u8 {
    Hotbar           = 0,
    Main             = 1,
    Body             = 2,
    Artifact         = 3,
    Backpack_Equip   = 4,
    Backpack_Storage = 5,
    Craft_Input      = 6,
    Container        = 7,
    Custom           = 8,
}

Ext_Flag :: enum u8 {
    Unlocked          = 0,
    Visible           = 1,
    Auto_Insert       = 2,
    Count_For_Craft   = 3,
    Equip_Stats       = 4,
    Provides_Capacity = 5,
    Craft_Source      = 6,
    Mark_Craft_Dirty  = 7,
    Read_Only         = 8,
    Drop_Locked       = 9,
    No_Stack          = 10,
    Per_Slot_Masks    = 11,
}
Ext_Flags :: bit_set[Ext_Flag; u32]

Slot_Meta :: struct {
    region:      Slot_Region,
    ext_id:      Ext_Id,
    local_index: u16,
    accept_mask: Slot_Accept_Mask,
}

Inventory_Extension :: struct {
    id:                 Ext_Id,
    kind:               Ext_Kind,
    flags:              Ext_Flags,
    priority:           i16,
    slot_offset:        u32,
    slot_count:         u16,
    slot_cap:           u16,
    accept_mask:        Slot_Accept_Mask,
    max_stack_override: u16,
    owner_ext:          Ext_Id,
    owner_slot:         u16,

    name_offset:        u32,
    name_len:           u16,
    masks_offset:       u32,
    data_offset:        u32,
    data_len:           u32,

    aux:                [4]u64,
}

// Холодное состояние владельца (п. 0.2.1: тип в Contracts, жизненный цикл в ветке inventory)
Inventory :: struct {
    allocator:      mem.Allocator,
    selected_ext:   Ext_Id,
    selected_local: u16,
    craft_dirty:    bool,
    next_ext_id:    u32,
    version:        u32,
    slots:          [dynamic]Item_Slot,
    extensions:     [dynamic]Inventory_Extension,
    blob:           [dynamic]u8,
}

// O-хук предиката слота (п. 6.4, 6.5): чистая проверка без указателей на состояние веток
Slot_Predicate_Proc :: #type proc "contextless" (
ext_kind:    Ext_Kind,
ext_id:      Ext_Id,
local_index: u16,
item:        Item_Slot,
ext_data:    []u8,
ext_aux:     [4]u64,
view:        Item_Read_View,
) -> bool

// --- Горячие потоковые ячейки для межветочного обмена в фазе Run (<= 64 Б, POD) ---

Inventory_Action_Cell :: struct #packed {
    entity:   Entity,
    action:   Inventory_Action,
    _pad:     u8,
    src_slot: u16,
    dst_slot: u16,
    count:    u16,
} // 12 B

Inventory_Pickup_Cell :: struct #packed {
    entity:     Entity,
    item_id:    u16,
    count:      u16,
    durability: u16,
    meta:       u16,
} // 12 B

Inventory_Pickup_Result_Cell :: struct #packed {
    entity:    Entity,
    item_id:   u16,
    remaining: u16,
} // 8 B

Active_Hand_Summary_Cell :: struct #packed {
    entity:      Entity,
    dig_power:   f32,
    item_id:     u16,
    count:       u16,
    meta:        u16,
    place_block: Block,
    dig_tier:    u8,
    has_item:    u8,
} // 18 B

// Описание базового предмета и его совместимости со слотами/крафтом/миром
Item_Def :: struct {
    id:                   u16,
    name:                 string,
    max_stack:            u16,
    slot_tags:            Slot_Accept_Mask,
    material_id:          Material_ID, // > 0, если это сырьё для artifice
    place_block:          Block,       // > 0, если ставится в мир (строительство)
    dig_power:            f32,         // Базовая скорость/сила копания
    dig_tier:             u8,          // Класс твёрдости добываемых блоков
    backpack_slots:       u16,         // Сколько ячеек хранения открывает (для Backpack)
    artifact_slots_bonus: u16,         // Сколько доп. слотов артефактов открывает (пояса/мантии)
    base_phenomena:       [24]f32,     // Вклад в характеристики, если предмет без meta-экземпляра
}

// Уникальный результат тауматургического крафта (ссылка через Item_Slot.meta)
Crafted_Instance_Def :: struct {
    base_item_id:   u16,
    depth:          Artifice_Depth,
    outcome:        Collapse_Outcome,
    max_durability: u16,
    dig_power_mult: f32,
    phenomena:      [24]f32,
}

// Схема для книги крафтов ("посмотреть крафты")
Blueprint_Ingredient :: struct {
    item_id: u16,
    count:   u16,
}

Craft_Blueprint_Def :: struct {
    id:             u16,
    name:           string,
    min_depth:      Artifice_Depth,
    result_item_id: u16,
    result_count:   u16,
    ingredients:    []Blueprint_Ingredient,
}

// Read-only срез данных о предметах (аналогично Blocks_Read_View)
Item_Read_View :: struct {
    items:      []Item_Def,             // Индексация: items[item_id] или поиск по id
    instances:  []Crafted_Instance_Def, // Индексация по Item_Slot.meta
    blueprints: []Craft_Blueprint_Def,
}

// Сводная таблица характеристик персонажа (экипировка + артефакты + активная рука)
Character_Stat_Sheet :: struct {
    base:                    Entity_Stats,
    equipped_phenomena:      [24]f32,

    // Производные боевые и физические показатели
    armor:                   f32,
    poise_damping:           f32,
    melee_power:             f32,
    armor_cleave:            f32,
    attack_speed_mult:       f32,
    equip_load:              f32,

    // Производные тауматургические показатели
    mana_conductivity:       f32,
    mana_reserve_bonus:      f32,
    cast_speed_mult:         f32,
    elemental_ward:          f32,
    life_leech:              f32,

    // Добыча и вместимость (задел под копание/строительство и рюкзаки)
    dig_power:               f32,
    dig_tier:                u8,
    unlocked_artifact_slots: u16,
    unlocked_backpack_slots: u16,
}

// Накопительная статистика действий игрока
Player_Activity_Stats :: struct {
    crafts_total:      u32,
    crafts_pure:       u32,
    crafts_flawed:     u32,
    crafts_slag:       u32,
    blocks_mined:      u64,
    blocks_placed:     u64,
}

Inventory_Action :: enum u8 {
    Swap_Or_Merge = 0,
    Split_Half    = 1,
    Drop          = 2,
}

Item_Slot :: struct #packed {
    item_id:    u16,
    count:      u16,
    durability: u16,
    meta:       u16,
}

Entity :: distinct u32

Entity_Stats :: struct {
    hp, max_hp:           f32,
    stamina, max_stamina: f32,
    hunger, max_hunger:   f32,
    oxygen, max_oxygen:   f32,
    level:                u16,
    xp:                   u32,
}

DEFAULT_ENTITY_STATS :: Entity_Stats{
    hp = 100, max_hp = 100,
    stamina = 100, max_stamina = 100,
    hunger = 100, max_hunger = 100,
    oxygen = 100, max_oxygen = 100,
    level = 1, xp = 0,
}

Player_Stats :: struct #packed {
    hp, max_hp:           f32,
    stamina, max_stamina: f32,
    hunger, max_hunger:   f32,
    oxygen, max_oxygen:   f32,
    level:                u16,
    xp:                   u32,
}

// Данные системы крафтов

Artifice_Depth :: enum u8 {
    Crude_Form     = 4,  // Ступень I:  4 макро-аспекта
    Tempered_Alloy = 8,  // Ступень II: 8 осей с полярностями
    High_Artifice  = 16, // Ступень III: 16 микро-осей и фазовые резонансы
}

Aspect_Branch :: enum u8 {
    Corpus = 0, // Каркас / кристаллическая решётка
    Motus  = 1, // Кинетика / инерция и ход
    Aether = 2, // Эфирный тракт / манапроводимость
    Natura = 3, // Природа / термостойкость и живая тропность
}

Raw_Property :: enum u8 {
// Corpus
    Edge_Hardness      = 0,
    Lattice_Density    = 1,
    Flex_Elasticity    = 2,
    Fracture_Toughness = 3,
    // Motus
    Specific_Mass      = 4,
    Strike_Momentum    = 5,
    Aerodynamic_Flow   = 6,
    Tactile_Grip       = 7,
    // Aether
    Mana_Conductivity   = 8,
    Breakdown_Threshold = 9,
    Ether_Capacitance   = 10,
    Harmonic_Q          = 11,
    // Natura
    Pyro_Inertness     = 12,
    Cryo_Inertness     = 13,
    Blood_Tropism      = 14,
    Soul_Imprint       = 15,
}

Phenomenon_Kind :: enum u8 {
// 4 базовых потенциала (Ступень I)
    Structural_Integrity = 0,  // Несущая прочность
    Kinetic_Response     = 1,  // Кинетический отклик
    Thaumic_Potential    = 2,  // Магический потенциал
    Ambient_Resilience   = 3,  // Средовая устойчивость

    // 8 полярных свойств (Ступень II)
    Armor_Cleaving       = 4,  // Бронебойная жёсткость (Corpus +)
    Impact_Damping       = 5,  // Вязкое гашение (Corpus -)
    Crushing_Inertia     = 6,  // Таранный импульс (Motus +)
    Swift_Handling       = 7,  // Стремительность хода (Motus -)
    Flux_Channeling      = 8,  // Проточный канал сброса (Aether +)
    Aetheric_Reservoir   = 9,  // Ёмкостный накопитель (Aether -)
    Elemental_Insulation = 10, // Стихийная изоляция (Natura +)
    Symbiotic_Affinity   = 11, // Живой симбиоз (Natura -)

    // 12 межаспектных фазовых резонансов (Ступень III)
    Harmonic_Edge        = 12, // Волновой булат (Corpus ~ Motus +)
    Shatter_Shock        = 13, // Ударная кавитация (Corpus ~ Motus -)
    Runic_Conductance    = 14, // Руническая спайка (Corpus ~ Aether +)
    Mana_Fracture        = 15, // Эфирный разлом брони (Corpus ~ Aether -)
    Living_Chitin        = 16, // Регенерирующая основа (Corpus ~ Natura +)
    Thermal_Quench       = 17, // Закалённый перепад (Corpus ~ Natura -)
    Spell_Acceleration   = 18, // Ускорение плетения (Motus ~ Aether +)
    Phase_Recoil         = 19, // Фазовая отдача (Motus ~ Aether -)
    Vampiric_Draw        = 20, // Кровная тяга (Motus ~ Natura +)
    Weightless_Frost     = 21, // Обледенелое скольжение (Motus ~ Natura -)
    Pyro_Cryo_Induction  = 22, // Стихийная индукция (Aether ~ Natura +)
    Soul_Burn            = 23, // Выжигание воли / парадокс (Aether ~ Natura -)
}

Material_ID :: distinct u32

Material_Entry :: struct {
    id:   Material_ID,
    name: string,
    raw:  [16]f32, // Значения [0..100] по Raw_Property
}

Component_Input :: struct {
    id:     Material_ID,
    weight: f32, // Доля компонента в плавке/смеси (> 0)
}

Branch_Skills :: [4]f32 // Индексы соответствуют Aspect_Branch (0..100+)

Compass_Telemetry :: struct {
    radius:        f32, // Сила микро-фазового сигнала r_k
    angle_deg:     f32, // Угол фазовой стрелки [-180..180]
    blur_half_deg: f32, // Половина сектора размытия [0..90]
}

Collapse_Outcome :: enum u8 {
    Pure_Collapse  = 0, // Облако уложилось в допуски по всем активным осям
    Flawed_Cast    = 1, // Пробой по 1..N осям (изделие с дефектом/искажением)
    Slag_Breakdown = 2, // Критический распад структуры
}

Synthesis_Request :: struct {
    depth:      Artifice_Depth,
    skills:     Branch_Skills,
    components: []Component_Input,
}

Synthesis_Report :: struct {
    outcome:           Collapse_Outcome,
    clean_probability: f32,                // Расчётная вероятность [0..1]
    breached_axes:     u16,                // Битовая маска пробитых осей Хаара
    collapsed_haar:    [16]f32,            // Итоговый вектор после коллапса
    axis_sigmas:       [16]f32,            // Ширина области по каждой оси
    compasses:         [4]Compass_Telemetry,
    phenomena:         [24]f32,            // Индексы соответствуют Phenomenon_Kind
}

// --- Координаты, копание, строительство, активные и расширенные блоки ---
Block_Coord_4D :: struct {
    x, y, z, w: i64,
}

Facing_4 :: enum u8 {
    North = 0, // -Z
    East  = 1, // +X
    South = 2, // +Z
    West  = 3, // -X
}

Block_Face :: enum u8 {
    Neg_X = 0,
    Pos_X = 1,
    Neg_Y = 2,
    Pos_Y = 3,
    Neg_Z = 4,
    Pos_Z = 5,
}

Block_Interact_Action :: enum u8 {
    Mine_Tick = 0, // Прогресс копания (или мгновенное ломание в креативе)
    Place     = 1, // Установка блока / двери / сундука из активного слота
    Activate  = 2, // ПКМ по двери, люку или сундуку
}

// Регистрируется как компонент в registers ("base:dig")
Dig_Props :: struct {
    required_tier: u8,  // 0 = руками, 1 = камень/дерево, 2 = булат, 3 = мифрил
    drop_item_id:  u16, // 0 = ничего не падает
    drop_count:    u16,
    unbreakable:   bool,
}

// Регистрируется как компонент в registers ("base:active") — для дверей и люков
Active_Block_Props :: struct {
    is_active:              bool,    // Можно переключать ПКМ
    toggle_target:          Block,   // В какой Block переходит при активации (closed <-> open)
    partner_offset:         [3]i8,   // Для двери: {0, +1, 0} у низа, {0, -1, 0} у верха; люк: {0,0,0}
    facing:                 Facing_4,
    requires_support_below: bool,    // Дверь ломается, если сломать блок под ней
    check_crush_on_toggle:  bool,    // Проверять AABB игроков перед закрытием
}

Extended_Kind :: enum u8 {
    None     = 0,
    Chest    = 1,
    Crucible = 2, // Тауматургический тигель
}

// Регистрируется как компонент в registers ("base:extended") — для сундуков
Extended_Block_Props :: struct {
    kind:                Extended_Kind,
    pair_group:          u16,      // Одинаковые group_id + facing объединяются в двойной сундук
    facing:              Facing_4,
    can_pair_horizontal: bool,
    is_paired_half:      bool,
    single_variant:      Block,
    left_variant:        Block,
    right_variant:       Block,
}

// Плоские read-only таблицы для O(1) доступа в Run (собираются из registers после bake)
Block_Gameplay_View :: struct {
    dig:      []Dig_Props,
    active:   []Active_Block_Props,
    extended: []Extended_Block_Props,
}

EXTENDED_BANK_SLOTS :: 27

INVALID_ENTITY :: Entity(max(u32))
Soul_Id        :: distinct u32
INVALID_SOUL   :: Soul_Id(max(u32))

MAX_BODY_PARTS :: 24

Entity_Kind_Flag :: enum u8 {
    Spatial = 0, // Имеет Position / Velocity / AABB (пуля, лодка, свинья, игрок)
    Materia = 1, // Имеет Materia_Vec (чистый предмет/снаряд/судно)
    Body    = 2, // Имеет Body_Morphology (составная оболочка из частей тела)
}
Entity_Kind_Mask :: bit_set[Entity_Kind_Flag; u32]

// 6-компонентный вектор Материи (снаряд, лодка, клинок, субстрат части тела)
Materia_Vec :: struct {
    mass:         f32, // кг
    density:      f32, // относительно воды (1.0)
    rigidity:     f32, // твёрдость / сопротивление пробитию
    elasticity:   f32, // упругость / склонность к рикошету
    form_factor:  f32, // обтекаемость / заострённость
    mana_conduct: f32, // манапроводимость
}

Body_Part_Kind :: enum u8 {
    Head        = 0,
    Torso       = 1,
    Manipulator = 2, // Рука, щупальце, клешня (даёт слот под меч/инструмент)
    Locomotor   = 3, // Нога, копыто, паучья лапа
    Wing        = 4,
    Neural_Node = 5, // Доп. нервный узел (снижает neural_cost)
}

Body_Part :: struct {
    kind:        Body_Part_Kind,
    vital:       f32,
    manip:       f32,
    loco:        f32,
    perc:        f32,
    neural_cost: f32,
    equip_hands: u8,          // Сколько оружейных/инструментальных слотов открывает часть
    materia:     Materia_Vec, // Физические свойства самой этой части тела
}

Morphology_component :: struct {
    count: u8,
    parts: [MAX_BODY_PARTS]Body_Part,
}

// Свёрнутая сводка тела (вычисляется из Body_Morphology в быстрый AoSoA-кэш)
Soma_Summary :: struct {
    mass, volume, avg_rigidity, avg_mana_cond: f32,
    vital_sum, manip_sum, loco_sum, perc_sum, neural_cost: f32,
    hands: u8,
}

// Пространственно недетерминированная Душа (ИИ + магия + вселение)
Anima_Vec :: struct {
    will:       f32, // Полоса координации (руки, цели ИИ, активные чары)
    aether:     f32, // Сила эфирного истока
    proj_range: f32, // Радиус нелокального воздействия (0 = заперта в теле)
    stability:  f32, // Сопротивление изгнанию и распад после смерти тела
    adapt:      f32, // Скорость адаптации в чужом теле (напр. игрок в свинье)
}

Soul_Record :: struct {
    id:             Soul_Id,
    anima:          Anima_Vec,
    host_entity:    Entity,    // INVALID_ENTITY = бестелесный ИИ / дух
    is_native_host: bool,
    linked_materia: [4]Entity, // Телекинез / управляемые снаряды / зачарованные лодки
    linked_count:   u8,
}

Exercise_Kind :: enum u8 {
    None             = 0,
    Push_Ups         = 1, // Руки, корпус, max_hp
    Squats           = 2, // Ноги, max_stamina
    Burpees          = 3, // Взрывная выносливость
    Shadow_Sparring  = 4, // Координация воли (Anima.will) для мульти-оружия
    Aether_Breathing = 5, // Эфирный исток (Anima.aether) и снятие усталости
}

Training_State :: struct {
    active_exercise: Exercise_Kind,
    move_speed:      f32, // Последняя реальная скорость движения (бл/с)
    move_hold_timer: f64,
    fatigue:         f32, // Накопленная перетренированность [0.0 .. 0.85]
    pending_stam_xp: f32, // Аккумулятор для редкой отправки уведомлений клиенту
    notify_timer:    f64,
    on_ground:       bool,
    fall_blocks:     f32,
}

Position_component :: struct {
    x, y, z, w: i64,
}

Velocity_component :: struct {
    x, y, z, w: f64,
}

AABB_component :: struct {
    x, y, z, w: i64,
}

Phys_Flags_component :: struct {
    v: u32,
}

Kind_Mask_component :: struct {
    v: u32,
}

Stats_component :: struct {
    hp, max_hp:           f32,
    stamina, max_stamina: f32,
    hunger, max_hunger:   f32,
    oxygen, max_oxygen:   f32,
    level:                u16,
    xp:                   u32,
}

Materia_component :: struct {
    mass, density, rigidity, elasticity, form_factor, mana_conduct: f32,
}

Soma_component :: struct {
    avg_rigidity, avg_mana_cond:                    f32,
    vital_sum, manip_sum, loco_sum, perc_sum, cost: f32,
    hands:                                          u8,
    soul_id:                                        Soul_Id, // INVALID_SOUL, если тело пустое/труп
}


// ============================================================================
// Общее состояние мира (единственное определение; ветки читают через Core)
// Причина: chunk/ecs были владельцами типов, и physics/interacts/chunk_generation
// импортировали их ветку целиком ради 5 типов и 4 чтений (нарушение 0.2).
// ============================================================================
TILE_EDGE         :: 4
TILES_PER_EDGE    :: CHUNK_EDGE / TILE_EDGE
TILES_PER_CHUNK   :: TILES_PER_EDGE * TILES_PER_EDGE * TILES_PER_EDGE // 512
BLOCKS_PER_TILE   :: TILE_EDGE * TILE_EDGE * TILE_EDGE                // 64
TILE_BYTES        :: BLOCKS_PER_TILE * size_of(Block)                 // 128 байт (2 cache line)
CHUNK_BYTES       :: TILES_PER_CHUNK * TILE_BYTES                     // 64 KiB

// бит 0 — чанк изменён (сервер по нему решает, писать ли регион)
CHUNK_FLAG_DIRTY :: 1 << 0

Tile :: struct #align(128) {
    blocks: [BLOCKS_PER_TILE]Block,
}
#assert(size_of(Tile) == TILE_BYTES)

Chunk_Tiles :: [TILES_PER_CHUNK]Tile
#assert(size_of(Chunk_Tiles) == CHUNK_BYTES)

Chunk_Header :: struct {
    coord:   Chunk_Coord,
    tiles:   ^Chunk_Tiles,
    flags:   u32,
    version: u32,
}

Chunk_Store :: struct {
    allocator:     mem.Allocator,
    lookup:        map[Chunk_Coord]^Chunk_Header,
    free_headers:  [dynamic]^Chunk_Header,
    free_tiles:    [dynamic]^Chunk_Tiles,
    limit_bytes:   int, // 0 = без ограничения

    bytes_used:    int,
    created_total: u64,
    removed_total: u64,
    failed_total:  u64,
    last_fail_log: u64,
}

// Непространственный пул Душ (без Position и AABB)
Soul_Pool :: struct {
    dense:        [dynamic]Soul_Record,
    sparse:       map[Soul_Id]u32,
    next_soul_id: u32,
}

Ecs_World :: struct {
    dense:          [dynamic]Entity,
    sparse:         map[Entity]u32,
    positions:      [dynamic]Position_component,
    velocities:     [dynamic]Velocity_component,
    aabbs:          [dynamic]AABB_component,
    phys_flags:     [dynamic]Phys_Flags_component,
    kind_masks:     [dynamic]Kind_Mask_component, // Хранит Entity_Kind_Mask
    stats:          [dynamic]Stats_component,
    materias:       [dynamic]Materia_component,
    somas:          [dynamic]Soma_component,
    morphologies:   [dynamic]Morphology_component,
    souls:          Soul_Pool,
    next_entity_id: u32,
}
