package server_io

import "core:net"
import ct "../contracts"

PROTOCOL_VERSION :: 000005

MAX_PACKETS         :: 1 << 16
MAX_CHANNELS        :: 32
CHUNK_BLOCK_COUNT   :: ct.CHUNK_BLOCK_COUNT
PACKET_CHUNK_HEADER :: size_of([4]i32)
PACKET_CHUNK_BYTES  :: 1 + PACKET_CHUNK_HEADER + CHUNK_BLOCK_COUNT * size_of(u16)

Inventory_Action      :: ct.Inventory_Action
Player_Stats          :: ct.Player_Stats
Item_Slot             :: ct.Item_Slot
Artifice_Depth        :: ct.Artifice_Depth
Extended_Kind         :: ct.Extended_Kind
Collapse_Outcome      :: ct.Collapse_Outcome
Block_Interact_Action :: ct.Block_Interact_Action
Block_Face            :: ct.Block_Face
Facing_4              :: ct.Facing_4
Body_Part_Kind        :: ct.Body_Part_Kind
Exercise_Kind :: ct.Exercise_Kind

Position :: [4]i64

Packet_Id  :: distinct u16
Channel_Id :: distinct u8

Packet_Direction :: enum u8 {
    Both,
    Client_To_Server,
    Server_To_Client,
}

Packet_Origin :: enum u8 {
    From_Client,
    From_Server,
}

Channel_Spec :: struct {
    id:                   Channel_Id,
    name:                 string,
    reliable:             bool,
    ordered:              bool,
    priority:             u8,
    bandwidth_budget_bps: u32,
}

Chunk_Codec_Hooks :: struct {
    max_encoded_bytes: int,
    alloc_scratch:     #type proc() -> rawptr,
    free_scratch:      #type proc(scratch: rawptr),
    encode_blocks:     #type proc(blocks: []u16, dst: []u8, scratch: rawptr) -> (written: int, ok: bool),
    decode_blocks:     #type proc(src: []u8, dst: []u16) -> bool,
}

Codec_Context :: struct {
    chunk_codec:   Chunk_Codec_Hooks,
    chunk_scratch: rawptr,
}

Packet_Reply_Fn :: #type proc(ctx: rawptr, endpoint: net.Endpoint, channel: u8, raw_wire: []byte)
Packet_Handler  :: #type proc(
mod_state: rawptr,
endpoint:  net.Endpoint,
packet_id: Packet_Id,
body:      []byte,
reply_ctx: rawptr,
reply_fn:  Packet_Reply_Fn,
)

Packet_Spec :: struct {
    id:        Packet_Id,
    name:      string,
    direction: Packet_Direction,
    channel:   Channel_Id,
    handler:   Packet_Handler,
    mod_state: rawptr,
}

Packet_Def_Meta :: struct {
    id_hint:   u16,
    name:      string,
    direction: Packet_Direction,
    channel:   string,
    type:      typeid,
}

Net_Registry :: struct {
    ch_names:    [dynamic]string,
    ch_by_name:  map[string]Channel_Id,
    ch_specs:    [dynamic]Channel_Spec,

    pkt_names:   [dynamic]string,
    pkt_by_name: map[string]Packet_Id,
    pkt_specs:   [dynamic]Packet_Spec,

    chunk_codec: Chunk_Codec_Hooks,
    codec_ctx:   Codec_Context,
}

// ============================================================================
// WIRE-ПРИМИТИВЫ (#packed) ДЛЯ ВЛОЖЕНИЯ В ПАКЕТЫ
// ============================================================================

Wire_Coord_4D :: struct #packed {
    x, y, z, w: i64,
}

Wire_Compass :: struct #packed {
    radius:        f32,
    angle_deg:     f32,
    blur_half_deg: f32,
}

Wire_Block_Delta :: struct #packed {
    coord:     Wire_Coord_4D,
    new_block: u16,
}

Wire_Blueprint_Ingredient :: struct #packed {
    item_id: u16,
    count:   u16,
}

