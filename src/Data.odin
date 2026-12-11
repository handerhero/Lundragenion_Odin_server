package main

import "core:net"
import "../network"
import io "../server_io"
import ck "chunk"
import "ecs"
import inv "inventory"
import "physics"
import "registers"
import "world"
import ct "contracts"
import interact "interacts"
import "craft/artifice"

WORLD_GENERATION_VERSION : u64 : 000001
SERVER_CORE_VERSION      : u64 : 000001
SERVER_PORT              :: 7777
TICK_RATE                :: 60
AUTOSAVE_INTERVAL_TICKS  :: TICK_RATE * 30
STATS_SYNC_INTERVAL      :: 0.25

MAX_PERMISSIBLE_SPEED_BLOCKS :: physics.TERMINAL_VELOCITY * 1.5
SPRINT_SPEED_THRESHOLD       :: (physics.WALK_SPEED + physics.RUN_SPEED) * 0.5
SPRINT_STAMINA_DRAIN         :: f32(14.0)
SPRINT_HUNGER_DRAIN          :: f32(0.18)
SPRINT_HOLD_TIMEOUT          :: 0.25

#assert(size_of(ck.Chunk_Tiles) == io.CHUNK_BLOCK_COUNT * size_of(u16))
#assert(ck.CHUNK_BLOCK_COUNT == io.CHUNK_BLOCK_COUNT)

Move_Verdict_Kind :: enum u8 {
    Ok,
    Out_Of_Bounds,
    Speed_Exceeded,
    No_Stamina,
}

Move_Verdict :: struct {
    kind:         Move_Verdict_Kind,
    is_sprinting: bool,
    dist:         f64,
    horiz_spd: f64,
    vert_up:   f64,
}

Mod_Desc :: struct {
    name:                string,
    assets_dir:          string,
    state:               rawptr,

    on_init:             #type proc(mod_state: rawptr) -> bool,
    on_register_schemas: #type proc(mod_state: rawptr, blocks: ^registers.Blocks_State) -> bool,
    on_register_net:     #type proc(mod_state: rawptr, net_reg: ^io.Net_Registry) -> bool,
    on_post_bake:        #type proc(mod_state: rawptr, view: registers.Blocks_Read_View, blocks: ^registers.Blocks_State) -> bool,
    on_tick:             #type proc(mod_state: rawptr, dt: f64, view: registers.Blocks_Read_View),
    on_pre_exit:         #type proc(mod_state: rawptr),
    on_exit:             #type proc(mod_state: rawptr),
}

Core_Packet_Ids :: struct {
// База (1..14)
    join, spawn, move, chat, chunk, chunk_request, view_radius,
    join_accept, join_reject, stats_sync, inventory_sync,
    inventory_slot, select_slot, inventory_action: io.Packet_Id,

    // 4D и жизненный цикл (15..18)
    chunk_4d, chunk_request_4d, client_frame_4d, despawn: io.Packet_Id,

    // Каталоги (19..23)
    item_def_sync, item_def_name, material_def_sync, blueprint_def_sync, catalog_sync_done: io.Packet_Id,

    // Крафт и статистика (24..27)
    artifice_synthesize, artifice_report, crafted_instance_sync, character_sheet_sync: io.Packet_Id,

    // Блоки, двери, сундуки (28..34)
    block_action, block_mining_progress, block_delta, block_batch_delta,
    chest_open, chest_slot, chest_action: io.Packet_Id,

    // 3 сверхтипа ECS (35..40)
    entity_materia_sync, entity_morphology_sync, soul_state_sync,
    soul_action, body_hit_event, vessel_state_sync: io.Packet_Id,

    // Упражнения и прокачка (41..43)
    exercise_command, exercise_state, training_progress: io.Packet_Id,
}

Server_Init_Flags :: struct {
    mem_inited:        bool,
    artifice_inited:   bool,
    interact_inited:   bool,
    net_reg_inited:    bool,
    net_started:       bool,
    store_inited:      bool,
    ecs_inited:        bool,
    blocks_inited:     bool,
    mods_inited_count: int,
    gen_inited:        bool,
    cascade_inited:    bool,
}

Player :: struct {
    nickname:         string,
    hash_key:         string,
    entity:           ecs.Entity,
    soul_id:          ct.Soul_Id,
    inventory:        inv.Inventory,
    skills:           ct.Branch_Skills,
    activity:         ct.Player_Activity_Stats,
    mining:           interact.Mining_Tracker,
    training:         ct.Training_State, // <-- добавить это поле
    open_chest_valid: bool,
    open_chest_coord: ct.Block_Coord_4D,
    stats_sync_timer: f64,
    stats_dirty:      bool,
    sheet_dirty:      bool,
    soul_dirty:       bool,
    profile_dirty:    bool,
    is_running:       bool,
    run_drain_timer:  f64,
}

Server_State :: struct {
    init_flags:       Server_Init_Flags,

    blocks_cfg:       registers.Blocks_Init_Config,
    blocks_defs_path: string,
    packets_pal_path: string,
    mods_root_dir:    string,

    // Реестры блоков + gameplay-таблицы (копание, двери/люки, сундуки)
    blocks:           registers.Blocks_State,
    blocks_view:      registers.Blocks_Read_View,
    gp_dig:           [dynamic]ct.Dig_Props,
    gp_active:        [dynamic]ct.Active_Block_Props,
    gp_extended:      [dynamic]ct.Extended_Block_Props,
    gp_view:          ct.Block_Gameplay_View,

    // Каталоги предметов, скрафченных экземпляров и чертежей
    item_defs:         [dynamic]ct.Item_Def,
    crafted_instances: [dynamic]ct.Crafted_Instance_Def,
    blueprints:        [dynamic]ct.Craft_Blueprint_Def,
    item_view:         ct.Item_Read_View,

    // Подсистемы крафта и взаимодействия с миром
    artifice_state:   artifice.State,
    ext_store:        interact.Extended_Store,

    // Сеть
    net_reg:          io.Net_Registry,
    net_ids:          Core_Packet_Ids,
    net_channels:     [dynamic]network.Channel_Config,
    wire_scratch:     [dynamic]byte,

    // Моды
    mods:             [dynamic]Mod_Desc,
    mod_asset_dirs:   [dynamic]string,

    // Мир и ECS
    spawn_point:      world.Quant_Pos,
    conn:             network.Server,
    inbox:            network.Inbox,
    outbox:           network.Outbox,
    store:            ck.Chunk_Store,
    level:            world.Chunk_Cache,
    gen:              world.WorldGenParams,
    players:          map[net.Endpoint]Player,
    entities:         ecs.World,
    tick_counter:     u64,
}