Wire_Materia :: struct #packed {
    mass:         f32,
    density:      f32,
    rigidity:     f32,
    elasticity:   f32,
    form_factor:  f32,
    mana_conduct: f32,
}

Wire_Body_Part :: struct #packed {
    kind:        Body_Part_Kind,
    equip_hands: u8,
    vital:       f32,
    manip:       f32,
    loco:        f32,
    perc:        f32,
    neural_cost: f32,
    materia:     Wire_Materia,
}

Wire_Soma :: struct #packed {
    mass:          f32,
    volume:        f32,
    avg_rigidity:  f32,
    avg_mana_cond: f32,
    vital_sum:     f32,
    manip_sum:     f32,
    loco_sum:      f32,
    perc_sum:      f32,
    neural_cost:   f32,
    hands:         u8,
}

Wire_Anima :: struct #packed {
    will:       f32,
    aether:     f32,
    proj_range: f32,
    stability:  f32,
    adapt:      f32,
}

Chest_Action_Kind :: enum u8 {
    Transfer   = 0,
    Split_Half = 1,
    Close      = 2,
}

Soul_Action_Kind :: enum u8 {
    Possess_Attempt  = 0, // Вселиться в target_entity
    Release_Host     = 1, // Выйти из тела в астральную форму
    Telekinesis_Bind = 2, // Захватить объект Материи (target_entity)
    Telekinesis_Cast = 3, // Импульс/вектор на захваченную Материю
    Astral_Spell     = 4, // Бестелесная/волевая магия в точку target_pos
    Graft_Body_Part  = 5, // Пришить/заменить часть тела из слота инвентаря (param_slot)
}

// ============================================================================
// 1..14: БАЗОВЫЕ ПАКЕТЫ ЯДРА
// ============================================================================

Packet_Auth_Hello :: struct #packed {
    protocol_version: u32,
    protocol_hash:    [32]u8,
    client_eph_pub:   [32]u8,
    client_nonce:     [16]u8,
}

Packet_Join_Accept :: struct #packed {
    entity_id:       u32,
    min_chunk_y:     i32,
    max_chunk_y:     i32,
    sea_level:       i32,
    gravity:         f64,
    terminal_vel:    f64,
    ground_friction: f64,
    air_control:     f64,
    air_horiz_drag:  f64,
    jump_speed:      f64,
    walk_speed:      f64,
    run_speed:       f64,
    eye_height:      f64,
}

Packet_Join_Reject :: struct {
    reason: string,
}

Packet_Spawn :: struct #packed {
    entity_id:   u32,
    entity_type: u8,
    pos:         Position,
}

Packet_Move :: struct #packed {
    entity_id: u32,
    pos:       Position,
}

Packet_Chat :: struct {
    message: string,
}

Packet_Chunk :: struct {
    coord:  [3]i32,
    blocks: []u16 `net:"len=CHUNK_BLOCK_COUNT"`,
}

Packet_Need_Chunk :: struct #packed {
    x, y, z:   i32,
    dead_time: u64,
}

Packet_Distance_Of_Max_Visibility_Update :: struct #packed {
    new_radius: u16,
}

Packet_Stats_Sync :: struct #packed {
    entity_id: u32,
    stats:     Player_Stats,
}

Wire_Inventory_Ext :: struct #packed {
    id:          u32,
    kind:        ct.Ext_Kind,
    flags:       u32,
    priority:    i16,
    slot_offset: u32,
    slot_count:  u16,
    slot_cap:    u16,
}

Packet_Inventory_Sync :: struct {
    selected_ext:   u32,
    selected_local: u16,
    extensions:     []Wire_Inventory_Ext,
    slots:          []Item_Slot,
}

Packet_Inventory_Slot_Update :: struct #packed {
    slot: u16,
    item: Item_Slot,
}

Packet_Select_Slot :: struct #packed {
    ext_id:     u32, // 0 = первый .Hotbar
    local_slot: u16,
}

Packet_Inventory_Action :: struct #packed {
    action:   Inventory_Action,
    src_slot: u16,
    dst_slot: u16,
    count:    u16,
}

// ============================================================================
// 15..17: 4D-КУБОСФЕРА И ДЕСПАВН
// ============================================================================

Packet_Chunk_4D :: struct {
    coord:  [4]i32,
    blocks: []u16 `net:"len=CHUNK_BLOCK_COUNT"`,
}

Packet_Need_Chunk_4D :: struct #packed {
    x, y, z, w: i32,
    dead_time:  u64,
}

Packet_Client_Frame_4D :: struct #packed {
    face:     u8,
    rot90:    u8,
    w_sheet:  i32,
    origin_x: i64,
    origin_z: i64,
}

Packet_Despawn :: struct #packed {
    entity_id: u32,
    reason:    u8, // 0 = вышел из радиуса, 1 = разрушен/уничтожен
}

// ============================================================================
// 18..21: СИНХРОНИЗАЦИЯ КАТАЛОГОВ (ПРЕДМЕТЫ, МАТЕРИАЛЫ, СХЕМЫ)
// ============================================================================

Packet_Item_Def_Sync :: struct #packed {
    id:                   u16,
    max_stack:            u16,
    slot_tags:            u32, // bit_set[Item_Slot_Tag; u32]
    material_id:          u32,
    place_block:          u16,
    dig_power:            f32,
    dig_tier:             u8,
    backpack_slots:       u16,
    artifact_slots_bonus: u16,
    base_phenomena:       [24]f32,
}

Packet_Item_Def_Name :: struct {
    id:   u16,
    name: string,
}

Packet_Material_Def_Sync :: struct {
    id:   u32,
    name: string,
    raw:  [16]f32,
}

Packet_Blueprint_Def_Sync :: struct {
    id:             u16,
    min_depth:      Artifice_Depth,
    result_item_id: u16,
    result_count:   u16,
    name:           string,
    ingredients:    []Wire_Blueprint_Ingredient,
}

Packet_Catalog_Sync_Done :: struct #packed {
    total_items:      u32,
    total_materials:  u32,
    total_blueprints: u32,
}

// ============================================================================
// 22..25: ТАУМАТУРГИЧЕСКИЙ КРАФТ, УНИКАЛЬНЫЕ ЭКЗЕМПЛЯРЫ И СТАТИСТИКА
// ============================================================================

Packet_Artifice_Synthesize :: struct #packed {
    depth:          Artifice_Depth,
    preview_only:   bool, // true = только просмотр шансов/компасов; false = реальная плавка
    target_item_id: u16,  // Какое шасси/форму куём (0 = авто по доминанте)
}

Packet_Artifice_Report :: struct #packed {
    is_preview:        bool,
    outcome:           ct.Collapse_Outcome,
    breached_axes:     u16,
    clean_probability: f32,
    result_slot:       Item_Slot,
    collapsed_haar:    [16]f32,
    axis_sigmas:       [16]f32,
    compasses:         [4]Wire_Compass,
    phenomena:         [24]f32,
}

Packet_Crafted_Instance_Sync :: struct #packed {
    instance_id:    u16, // Индекс, на который ссылается Item_Slot.meta
    base_item_id:   u16,
    depth:          Artifice_Depth,
    outcome:        Collapse_Outcome,
    max_durability: u16,
    dig_power_mult: f32,
    phenomena:      [24]f32,
}

Packet_Character_Sheet_Sync :: struct #packed {
    entity_id:               u32,
    equipped_phenomena:      [24]f32,
    armor:                   f32,
    poise_damping:           f32,
    melee_power:             f32,
    armor_cleave:            f32,
    attack_speed_mult:       f32,
    equip_load:              f32,
    mana_conductivity:       f32,
    mana_reserve_bonus:      f32,
    cast_speed_mult:         f32,
    elemental_ward:          f32,
    life_leech:              f32,
    dig_power:               f32,
    dig_tier:                u8,
    unlocked_artifact_slots: u16,
    unlocked_backpack_slots: u16,
    // Счётчики активности
    crafts_total:            u32,
    crafts_pure:             u32,
    blocks_mined:            u64,
    blocks_placed:           u64,
}

// ============================================================================
// 26..32: КОПАНИЕ, СТРОИТЕЛЬСТВО, АКТИВНЫЕ БЛОКИ (ДВЕРИ/ЛЮКИ) И СУНДУКИ
// ============================================================================

Packet_Block_Action :: struct #packed {
    action:     Block_Interact_Action,
    coord:      Wire_Coord_4D,
    face:       Block_Face,
    yaw_facing: Facing_4,
    dt:         f32,
}

Packet_Block_Mining_Progress :: struct #packed {
    entity_id: u32,
    coord:     Wire_Coord_4D,
    progress:  f32,
    active:    bool,
}

Packet_Block_Delta :: struct #packed {
    coord:     Wire_Coord_4D,
    new_block: u16,
}

Packet_Block_Batch_Delta :: struct {
    deltas: []Wire_Block_Delta, // Атомарно для 2-блочных дверей и парных сундуков
}

Packet_Chest_Open :: struct {
    coord:      Wire_Coord_4D,
    kind:       Extended_Kind,
    is_paired:  bool,
    slots:      []Item_Slot, // 27 слотов для одиночного, 54 для двойного
}

Packet_Chest_Slot_Update :: struct #packed {
    coord:      Wire_Coord_4D,
    chest_slot: u16,
    item:       Item_Slot,
}

Packet_Chest_Action :: struct #packed {
    coord:       Wire_Coord_4D,
    action:      Chest_Action_Kind,
    chest_slot:  u16,
    player_slot: u16,
    to_player:   bool,
    count:       u16,
}

// ============================================================================
// 33..39: ТРИ СВЕРХТИПА ECS (МАТЕРИЯ, ТЕЛО ИЗ ЧАСТЕЙ, НЕПРОСТРАНСТВЕННАЯ ДУША)
// ============================================================================

Packet_Entity_Materia_Sync :: struct #packed {
    entity_id:  u32,
    kind_mask:  u32, // Entity_Kind_Mask (Spatial / Materia / Body)
    materia:    Wire_Materia,
}

Packet_Entity_Morphology_Sync :: struct {
    entity_id: u32,
    soul_id:   u32, // INVALID_SOUL = пустая оболочка/труп
    soma:      Wire_Soma,
    parts:     []Wire_Body_Part,
}

Packet_Soul_State_Sync :: struct #packed {
    soul_id:        u32,
    anima:          Wire_Anima,
    host_entity:    u32, // INVALID_ENTITY = бестелесный ИИ / астральный дух
    is_native_host: bool,
    linked_materia: [4]u32,
    linked_count:   u8,
    mana:           f32,
    max_mana:       f32,
}

Packet_Soul_Action :: struct #packed {
    action:        Soul_Action_Kind,
    target_entity: u32,
    target_pos:    Position, // Для телекинеза / астрального каста
    impulse_vec:   [3]f32,   // Направление броска Материи
    param_slot:    u16,      // Слот инвентаря (для Graft_Body_Part или заклинания)
}

Packet_Body_Hit_Event :: struct #packed {
    target_entity: u32,
    attacker_id:   u32,
    part_index:    u8,
    ricochet:      bool,
    part_severed:  bool,
    damage:        f32,
    penetration:   f32,
}

Packet_Vessel_State_Sync :: struct #packed {
    entity_id:      u32,
    max_payload_kg: f32,
    cargo_mass_kg:  f32,
    submersion:     f32, // >= 1.0 -> лодка тонет
    floats:         bool,
}

// ============================================================================
// 40..42 ПАКЕТЫ ФИЗИЧЕСКИХ УПРАЖНЕНИЙ
// ============================================================================

Packet_Exercise_Command :: struct #packed {
    kind:  Exercise_Kind,
    start: bool, // true = начать упражнение, false = остановить
}

Packet_Exercise_State :: struct #packed {
    entity_id:  u32,
    kind:       Exercise_Kind,
    active:     bool,
    fatigue:    f32, // [0..1]
    efficiency: f32, // [0.1..1.0] текущий КПД тренировки
}

Packet_Training_Progress :: struct #packed {
    entity_id:         u32,
    max_stamina_gain:  f32,
    total_max_stamina: f32,
    fatigue:           f32,
    branch:            u8,             // Какая ветка навыков выросла
    branch_skill:      f32,
    limb_kind:         Body_Part_Kind, // Какая группа частей тела укрепилась
    limb_delta:        f32,
}


// ============================================================================
// 44..46: АУТЕНТИФИКАЦИЯ И ХЭНДШЕЙК (X25519 + Ed25519 + ChaCha20-Poly1305)
// ============================================================================


Packet_Auth_Challenge :: struct #packed {
    server_eph_pub: [32]u8,
    server_nonce:   [32]u8,
    server_pub:     [32]u8,
    server_sig:     [64]u8,
}

Packet_Auth_Join :: struct #packed {
    sealed_auth: [137]u8,
}

// ============================================================================
// РЕЕСТР ПАКЕТОВ ЯДРА
// ============================================================================

CORE_PACKET_DEFS :: [?]Packet_Def_Meta{
// База (1..14)
    {1, "base:auth_hello",     .Client_To_Server, "base:reliable", Packet_Auth_Hello},
    {2,  "base:spawn",                 .Server_To_Client, "base:reliable",   Packet_Spawn},
    {3,  "base:move",                  .Both,             "base:unreliable", Packet_Move},
    {4,  "base:chat",                  .Both,             "base:reliable",   Packet_Chat},
    {5,  "base:chunk",                 .Server_To_Client, "base:world",      Packet_Chunk},
    {6,  "base:chunk_request",         .Client_To_Server, "base:reliable",   Packet_Need_Chunk},
    {7,  "base:view_radius",           .Client_To_Server, "base:reliable",   Packet_Distance_Of_Max_Visibility_Update},
    {8,  "base:join_accept",           .Server_To_Client, "base:reliable",   Packet_Join_Accept},
    {9,  "base:join_reject",           .Server_To_Client, "base:reliable",   Packet_Join_Reject},
    {10, "base:stats_sync",            .Server_To_Client, "base:reliable",   Packet_Stats_Sync},
    {11, "base:inventory_sync",        .Server_To_Client, "base:reliable",   Packet_Inventory_Sync},
    {12, "base:inventory_slot",        .Server_To_Client, "base:reliable",   Packet_Inventory_Slot_Update},
    {13, "base:select_slot",           .Client_To_Server, "base:reliable",   Packet_Select_Slot},
    {14, "base:inventory_action",      .Client_To_Server, "base:reliable",   Packet_Inventory_Action},

    // 4D-мир и жизненный цикл (15..18)
    {15, "base:chunk_4d",              .Server_To_Client, "base:world",      Packet_Chunk_4D},
    {16, "base:chunk_request_4d",      .Client_To_Server, "base:reliable",   Packet_Need_Chunk_4D},
    {17, "base:client_frame_4d",       .Server_To_Client, "base:ordered",    Packet_Client_Frame_4D},
    {18, "base:despawn",               .Server_To_Client, "base:reliable",   Packet_Despawn},

    // Синхронизация каталогов (19..23)
    {19, "base:item_def_sync",         .Server_To_Client, "base:reliable",   Packet_Item_Def_Sync},
    {20, "base:item_def_name",         .Server_To_Client, "base:reliable",   Packet_Item_Def_Name},
    {21, "base:material_def_sync",     .Server_To_Client, "base:reliable",   Packet_Material_Def_Sync},
    {22, "base:blueprint_def_sync",    .Server_To_Client, "base:reliable",   Packet_Blueprint_Def_Sync},
    {23, "base:catalog_sync_done",     .Server_To_Client, "base:reliable",   Packet_Catalog_Sync_Done},

    // Крафт и таблица статистики (24..27)
    {24, "base:artifice_synthesize",   .Client_To_Server, "base:reliable",   Packet_Artifice_Synthesize},
    {25, "base:artifice_report",       .Server_To_Client, "base:ordered",    Packet_Artifice_Report},
    {26, "base:crafted_instance_sync", .Server_To_Client, "base:reliable",   Packet_Crafted_Instance_Sync},
    {27, "base:character_sheet_sync",  .Server_To_Client, "base:reliable",   Packet_Character_Sheet_Sync},

    // Копание, строительство, двери/люки и сундуки (28..34)
    {28, "base:block_action",          .Client_To_Server, "base:reliable",   Packet_Block_Action},
    {29, "base:block_mining_progress", .Server_To_Client, "base:unreliable", Packet_Block_Mining_Progress},
    {30, "base:block_delta",           .Server_To_Client, "base:ordered",    Packet_Block_Delta},
    {31, "base:block_batch_delta",     .Server_To_Client, "base:ordered",    Packet_Block_Batch_Delta},
    {32, "base:chest_open",            .Server_To_Client, "base:ordered",    Packet_Chest_Open},
    {33, "base:chest_slot",            .Server_To_Client, "base:ordered",    Packet_Chest_Slot_Update},
    {34, "base:chest_action",          .Client_To_Server, "base:reliable",   Packet_Chest_Action},

    // Материя, Тело из частей и непространственная Душа (35..40)
    {35, "base:entity_materia_sync",   .Server_To_Client, "base:reliable",   Packet_Entity_Materia_Sync},
    {36, "base:entity_morphology_sync",.Server_To_Client, "base:reliable",   Packet_Entity_Morphology_Sync},
    {37, "base:soul_state_sync",       .Server_To_Client, "base:reliable",   Packet_Soul_State_Sync},
    {38, "base:soul_action",           .Client_To_Server, "base:reliable",   Packet_Soul_Action},
    {39, "base:body_hit_event",        .Server_To_Client, "base:reliable",   Packet_Body_Hit_Event},
    {40, "base:vessel_state_sync",     .Server_To_Client, "base:unreliable", Packet_Vessel_State_Sync},

    {41, "base:exercise_command",  .Client_To_Server, "base:reliable",   Packet_Exercise_Command},
    {42, "base:exercise_state",    .Server_To_Client, "base:reliable",   Packet_Exercise_State},
    {43, "base:training_progress", .Server_To_Client, "base:unreliable", Packet_Training_Progress},

    {44, "base:auth_challenge", .Server_To_Client, "base:reliable", Packet_Auth_Challenge},
    {45, "base:auth_join",      .Client_To_Server, "base:reliable", Packet_Auth_Join},
}

Core_Packet_Ids :: struct {
    spawn, move, chat, chunk, chunk_request, view_radius:       Packet_Id,
    join_accept, join_reject, stats_sync, inventory_sync:       Packet_Id,
    inventory_slot, select_slot, inventory_action:              Packet_Id,
    chunk_4d, chunk_request_4d, client_frame_4d, despawn:       Packet_Id,
    item_def_sync, item_def_name, material_def_sync:            Packet_Id,
    blueprint_def_sync, catalog_sync_done:                      Packet_Id,
    artifice_synthesize, artifice_report:                       Packet_Id,
    crafted_instance_sync, character_sheet_sync:                Packet_Id,
    block_action, block_mining_progress:                        Packet_Id,
    block_delta, block_batch_delta:                             Packet_Id,
    chest_open, chest_slot, chest_action:                       Packet_Id,
    entity_materia_sync, entity_morphology_sync:                Packet_Id,
    soul_state_sync, soul_action, body_hit_event:               Packet_Id,
    vessel_state_sync:                                          Packet_Id,
    exercise_command, exercise_state, training_progress:        Packet_Id,
    auth_hello, auth_challenge, auth_join:                      Packet_Id,
}

