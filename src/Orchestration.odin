package main

import "core:fmt"
import "core:math"
import "core:net"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import "../network"
import io "../server_io"
import ck "chunk"
import "ecs"
import inv "inventory"
import "physics"
import prof "profiles"
import "registers"
import "world"
import ct "contracts"
import interact "interacts"
import "craft/artifice"


@(private = "file")
resolve_core_packet_ids :: proc(r: ^io.Net_Registry, ids: ^Core_Packet_Ids) -> bool {
    get :: proc(r: ^io.Net_Registry, name: string, out: ^io.Packet_Id) -> bool {
        pid, ok := io.op_packet_lookup(r, name)
        if ok do out^ = pid
        return ok
    }
    return get(r, "base:join",                   &ids.join) &&
    get(r, "base:spawn",                  &ids.spawn) &&
    get(r, "base:move",                   &ids.move) &&
    get(r, "base:chat",                   &ids.chat) &&
    get(r, "base:chunk",                  &ids.chunk) &&
    get(r, "base:chunk_request",          &ids.chunk_request) &&
    get(r, "base:view_radius",            &ids.view_radius) &&
    get(r, "base:join_accept",            &ids.join_accept) &&
    get(r, "base:join_reject",            &ids.join_reject) &&
    get(r, "base:stats_sync",             &ids.stats_sync) &&
    get(r, "base:inventory_sync",         &ids.inventory_sync) &&
    get(r, "base:inventory_slot",         &ids.inventory_slot) &&
    get(r, "base:select_slot",            &ids.select_slot) &&
    get(r, "base:inventory_action",       &ids.inventory_action) &&
    get(r, "base:chunk_4d",               &ids.chunk_4d) &&
    get(r, "base:chunk_request_4d",       &ids.chunk_request_4d) &&
    get(r, "base:client_frame_4d",        &ids.client_frame_4d) &&
    get(r, "base:despawn",                &ids.despawn) &&
    get(r, "base:item_def_sync",          &ids.item_def_sync) &&
    get(r, "base:item_def_name",          &ids.item_def_name) &&
    get(r, "base:material_def_sync",      &ids.material_def_sync) &&
    get(r, "base:blueprint_def_sync",     &ids.blueprint_def_sync) &&
    get(r, "base:catalog_sync_done",      &ids.catalog_sync_done) &&
    get(r, "base:artifice_synthesize",    &ids.artifice_synthesize) &&
    get(r, "base:artifice_report",        &ids.artifice_report) &&
    get(r, "base:crafted_instance_sync",  &ids.crafted_instance_sync) &&
    get(r, "base:character_sheet_sync",   &ids.character_sheet_sync) &&
    get(r, "base:block_action",           &ids.block_action) &&
    get(r, "base:block_mining_progress",  &ids.block_mining_progress) &&
    get(r, "base:block_delta",            &ids.block_delta) &&
    get(r, "base:block_batch_delta",      &ids.block_batch_delta) &&
    get(r, "base:chest_open",             &ids.chest_open) &&
    get(r, "base:chest_slot",             &ids.chest_slot) &&
    get(r, "base:chest_action",           &ids.chest_action) &&
    get(r, "base:entity_materia_sync",    &ids.entity_materia_sync) &&
    get(r, "base:entity_morphology_sync", &ids.entity_morphology_sync) &&
    get(r, "base:soul_state_sync",        &ids.soul_state_sync) &&
    get(r, "base:soul_action",            &ids.soul_action) &&
    get(r, "base:body_hit_event",         &ids.body_hit_event) &&
    get(r, "base:vessel_state_sync",      &ids.vessel_state_sync) &&
    get(r, "base:exercise_command",       &ids.exercise_command) &&
    get(r, "base:exercise_state",         &ids.exercise_state) &&
    get(r, "base:training_progress",      &ids.training_progress)
}

register_builtin_mods :: proc(s: ^Server_State) {
    _ = s
}

@(private = "file")
is_air_at :: proc(store: ^ck.Chunk_Store, bx, by, bz, bw: i64, cache: ^world.Chunk_Cache) -> bool {
    _ = bw
    coord := ck.Chunk_Coord{
        i32(bx >> world.CHUNK_SHIFT),
        i32(by >> world.CHUNK_SHIFT),
        i32(bz >> world.CHUNK_SHIFT),
        0,
    }
    if coord.y < world.WORLD_MIN_CHUNK_Y do return false
    if coord.y > world.WORLD_MAX_CHUNK_Y do return true

    hdr: ^ck.Chunk_Header
    if cache.valid && cache.coord == coord {
        hdr = cache.hdr
    } else {
        hdr = ck.chunk_find(store, coord)
        cache.coord, cache.hdr, cache.valid = coord, hdr, true
    }
    if hdr == nil do return false
    return ck.chunk_get_block(
    hdr,
    int(bx & world.CHUNK_MASK),
    int(by & world.CHUNK_MASK),
    int(bz & world.CHUNK_MASK),
    ) == 0
}

@(private = "file")
try_spawn_at_xz :: proc(store: ^ck.Chunk_Store, gen: ^world.WorldGenParams, view: registers.Blocks_Read_View, bx, bz, bw: i64) -> (world.Quant_Pos, bool) {
    cx := bx >> world.CHUNK_SHIFT
    cz := bz >> world.CHUNK_SHIFT
    cw := bw >> world.CHUNK_SHIFT

    heights: [ck.CHUNK_EDGE * ck.CHUNK_EDGE]f32
    world.cascade_chunk_heights(gen.cascade, cx, cz, &heights)
    est_h := heights[int(bx & world.CHUNK_MASK) + int(bz & world.CHUNK_MASK) * ck.CHUNK_EDGE]
    if est_h < 1.0 do return {}, false

    est_surface_y := i64(gen.sea_level) + i64(math.round(est_h))
    center_cy := i32(est_surface_y >> world.CHUNK_SHIFT)

    for cy := center_cy + 1; cy >= center_cy - 1; cy -= 1 {
        coord := ck.Chunk_Coord{i32(cx), cy, i32(cz), i32(cw)}
        if ck.chunk_find(store, coord) == nil {
            world.chunk_load_or_generate(store, coord, gen, world.WORLD_SAVE_DIR)
        }
    }

    cache: world.Chunk_Cache
    phys_cache: physics.Chunk_Cache
    top_y := min(est_surface_y + 16, i64(center_cy + 1) * world.CHUNK_EDGE_BLOCKS + world.CHUNK_MASK)
    bot_y := max(i64(gen.sea_level), max(est_surface_y - 16, i64(center_cy - 1) * world.CHUNK_EDGE_BLOCKS))

    for by := top_y; by >= bot_y; by -= 1 {
        if world.solid_at(store, view, bx, by, bz, bw, &cache) {
            feet_y := by + 1
            if feet_y > i64(gen.sea_level) &&
            is_air_at(store, bx, feet_y, bz, bw, &cache) &&
            is_air_at(store, bx, feet_y + 1, bz, bw, &cache) {
                spawn_q := op_calc_spawn_quant(bx, feet_y, bz)
                test_body := physics.Body{
                    pos  = spawn_q,
                    size = physics.Human_aabb,
                }
                if !physics.body_overlaps_solid(&test_body, store, view, &phys_cache) {
                    return spawn_q, true
                }
            }
        }
    }
    return {}, false
}

@(private = "file")
try_spawn_in_segment :: proc(store: ^ck.Chunk_Store, gen: ^world.WorldGenParams, view: registers.Blocks_Read_View, seg_x, seg_z, bw: i64) -> (world.Quant_Pos, bool) {
    offsets := [?][2]i64{{0, 0}, {32, 0}, {0, 32}, {-32, 0}, {0, -32}, {64, 64}, {-64, -64}}
    base_bx := seg_x * world.WORLD_SEGMENT_EDGE + world.WORLD_SEGMENT_EDGE / 2 + 16
    base_bz := seg_z * world.WORLD_SEGMENT_EDGE + world.WORLD_SEGMENT_EDGE / 2 + 16

    for off in offsets {
        if q, ok := try_spawn_at_xz(store, gen, view, base_bx + off[0], base_bz + off[1], bw); ok do return q, true
    }

    seg_x0 := seg_x * world.WORLD_SEGMENT_EDGE + 16
    seg_z0 := seg_z * world.WORLD_SEGMENT_EDGE + 16
    for dz: i64 = 128; dz < world.WORLD_SEGMENT_EDGE; dz += 256 {
        for dx: i64 = 128; dx < world.WORLD_SEGMENT_EDGE; dx += 256 {
            if q, ok := try_spawn_at_xz(store, gen, view, seg_x0 + dx, seg_z0 + dz, bw); ok do return q, true
        }
    }
    return {}, false
}

find_safe_spawn_point :: proc(store: ^ck.Chunk_Store, gen: ^world.WorldGenParams, view: registers.Blocks_Read_View) -> (world.Quant_Pos, bool) {
    if gen.cascade == nil {
        return world.Quant_Pos{16 * world.QUANTS_PER_BLOCK, 1 * world.QUANTS_PER_BLOCK, 16 * world.QUANTS_PER_BLOCK, 0}, false
    }

    bw: i64 = 0

    candidates: [16][2]i64
    cand_count := world.world_pick_spawn_segments(gen.cascade.geo_map, gen.sea_level, candidates[:], gen.planet)
    for ci in 0 ..< cand_count {
        if q, ok := try_spawn_in_segment(store, gen, view, candidates[ci][0], candidates[ci][1], bw); ok do return q, true
    }

    map_pts: [16][2]i64
    map_count := world.world_find_spawn_from_map(gen.cascade.geo_map, 0, 0, map_pts[:])
    for i in 0 ..< map_count {
        bx, bz := map_pts[i][0], map_pts[i][1]
        if q, ok := try_spawn_at_xz(store, gen, view, bx, bz, bw); ok do return q, true
        seg_x, seg_z := world.octa_block_to_segment(bx, bz)
        if q, ok := try_spawn_in_segment(store, gen, view, seg_x, seg_z, bw); ok do return q, true
    }

    nearest: [16][2]i64
    near_count := world.world_find_nearest_land_segments(gen.cascade.geo_map, 0, 0, nearest[:])
    for ci in 0 ..< near_count {
        if q, ok := try_spawn_in_segment(store, gen, view, nearest[ci][0], nearest[ci][1], bw); ok do return q, true
    }

    return op_fallback_spawn_quant(), false
}

@(private = "file")
build_gen_block_palette :: proc(bs: ^registers.Blocks_State) -> world.Gen_Block_Palette {
    pick :: proc(bs: ^registers.Blocks_State, fallback: ck.Block, names: ..string) -> ck.Block {
        for n in names {
            if id, ok := registers.id_lookup(&bs.blocks.ids, n); ok do return id
        }
        return fallback
    }
    ids := bs.core_ids
    return world.Gen_Block_Palette{
        air        = ids.air,
        stone      = ids.stone,
        dirt       = ids.dirt,
        grass      = ids.grass,
        sand       = ids.sand,
        snow       = ids.snow,
        water      = ids.water,
        ice        = pick(bs, ids.water, "base:ice"),
        log        = pick(bs, ids.stone, "base:oak_log", "base:log"),
        leaves     = pick(bs, ids.grass, "base:oak_leaves", "base:leaves"),
        tall_grass = pick(bs, 0, "base:tall_grass"),
        granite    = pick(bs, ids.stone, "base:granite"),
        limestone  = pick(bs, ids.stone, "base:limestone"),
        sandstone  = pick(bs, ids.stone, "base:sandstone"),
        shale      = pick(bs, ids.stone, "base:shale"),
        basalt     = pick(bs, ids.stone, "base:basalt"),
        gravel     = pick(bs, ids.stone, "base:gravel"),
        iron_ore   = pick(bs, 0, "base:iron_ore",   "base:hematite"),
        coal_ore   = pick(bs, 0, "base:coal_ore",   "base:coal"),
        copper_ore = pick(bs, 0, "base:copper_ore", "base:chalcopyrite"),
        gold_ore   = pick(bs, 0, "base:gold_ore"),
        sulfur_ore = pick(bs, 0, "base:sulfur_ore", "base:sulfur"),
    }
}

world_generate :: proc(s: ^Server_State) -> bool {
    fmt.println("[server] Инициализация генератора мира...")
    res_ensure_dir(world.WORLD_SAVE_DIR)

    s.gen.blocks = build_gen_block_palette(&s.blocks)

    if !world.world_gen_init(
    &s.gen,
    world.WORLD_GEN_SO_PATH,
    world.WORLD_GEN_NODE_TREE,
    world.WORLD_GEN_SEED,
    world.WORLD_GEN_FREQUENCY,
    world.WORLD_GEN_BASE_HEIGHT,
    world.WORLD_GEN_HEIGHT_AMP,
    ) {
        fmt.eprintln("[server] КРИТИЧЕСКАЯ ОШИБКА: Не удалось запустить FastNoise2.")
        return false
    }
    s.init_flags.gen_inited = true

    if !world.world_cascade_setup(&s.gen, world.WORLD_GEN_SO_PATH, world.WORLD_GEN_SEED, world.WORLD_SEA_LEVEL) {
        fmt.eprintln("[server] КРИТИЧЕСКАЯ ОШИБКА: Не удалось настроить каскадную генерацию.")
        return false
    }
    s.init_flags.cascade_inited = true

    spawn_q, found := find_safe_spawn_point(&s.store, &s.gen, s.blocks_view)
    s.spawn_point = spawn_q
    if !found do fmt.eprintln("[server] ВНИМАНИЕ: суша для спавна не найдена, использован fallback")

    spawn_bx := spawn_q[0] >> world.QUANT_SHIFT
    spawn_by := spawn_q[1] >> world.QUANT_SHIFT
    spawn_bz := spawn_q[2] >> world.QUANT_SHIFT
    spawn_bw := spawn_q[3] >> world.QUANT_SHIFT
    fmt.printfln("[server] мировой спавн: (%d, %d, %d, %d)", spawn_bx, spawn_by, spawn_bz, spawn_bw)

    world.world_export_planet_maps(s.gen.cascade.geo_map, s.gen.sea_level, world.WORLD_SAVE_DIR, spawn_bx, spawn_bz, s.gen.planet, s.gen.cascade.rivers)

    scx := i32(spawn_bx >> world.CHUNK_SHIFT)
    scy := i32(spawn_by >> world.CHUNK_SHIFT)
    scz := i32(spawn_bz >> world.CHUNK_SHIFT)

    fmt.println("[server] Генерация стартовых чанков вокруг спавна...")
    radius := i32(world.WORLD_SPAWN_RADIUS_XZ)
    for cx in scx - radius ..= scx + radius {
        for cz in scz - radius ..= scz + radius {
            for cy in scy - 2 ..= scy + 2 {
                world.chunk_load_or_generate(&s.store, ck.Chunk_Coord{cx, cy, cz, 0}, &s.gen, world.WORLD_SAVE_DIR)
            }
        }
    }
    world.chunk_store_save_all(&s.store, world.WORLD_SAVE_DIR)
    return true
}

@(private = "file")
server_init_blocks_and_mods :: proc(s: ^Server_State) -> bool {
    if !registers.blocks_init(&s.blocks, s.blocks_cfg) {
        fmt.eprintln("[server] Не удалось инициализировать реестр блоков.")
        return false
    }
    s.init_flags.blocks_inited = true

    registers.component_register(&s.blocks.blocks.props, ct.Dig_Props,            "base:dig",      "dig")
    registers.component_register(&s.blocks.blocks.props, ct.Active_Block_Props,   "base:active",   "active")
    registers.component_register(&s.blocks.blocks.props, ct.Extended_Block_Props, "base:extended", "extended")

    for &m in s.mods {
        if m.on_init != nil {
            if !m.on_init(m.state) {
                fmt.eprintfln("[mods] Ошибка on_init в моде %q", m.name)
                return false
            }
        }
        s.init_flags.mods_inited_count += 1
    }

    for &m in s.mods {
        if m.on_register_schemas != nil {
            if !m.on_register_schemas(m.state, &s.blocks) {
                fmt.eprintfln("[mods] Ошибка on_register_schemas в моде %q", m.name)
                return false
            }
        }
    }

    defined_ids: registers.Id_Set
    defer registers.mem_id_set_destroy(&defined_ids)

    if res_path_exists(s.blocks_defs_path) {
        n, ok := registers.sjson_load_path(&s.blocks.blocks, &s.blocks.tags, s.blocks_defs_path, &defined_ids)
        if !ok do return false
        fmt.printfln("[registers] базовые блоки (%s): %d", s.blocks_defs_path, n)
    }

    for &m in s.mods {
        if len(m.assets_dir) > 0 && res_path_exists(m.assets_dir) {
            n, ok := registers.sjson_load_path(&s.blocks.blocks, &s.blocks.tags, m.assets_dir, &defined_ids)
            if !ok {
                fmt.eprintfln("[mods] Ошибка загрузки ассетов мода %q из %s", m.name, m.assets_dir)
                return false
            }
            fmt.printfln("[mods] мод %q: загружено блоков %d", m.name, n)
        }
    }

    res_discover_mod_block_dirs(s.mods_root_dir, &s.mod_asset_dirs)
    op_sort_strings(s.mod_asset_dirs[:])
    for dir in s.mod_asset_dirs {
        n, ok := registers.sjson_load_path(&s.blocks.blocks, &s.blocks.tags, dir, &defined_ids)
        if !ok {
            fmt.eprintfln("[mods] Ошибка загрузки data-мода из %s", dir)
            return false
        }
        fmt.printfln("[mods] data-пак (%s): загружено блоков %d", dir, n)
    }

    if !registers.registry_bake(&s.blocks.blocks) do return false



    total_blocks := registers.id_count(&s.blocks.blocks.ids)

    if !server_mem_resize_gameplay_tables(s, total_blocks) do return false
    op_bake_gameplay_tables(&s.blocks, s.gp_dig[:], s.gp_active[:], s.gp_extended[:])

    if !registers.mem_hot_blocks_resize(&s.blocks, total_blocks) do return false
    registers.op_hot_blocks_fill(&s.blocks)
    s.blocks_view = registers.blocks_read_view(&s.blocks)

    for &m in s.mods {
        if m.on_post_bake != nil {
            if !m.on_post_bake(m.state, s.blocks_view, &s.blocks) {
                fmt.eprintfln("[mods] Ошибка on_post_bake в моде %q", m.name)
                return false
            }
        }
    }

    return true
}


@(private = "file")
server_init_network :: proc(s: ^Server_State) -> bool {
    chunk_hooks := io.Chunk_Codec_Hooks{
        max_encoded_bytes = ck.CODEC_MAX_ENCODED,
        alloc_scratch     = proc() -> rawptr { return new(ck.Chunk_Codec_Scratch) },
        free_scratch      = proc(ptr: rawptr) { free(ptr) },
        encode_blocks     = proc(blocks: []u16, dst: []u8, sc: rawptr) -> (int, bool) {
            enc, ok := ck.chunk_encode_blocks(blocks, dst, (^ck.Chunk_Codec_Scratch)(sc))
            return len(enc), ok
        },
        decode_blocks     = proc(src: []u8, dst: []u16) -> bool {
            return ck.chunk_decode_blocks(src, dst)
        },
    }

    if !io.net_registry_init(&s.net_reg, chunk_hooks, s.packets_pal_path) {
        fmt.eprintln("[server] Не удалось инициализировать реестр пакетов.")
        return false
    }
    s.init_flags.net_reg_inited = true

    for &m in s.mods {
        if m.on_register_net != nil {
            if !m.on_register_net(m.state, &s.net_reg) {
                fmt.eprintfln("[mods] Ошибка on_register_net в моде %q", m.name)
                return false
            }
        }
    }

    if !resolve_core_packet_ids(&s.net_reg, &s.net_ids) {
        fmt.eprintln("[server] Не найдены базовые Packet_Id в Net_Registry.")
        return false
    }

    server_mem_sync_net_channels(s)
    ok: bool
    s.conn, ok = network.start_server(SERVER_PORT, network.Net_Config{channels = s.net_channels[:]})
    if !ok {
        fmt.eprintln("[server] Не удалось открыть UDP-порт", SERVER_PORT)
        return false
    }
    s.init_flags.net_started = true
    return true
}

server_init :: proc(s: ^Server_State) -> bool {
    if s == nil do return false

    if !server_mem_init(s) {
        server_exit(s)
        return false
    }

    prof.profiles_init_dir(world.WORLD_SAVE_DIR)

    ck.chunk_store_init(&s.store)
    s.init_flags.store_inited = true

    ecs.world_init(&s.entities)
    s.init_flags.ecs_inited = true

    if !artifice.init(&s.artifice_state) {
        server_exit(s)
        return false
    }
    s.init_flags.artifice_inited = true

    if !interact.ext_store_init(&s.ext_store) {
        server_exit(s)
        return false
    }
    s.init_flags.interact_inited = true


    if !server_init_blocks_and_mods(s) {
        server_exit(s)
        return false
    }

    if !server_init_network(s) {
        server_exit(s)
        return false
    }

    if !world_generate(s) {
        server_exit(s)
        return false
    }

    return true
}

server_pre_exit :: proc(s: ^Server_State) {
    if s == nil do return

    if s.init_flags.net_started {
        network.server_stop(&s.conn)
        s.init_flags.net_started = false
    }

    for i := s.init_flags.mods_inited_count - 1; i >= 0; i -= 1 {
        if s.mods[i].on_pre_exit != nil {
            s.mods[i].on_pre_exit(s.mods[i].state)
        }
    }

    if s.init_flags.mem_inited && s.init_flags.ecs_inited {
        save_all_players(s, only_dirty = false)
    }
    if s.init_flags.store_inited {
        world.chunk_store_save_all(&s.store, world.WORLD_SAVE_DIR)
    }
    if s.init_flags.blocks_inited {
        registers.blocks_pre_exit(&s.blocks, s.blocks_cfg)
    }
    if s.init_flags.net_reg_inited {
        io.net_registry_save_palette(&s.net_reg, s.packets_pal_path)
    }
}

server_exit :: proc(s: ^Server_State) {
    if s == nil do return

    if s.init_flags.cascade_inited {
        world.world_cascade_shutdown(&s.gen)
        s.init_flags.cascade_inited = false
    }
    if s.init_flags.gen_inited {
        world.world_gen_shutdown(&s.gen)
        s.init_flags.gen_inited = false
    }

    if s.init_flags.net_started {
        network.server_stop(&s.conn)
        s.init_flags.net_started = false
    }
    network.inbox_destroy(&s.inbox)
    network.outbox_destroy(&s.outbox)
    if s.init_flags.net_reg_inited {
        io.net_registry_exit(&s.net_reg)
        s.init_flags.net_reg_inited = false
    }

    for i := s.init_flags.mods_inited_count - 1; i >= 0; i -= 1 {
        if s.mods[i].on_exit != nil {
            s.mods[i].on_exit(s.mods[i].state)
        }
    }
    s.init_flags.mods_inited_count = 0

    if s.init_flags.blocks_inited {
        registers.blocks_exit(&s.blocks)
        s.init_flags.blocks_inited = false
    }
    if s.init_flags.ecs_inited {
        ecs.world_destroy(&s.entities)
        s.init_flags.ecs_inited = false
    }
    if s.init_flags.store_inited {
        ck.chunk_store_destroy(&s.store)
        s.init_flags.store_inited = false
    }

    if s.init_flags.interact_inited {
        interact.ext_store_exit(&s.ext_store)
        s.init_flags.interact_inited = false
    }
    if s.init_flags.artifice_inited {
        artifice.exit(&s.artifice_state)
        s.init_flags.artifice_inited = false
    }

    if s.init_flags.mem_inited {
        server_mem_exit(s)
    }
}

@(private = "file")
send_pkt :: proc(
s: ^Server_State,
ep: net.Endpoint,
pid: io.Packet_Id,
pkt: $T,
encode_fn: proc(buf: ^[dynamic]byte, p: T, ctx: ^io.Codec_Context) -> bool,
) {
    if wire, ch, ok := io.packet_pack(&s.net_reg, &s.wire_scratch, pid, pkt, encode_fn); ok {
        network.outbox_to(&s.outbox, ep, ch, wire)
    }
}

@(private = "file")
server_reply_cb :: proc(ctx: rawptr, ep: net.Endpoint, ch: u8, raw_wire: []byte) {
    network.outbox_to((^network.Outbox)(ctx), ep, ch, raw_wire)
}

rollback_client_position :: proc(s: ^Server_State, ep: net.Endpoint, e: ecs.Entity, q: world.Quant_Pos) {
    send_pkt(s, ep, s.net_ids.move, io.Packet_Move{
        entity_id = u32(e),
        pos       = q,
    }, io.encode_Packet_Move)
}

// 1. Отправка каталогов и таблицы статов клиенту при входе (в конце handle_client_join)
sync_catalogs_to_client :: proc(s: ^Server_State, ep: net.Endpoint) {
    for it in s.item_defs {
        if it.id == 0 do continue
        send_pkt(s, ep, s.net_ids.item_def_sync, io.Packet_Item_Def_Sync{
            id                   = it.id,
            max_stack            = it.max_stack,
            slot_tags            = transmute(u32)it.slot_tags,
            material_id          = u32(it.material_id),
            place_block          = u16(it.place_block),
            dig_power            = it.dig_power,
            dig_tier             = it.dig_tier,
            backpack_slots       = it.backpack_slots,
            artifact_slots_bonus = it.artifact_slots_bonus,
            base_phenomena       = it.base_phenomena,
        }, io.encode_Packet_Item_Def_Sync)
        send_pkt(s, ep, s.net_ids.item_def_name, io.Packet_Item_Def_Name{
            id = it.id, name = it.name,
        }, io.encode_Packet_Item_Def_Name)
    }

    for i in 0 ..< s.artifice_state.catalog_count {
        m := s.artifice_state.catalog[i]
        send_pkt(s, ep, s.net_ids.material_def_sync, io.Packet_Material_Def_Sync{
            id = u32(m.id), name = m.name, raw = m.raw,
        }, io.encode_Packet_Material_Def_Sync)
    }

    for bp in s.blueprints {
        tmp := make([]io.Wire_Blueprint_Ingredient, len(bp.ingredients), context.temp_allocator)
        for g, gi in bp.ingredients do tmp[gi] = {g.item_id, g.count}
        send_pkt(s, ep, s.net_ids.blueprint_def_sync, io.Packet_Blueprint_Def_Sync{
            id             = bp.id,
            min_depth      = bp.min_depth,
            result_item_id = bp.result_item_id,
            result_count   = bp.result_count,
            name           = bp.name,
            ingredients    = tmp,
        }, io.encode_Packet_Blueprint_Def_Sync)
    }

    send_pkt(s, ep, s.net_ids.catalog_sync_done, io.Packet_Catalog_Sync_Done{
        total_items      = u32(len(s.item_defs)),
        total_materials  = u32(s.artifice_state.catalog_count),
        total_blueprints = u32(len(s.blueprints)),
    }, io.encode_Packet_Catalog_Sync_Done)
}

// 2. Крафт и предпросмотр (Artifice)
handle_artifice_synthesize :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Artifice_Synthesize) {
    pl, ok := &s.players[ep]
    if !ok do return

    comps: [ct.INVENTORY_CRAFT_INPUT_SLOTS]ct.Component_Input
    n := inv.inventory_collect_craft_inputs(&pl.inventory, s.item_view, comps[:])
    if n == 0 do return

    req := ct.Synthesis_Request{
        depth      = p.depth,
        skills     = pl.skills,
        components = comps[:n],
    }
    report: ct.Synthesis_Report
    if !artifice.run(&s.artifice_state, req, &report) do return

    result_slot: ct.Item_Slot
    if !p.preview_only {
        inv.inventory_consume_craft_inputs(&pl.inventory, 1)
        pl.activity.crafts_total += 1

        if report.outcome == .Slag_Breakdown {
            pl.activity.crafts_slag += 1
        } else {
            if report.outcome == .Pure_Collapse do pl.activity.crafts_pure += 1
            else do pl.activity.crafts_flawed += 1

            base_id := p.target_item_id if p.target_item_id != 0 else u16(1)
            inst := ct.Crafted_Instance_Def{
                base_item_id   = base_id,
                depth          = p.depth,
                outcome        = report.outcome,
                max_durability = 250,
                dig_power_mult = 1.0 + report.phenomena[ct.Phenomenon_Kind.Armor_Cleaving] * 0.01,
                phenomena      = report.phenomena,
            }
            if meta_id, m_ok := server_mem_push_crafted_instance(s, inst); m_ok {
                send_pkt(s, ep, s.net_ids.crafted_instance_sync, io.Packet_Crafted_Instance_Sync{
                    instance_id    = meta_id,
                    base_item_id   = inst.base_item_id,
                    depth          = inst.depth,
                    outcome        = inst.outcome,
                    max_durability = inst.max_durability,
                    dig_power_mult = inst.dig_power_mult,
                    phenomena      = inst.phenomena,
                }, io.encode_Packet_Crafted_Instance_Sync)

                inv.inventory_add_item(&pl.inventory, base_id, 1, inst.max_durability, meta_id, 1, s.item_view)
                result_slot = {item_id = base_id, count = 1, durability = inst.max_durability, meta = meta_id}
            }
        }

        // Синхронизируем очищенные слоты тигля и весь инвентарь
        send_pkt(s, ep, s.net_ids.inventory_sync, io.Packet_Inventory_Sync{
            selected_slot = pl.inventory.selected_slot,
            slots         = pl.inventory.slots,
        }, io.encode_Packet_Inventory_Sync)
        pl.sheet_dirty   = true
        pl.profile_dirty = true
    }

    pl.inventory.craft_dirty = false
    send_pkt(s, ep, s.net_ids.artifice_report, op_artifice_report_to_net(report, p.preview_only, result_slot), io.encode_Packet_Artifice_Report)
}

// 3. Копание, строительство, двери, люки и открытие сундуков
handle_block_action :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Block_Action) {
    pl, ok := &s.players[ep]
    if !ok do return

    player_size := [4]i64{
        physics.Human_aabb.x,
        physics.Human_aabb.y,
        physics.Human_aabb.z,
        physics.Human_aabb.w,
    }

    pos, pos_ok := physics.get_entity_position(&s.entities, pl.entity)
    if !pos_ok do return
    eye := op_eye_quant_pos(pos, physics.EYE_HEIGHT)
    coord := op_wire_to_coord(p.coord)

    st, _ := ecs.get_entity_stats(&s.entities, pl.entity)
    sheet := inv.inventory_compute_stat_sheet(&pl.inventory, st, s.item_view)

    out: interact.Interact_Outcome
    switch p.action {
    case .Mine_Tick:
        out = interact.interact_mine_step(
        &s.store, &s.ext_store, s.blocks_view, s.gp_view,
        &pl.mining, coord, eye, sheet.dig_power, sheet.dig_tier, clamp(p.dt, 0.001, 0.25),
        )
    case .Place:
        held_slot, held_def, has_held := inv.inventory_get_active_hand_item(&pl.inventory, s.item_view)
        if !has_held || held_def.place_block == 0 do return
        _ = held_slot
        out = interact.interact_place_block(
        &s.store, &s.ext_store, s.blocks_view, s.gp_view,
        coord, p.face, held_def.place_block, pos, eye, player_size,
        )
    case .Activate:
        out = interact.interact_activate_block(
        &s.store, &s.ext_store, s.blocks_view, s.gp_view,
        coord, pos, eye, player_size,
        )
    }

    switch out.kind {
    case .Mining_Progress:
        send_pkt(s, ep, s.net_ids.block_mining_progress, io.Packet_Block_Mining_Progress{
            entity_id = u32(pl.entity),
            coord     = p.coord,
            progress  = out.mining_progress,
            active    = true,
        }, io.encode_Packet_Block_Mining_Progress)

    case .Block_Broken, .Block_Placed, .Active_Toggled:
        if out.kind == .Block_Broken {
            pl.activity.blocks_mined += 1
            if out.drop_item_id != 0 {
                inv.inventory_add_item(&pl.inventory, out.drop_item_id, out.drop_count, 0, 0, inv.DEFAULT_MAX_STACK, s.item_view)
            }
            for i in 0 ..< out.extra_drop_count {
                es := out.extra_drops[i]
                inv.inventory_add_item(&pl.inventory, es.item_id, es.count, es.durability, es.meta, inv.DEFAULT_MAX_STACK, s.item_view)
            }
        } else if out.kind == .Block_Placed && out.consume_held_item {
            pl.activity.blocks_placed += 1
            if int(pl.inventory.selected_slot) < ct.INVENTORY_HOTBAR_SLOTS {
                inv.inventory_remove_from_slot(&pl.inventory, int(pl.inventory.selected_slot), 1)
                send_pkt(s, ep, s.net_ids.inventory_slot, io.Packet_Inventory_Slot_Update{
                    slot = u16(pl.inventory.selected_slot),
                    item = pl.inventory.slots[pl.inventory.selected_slot],
                }, io.encode_Packet_Inventory_Slot_Update)
            }
        }

        if out.changed_count == 1 {
            c := out.changed_coords[0]
            ch := ck.chunk_find(&s.store, ck.Chunk_Coord{i32(c.x >> world.CHUNK_SHIFT), i32(c.y >> world.CHUNK_SHIFT), i32(c.z >> world.CHUNK_SHIFT), i32(c.w >> world.CHUNK_SHIFT)})
            nb := ck.chunk_get_block(ch, int(c.x & world.CHUNK_MASK), int(c.y & world.CHUNK_MASK), int(c.z & world.CHUNK_MASK)) if ch != nil else 0
            pkt := io.Packet_Block_Delta{coord = op_coord_to_wire(c), new_block = u16(nb)}
            for other_ep, _ in s.players do send_pkt(s, other_ep, s.net_ids.block_delta, pkt, io.encode_Packet_Block_Delta)
        } else if out.changed_count > 1 {
            deltas := make([]io.Wire_Block_Delta, out.changed_count, context.temp_allocator)
            for i in 0 ..< out.changed_count {
                c := out.changed_coords[i]
                ch := ck.chunk_find(&s.store, ck.Chunk_Coord{i32(c.x >> world.CHUNK_SHIFT), i32(c.y >> world.CHUNK_SHIFT), i32(c.z >> world.CHUNK_SHIFT), i32(c.w >> world.CHUNK_SHIFT)})
                nb := ck.chunk_get_block(ch, int(c.x & world.CHUNK_MASK), int(c.y & world.CHUNK_MASK), int(c.z & world.CHUNK_MASK)) if ch != nil else 0
                deltas[i] = {coord = op_coord_to_wire(c), new_block = u16(nb)}
            }
            pkt := io.Packet_Block_Batch_Delta{deltas = deltas}
            for other_ep, _ in s.players do send_pkt(s, other_ep, s.net_ids.block_batch_delta, pkt, io.encode_Packet_Block_Batch_Delta)
        }

        if out.drop_item_id != 0 || out.extra_drop_count > 0 {
            send_pkt(s, ep, s.net_ids.inventory_sync, io.Packet_Inventory_Sync{
                selected_slot = pl.inventory.selected_slot,
                slots         = pl.inventory.slots,
            }, io.encode_Packet_Inventory_Sync)
        }
        pl.sheet_dirty   = true
        pl.profile_dirty = true

    case .Open_Extended_UI:
        if rec, has := interact.ext_store_get(&s.ext_store, out.open_coord); has {
            pl.open_chest_valid = true
            pl.open_chest_coord = out.open_coord
            total_slots := ct.EXTENDED_BANK_SLOTS * (2 if rec.is_paired else 1)
            buf := make([]io.Item_Slot, total_slots, context.temp_allocator)
            copy(buf[:ct.EXTENDED_BANK_SLOTS], rec.bank[:])
            if rec.is_paired {
                if p_rec, p_has := interact.ext_store_get(&s.ext_store, rec.partner); p_has {
                    copy(buf[ct.EXTENDED_BANK_SLOTS:], p_rec.bank[:])
                }
            }
            send_pkt(s, ep, s.net_ids.chest_open, io.Packet_Chest_Open{
                coord     = op_coord_to_wire(out.open_coord),
                kind      = rec.kind,
                is_paired = rec.is_paired,
                slots     = buf,
            }, io.encode_Packet_Chest_Open)
        }
    case .None, .Denied_Reach, .Denied_Tier, .Denied_Blocked_By_Entity:
    }
}

// 4. Действия внутри открытого сундука (одинарного или двойного 54-слотового)
handle_chest_action :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Chest_Action) {
    pl, ok := &s.players[ep]
    if !ok do return

    if p.action == .Close {
        pl.open_chest_valid = false
        return
    }
    coord := op_wire_to_coord(p.coord)
    if !pl.open_chest_valid || pl.open_chest_coord != coord do return

    rec, has := interact.ext_store_get(&s.ext_store, coord)
    if !has do return

    sec_bank: ^[ct.EXTENDED_BANK_SLOTS]ct.Item_Slot = nil
    if rec.is_paired {
        if p_rec, p_has := interact.ext_store_get(&s.ext_store, rec.partner); p_has {
            sec_bank = &p_rec.bank
        }
    }

    if interact.op_chest_transfer_to_player(&rec.bank, sec_bank, int(p.chest_slot), &pl.inventory, int(p.player_slot), p.to_player) {
        pl.profile_dirty = true
        send_pkt(s, ep, s.net_ids.inventory_slot, io.Packet_Inventory_Slot_Update{
            slot = p.player_slot,
            item = pl.inventory.slots[p.player_slot],
        }, io.encode_Packet_Inventory_Slot_Update)

        new_chest_item := rec.bank[p.chest_slot] if int(p.chest_slot) < ct.EXTENDED_BANK_SLOTS else sec_bank[int(p.chest_slot) - ct.EXTENDED_BANK_SLOTS]
        upd := io.Packet_Chest_Slot_Update{coord = p.coord, chest_slot = p.chest_slot, item = new_chest_item}
        for viewer_ep, viewer in s.players {
            if viewer.open_chest_valid && viewer.open_chest_coord == coord {
                send_pkt(s, viewer_ep, s.net_ids.chest_slot, upd, io.encode_Packet_Chest_Slot_Update)
            }
        }
    }
}

verify_and_apply_move :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Move) {
    pl, exists := s.players[ep]
    if !exists do return

    if p.entity_id != u32(pl.entity) {
        fmt.eprintln("[Security] Игрок", ep, "попытался двигать чужой entity:", p.entity_id)
        return
    }

    current_q, ok := physics.get_entity_position(&s.entities, pl.entity)
    if !ok do return

    dt := 1.0 / f64(TICK_RATE)
    st, st_ok := ecs.get_entity_stats(&s.entities, pl.entity)
    verdict := op_validate_move(current_q, p.pos, dt, st.stamina, st_ok)

    switch verdict.kind {
    case .Out_Of_Bounds:
        fmt.eprintln("[Anticheat] Выход за границы мира по Y от:", ep)
        rollback_client_position(s, ep, pl.entity, current_q)
        return
    case .Speed_Exceeded:
        fmt.eprintln("[Anticheat] Превышение скорости:", verdict.dist, "блоков за тик от:", ep)
        rollback_client_position(s, ep, pl.entity, current_q)
        return
    case .No_Stamina:
        rollback_client_position(s, ep, pl.entity, current_q)
        return
    case .Ok:
    }

    test_body := physics.Body{
        pos  = p.pos,
        size = physics.Human_aabb,
    }
    if physics.body_overlaps_solid(&test_body, &s.store, s.blocks_view) {
        fmt.eprintfln("[Anticheat] Noclip! new_q=%v", p.pos)
        rollback_client_position(s, ep, pl.entity, current_q)
        return
    }

    ground_probe := physics.Body{
        pos  = {p.pos[0], p.pos[1] - world.QUANTS_PER_BLOCK / 12, p.pos[2], p.pos[3]},
        size = physics.Human_aabb,
    }
    is_grounded := physics.body_overlaps_solid(&ground_probe, &s.store, s.blocks_view)

    physics.set_entity_position(&s.entities, pl.entity, p.pos)
    if pl_ptr, found := &s.players[ep]; found {

        dy_blocks := f32(p.pos[1] - current_q[1]) * f32(world.BLOCKS_PER_QUANT)
        pl_ptr.training.on_ground = is_grounded

        if !is_grounded {
            if dy_blocks < 0 {
                pl_ptr.training.fall_blocks += -dy_blocks
            }
        } else if pl_ptr.training.fall_blocks > 0 {
            if st_mut, has := ecs.get_entity_stats(&s.entities, pl.entity); has {
                b, l, has_lane := ecs.entity_lane(&s.entities, pl.entity)
                morph_ptr, _ := ecs.get_entity_morphology(&s.entities, pl.entity)
                sheet := inv.inventory_compute_stat_sheet(&pl_ptr.inventory, st_mut, s.item_view)

                used_stam, dmg := op_resolve_landing(&st_mut, &pl_ptr.training, morph_ptr, sheet.equip_load)
                if used_stam > 0 || dmg > 0 {
                    ecs.set_entity_stats(&s.entities, pl.entity, st_mut)
                    pl_ptr.stats_dirty = true
                }
            }
        }

        pl_ptr.training.move_speed      = f32(verdict.horiz_spd)
        pl_ptr.training.move_hold_timer = SPRINT_HOLD_TIMEOUT

        // Мгновенная плата стамины за вертикальный подъём / прыжок
        if verdict.vert_up > 0.05 {
            if st_mut, has := ecs.get_entity_stats(&s.entities, pl.entity); has {
                st_mut.stamina = max(f32(0), st_mut.stamina - f32(verdict.vert_up) * 3.5)
                ecs.set_entity_stats(&s.entities, pl.entity, st_mut)
                pl_ptr.stats_dirty = true
            }
        }

        // Любое движение прерывает физическое упражнение
        if verdict.horiz_spd > 0.25 && pl_ptr.training.active_exercise != .None {
            pl_ptr.training.active_exercise = .None
            stop_pkt := io.Packet_Exercise_State{
                entity_id = u32(pl.entity), kind = .None, active = false,
                fatigue = pl_ptr.training.fatigue, efficiency = 1.0 - pl_ptr.training.fatigue,
            }
            for other_ep, _ in s.players {
                send_pkt(s, other_ep, s.net_ids.exercise_state, stop_pkt, io.encode_Packet_Exercise_State)
            }
        }
        pl_ptr.profile_dirty = true
    }

    for other_ep, _ in s.players {
        if other_ep == ep do continue
        send_pkt(s, other_ep, s.net_ids.move, p, io.encode_Packet_Move)
    }
}

handle_exercise_command :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Exercise_Command) {
    pl, ok := &s.players[ep]
    if !ok do return

    st, st_ok := ecs.get_entity_stats(&s.entities, pl.entity)
    if !st_ok do return

    if !p.start || p.kind == .None {
        pl.training.active_exercise = .None
    } else {
    // Нельзя отжиматься на бегу или при полном истощении
        if pl.training.move_speed > 0.35 || st.hunger < 12.0 || (p.kind != .Aether_Breathing && st.stamina <= 5.0) {
            return
        }
        pl.training.active_exercise = p.kind
    }

    pkt := io.Packet_Exercise_State{
        entity_id  = u32(pl.entity),
        kind       = pl.training.active_exercise,
        active     = pl.training.active_exercise != .None,
        fatigue    = pl.training.fatigue,
        efficiency = max(f32(0.1), 1.0 - pl.training.fatigue),
    }
    for other_ep, _ in s.players {
        send_pkt(s, other_ep, s.net_ids.exercise_state, pkt, io.encode_Packet_Exercise_State)
    }
}

reject_join :: proc(s: ^Server_State, ep: net.Endpoint, reason: string) {
    send_pkt(s, ep, s.net_ids.join_reject, io.Packet_Join_Reject{
        reason = reason,
    }, io.encode_Packet_Join_Reject)
}

save_player_profile :: proc(s: ^Server_State, pl: ^Player) -> bool {
    pos, pos_ok := physics.get_entity_position(&s.entities, pl.entity)
    if !pos_ok do pos = s.spawn_point

    st, st_ok := ecs.get_entity_stats(&s.entities, pl.entity)
    if !st_ok do st = ecs.DEFAULT_ENTITY_STATS

    if prof.profile_save(world.WORLD_SAVE_DIR, pl.nickname, pl.hash_key, pos, st, &pl.inventory) {
        pl.profile_dirty = false
        return true
    }
    return false
}

save_all_players :: proc(s: ^Server_State, only_dirty := true) {
    for _, &pl in s.players {
        if only_dirty && !pl.profile_dirty do continue
        save_player_profile(s, &pl)
    }
}

handle_select_slot :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Select_Slot) {
    pl, ok := &s.players[ep]
    if !ok || int(p.slot) >= io.INVENTORY_HOTBAR_SLOTS do return

    pl.inventory.selected_slot = p.slot
    pl.profile_dirty = true
}

handle_inventory_action :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Inventory_Action) {
    pl, ok := &s.players[ep]
    if !ok do return

    c_src, c_dst := inv.inventory_apply_action(&pl.inventory, p.action, p.src_slot, p.dst_slot, p.count)
    if c_src || c_dst do pl.profile_dirty = true

    if c_src {
        send_pkt(s, ep, s.net_ids.inventory_slot, io.Packet_Inventory_Slot_Update{
            slot = p.src_slot,
            item = pl.inventory.slots[p.src_slot],
        }, io.encode_Packet_Inventory_Slot_Update)
    }
    if c_dst {
        send_pkt(s, ep, s.net_ids.inventory_slot, io.Packet_Inventory_Slot_Update{
            slot = p.dst_slot,
            item = pl.inventory.slots[p.dst_slot],
        }, io.encode_Packet_Inventory_Slot_Update)
    }
}

stats_system_step :: proc(s: ^Server_State, dt: f64) {
    dt_f32 := f32(dt)
    for ep, &pl in s.players {
        st, ok := ecs.get_entity_stats(&s.entities, pl.entity)
        if !ok do continue

        sheet := inv.inventory_compute_stat_sheet(&pl.inventory, st, s.item_view)
        changed, _ := op_step_movement_and_training(
        &st, &pl.training, &pl.skills, sheet.equip_load,
        f32(physics.WALK_SPEED), f32(physics.RUN_SPEED), dt,
        )

        ex_limb_delta: f32
        ex_limb_kind: ct.Body_Part_Kind
        ex_branch: u8
        if pl.training.active_exercise != .None {
        // Получаем указатель на морфологию и душу (если есть в World)
            b, l, has_lane := ecs.entity_lane(&s.entities, pl.entity)
            morph_ptr, _ := ecs.get_entity_morphology(&s.entities, pl.entity)
            var_anima: ^ct.Anima_Vec = nil
            if pl.soul_id != ct.INVALID_SOUL {
                if s_idx, s_ok := s.entities.souls.sparse[pl.soul_id]; s_ok {
                    var_anima = &s.entities.souls.dense[s_idx].anima
                }
            }

            keep, ex_changed, _, ld, lk, br := op_step_exercise(
            &st, &pl.training, &pl.skills, morph_ptr, var_anima, dt_f32,
            )
            ex_limb_delta, ex_limb_kind, ex_branch = ld, lk, br
            if ex_changed do changed = true

            if ld > 0 && has_lane {
                ecs.ecs_rebake_morphology(&s.entities, pl.entity)
            }

            if !keep {
                stop_pkt := io.Packet_Exercise_State{
                    entity_id = u32(pl.entity), kind = .None, active = false,
                    fatigue = pl.training.fatigue, efficiency = max(f32(0.1), 1.0 - pl.training.fatigue),
                }
                for other_ep, _ in s.players {
                    send_pkt(s, other_ep, s.net_ids.exercise_state, stop_pkt, io.encode_Packet_Exercise_State)
                }
            }
        }

        if changed {
            ecs.set_entity_stats(&s.entities, pl.entity, st)
            pl.stats_dirty   = true
            pl.profile_dirty = true
        }

        // Уведомление о прогрессе тренировки (раз в 0.5 сек при реальном приросте)
        pl.training.notify_timer += dt
        if pl.training.notify_timer >= 0.5 && (pl.training.pending_stam_xp > 0.01 || ex_limb_delta > 0) {
            pl.training.notify_timer = 0
            gain := pl.training.pending_stam_xp
            pl.training.pending_stam_xp = 0
            send_pkt(s, ep, s.net_ids.training_progress, io.Packet_Training_Progress{
                entity_id         = u32(pl.entity),
                max_stamina_gain  = gain,
                total_max_stamina = st.max_stamina,
                fatigue           = pl.training.fatigue,
                branch            = ex_branch,
                branch_skill      = pl.skills[ex_branch],
                limb_kind         = ex_limb_kind,
                limb_delta        = ex_limb_delta,
            }, io.encode_Packet_Training_Progress)
        }

        pl.stats_sync_timer += dt
        if pl.stats_dirty && pl.stats_sync_timer >= STATS_SYNC_INTERVAL {
            pl.stats_sync_timer = 0
            pl.stats_dirty = false
            send_pkt(s, ep, s.net_ids.stats_sync, io.Packet_Stats_Sync{
                entity_id = u32(pl.entity),
                stats     = prof.ecs_stats_to_net(st),
            }, io.encode_Packet_Stats_Sync)
        }
    }
}

@(private = "file")
handle_client_join :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Join) {
    if !prof.is_valid_nickname(p.nickname) {
        reject_join(s, ep, "Недопустимый никнейм (2-24 символа: A-Z, 0-9, _, -)")
        return
    }
    if op_is_nickname_online(&s.players, p.nickname, ep) {
        reject_join(s, ep, "Игрок с таким ником уже в сети")
        return
    }

    if old, ok := &s.players[ep]; ok {
        save_player_profile(s, old)
        physics.despawn_body(&s.entities, old.entity)
        server_mem_player_remove(s, ep)
    }

    loaded_prof, player_inv, found, load_ok := prof.profile_load(world.WORLD_SAVE_DIR, p.nickname)
    if !load_ok {
        reject_join(s, ep, "Не удалось загрузить профиль игрока")
        return
    }
    defer prof.profile_destroy(&loaded_prof)

    final_hash := loaded_prof.hash_key
    if found {
        if loaded_prof.hash_key != "" && p.hash_key != loaded_prof.hash_key {
            reject_join(s, ep, "Неверный hash_key профиля")
            return
        }
        if loaded_prof.hash_key == "" && p.hash_key != "" {
            final_hash = p.hash_key
        }
    } else {
        starter_inv: inv.Inventory
        inv.inventory_give_starter_kit(&starter_inv)
        loaded_prof, player_inv = prof.profile_create_default(p.nickname, p.hash_key, s.spawn_point, starter_inv)
        final_hash = loaded_prof.hash_key
    }

    spawn_quants := op_clamp_spawn_y(world.Quant_Pos(loaded_prof.pos), s.spawn_point)

    pcx := i32((spawn_quants[0] >> world.QUANT_SHIFT) >> world.CHUNK_SHIFT)
    pcy := i32((spawn_quants[1] >> world.QUANT_SHIFT) >> world.CHUNK_SHIFT)
    pcz := i32((spawn_quants[2] >> world.QUANT_SHIFT) >> world.CHUNK_SHIFT)
    pcw := i32((spawn_quants[3] >> world.QUANT_SHIFT) >> world.CHUNK_SHIFT)
    for cy in pcy - 1 ..= pcy + 1 {
        coord := ck.Chunk_Coord{pcx, cy, pcz, pcw}
        if ck.chunk_find(&s.store, coord) == nil {
            world.chunk_load_or_generate(&s.store, coord, &s.gen, world.WORLD_SAVE_DIR)
        }
    }

    entity := physics.spawn_human(&s.entities, spawn_quants)
    ecs_stats := prof.save_to_ecs_stats(loaded_prof.stats)
    ecs.set_entity_stats(&s.entities, entity, ecs_stats)

    server_mem_player_set(s, ep, loaded_prof.nickname, final_hash, entity, player_inv, !found)
    pl_ptr := &s.players[ep]

    if !found do save_player_profile(s, pl_ptr)

    fmt.println("[Server] Игрок вошёл:", pl_ptr.nickname, "| профиль из файла:", found)

    spawn_pos := io.Position{spawn_quants[0], spawn_quants[1], spawn_quants[2], spawn_quants[3]}

    send_pkt(s, ep, s.net_ids.join_accept, io.Packet_Join_Accept{
        entity_id       = u32(entity),
        min_chunk_y     = world.WORLD_MIN_CHUNK_Y,
        max_chunk_y     = world.WORLD_MAX_CHUNK_Y,
        sea_level       = world.WORLD_SEA_LEVEL,
        gravity         = physics.GRAVITY,
        terminal_vel    = physics.TERMINAL_VELOCITY,
        ground_friction = physics.GROUND_FRICTION,
        air_control     = physics.AIR_CONTROL,
        air_horiz_drag  = physics.AIR_HORIZ_DRAG,
        jump_speed      = physics.JUMP_SPEED,
        walk_speed      = physics.WALK_SPEED,
        run_speed       = physics.RUN_SPEED,
        eye_height      = physics.EYE_HEIGHT,
    }, io.encode_Packet_Join_Accept)

    send_pkt(s, ep, s.net_ids.spawn, io.Packet_Spawn{
        entity_id   = u32(entity),
        entity_type = 1,
        pos         = spawn_pos,
    }, io.encode_Packet_Spawn)

    send_pkt(s, ep, s.net_ids.stats_sync, io.Packet_Stats_Sync{
        entity_id = u32(entity),
        stats     = prof.ecs_stats_to_net(ecs_stats),
    }, io.encode_Packet_Stats_Sync)

    send_pkt(s, ep, s.net_ids.inventory_sync, io.Packet_Inventory_Sync{
        selected_slot = pl_ptr.inventory.selected_slot,
        slots         = pl_ptr.inventory.slots,
    }, io.encode_Packet_Inventory_Sync)

    for other_ep, other_pl in s.players {
        if other_ep == ep do continue
        if other_q, ok := physics.get_entity_position(&s.entities, other_pl.entity); ok {
            send_pkt(s, ep, s.net_ids.spawn, io.Packet_Spawn{
                entity_id   = u32(other_pl.entity),
                entity_type = 1,
                pos         = io.Position(other_q),
            }, io.encode_Packet_Spawn)
        }
    }

    for other_ep, _ in s.players {
        if other_ep == ep do continue
        send_pkt(s, other_ep, s.net_ids.spawn, io.Packet_Spawn{
            entity_id   = u32(entity),
            entity_type = 1,
            pos         = spawn_pos,
        }, io.encode_Packet_Spawn)
    }
}

server_apply_inbox :: proc(s: ^Server_State) {
    for &ev in s.inbox.events {
        #partial switch ev.type {
        case .Client_Connected:
            fmt.println("[Server] Клиент подключился:", ev.endpoint)

        case .Client_Disconnected:
            fmt.println("[Server] Клиент отключился:", ev.endpoint)
            if pl, ok := &s.players[ev.endpoint]; ok {
                save_player_profile(s, pl)
                physics.despawn_body(&s.entities, pl.entity)
                server_mem_player_remove(s, ev.endpoint)
            }

        case .Data_Received:
            pid, body, pid_ok := io.op_read_packet_id(ev.payload)
            if !pid_ok || !io.op_packet_allowed(&s.net_reg, pid, .From_Client) do continue

            switch pid {
            case s.net_ids.join:
                if p, ok := io.decode_Packet_Join(body); ok {
                    defer io.destroy_Packet_Join(&p)
                    handle_client_join(s, ev.endpoint, p)
                }

            case s.net_ids.move:
                if p, ok := io.decode_Packet_Move(body); ok {
                    verify_and_apply_move(s, ev.endpoint, p)
                }

            case s.net_ids.chat:
                if p, ok := io.decode_Packet_Chat(body); ok {
                    io.destroy_Packet_Chat(&p)
                    network.outbox_broadcast(&s.outbox, io.op_packet_channel(&s.net_reg, pid), ev.payload)
                }

            case s.net_ids.chunk_request:
                if p, ok := io.decode_Packet_Need_Chunk(body); ok {
                    pos := ck.Chunk_Coord{p.x, p.y, p.z, 0}
                    ch := ck.chunk_find(&s.store, pos)
                    if ch == nil {
                        ch = world.chunk_load_or_generate(&s.store, pos, &s.gen, world.WORLD_SAVE_DIR)
                    }
                    if ch != nil {
                        send_pkt(s, ev.endpoint, s.net_ids.chunk, io.Packet_Chunk{
                            coord  = {p.x, p.y, p.z},
                            blocks = op_chunk_blocks(ch),
                        }, io.encode_Packet_Chunk)
                    }
                }

            case s.net_ids.select_slot:
                if p, ok := io.decode_Packet_Select_Slot(body); ok {
                    handle_select_slot(s, ev.endpoint, p)
                }

            case s.net_ids.inventory_action:
                if p, ok := io.decode_Packet_Inventory_Action(body); ok {
                    handle_inventory_action(s, ev.endpoint, p)
                }

            case:
                io.packet_dispatch(&s.net_reg, ev.endpoint, ev.payload, .From_Client, &s.outbox, server_reply_cb)

            case s.net_ids.chunk_request_4d:
                if p, ok := io.decode_Packet_Need_Chunk_4D(body); ok {
                    pos := ck.Chunk_Coord{p.x, p.y, p.z, p.w}
                    ch := ck.chunk_find(&s.store, pos)
                    if ch == nil {
                        ch = world.chunk_load_or_generate(&s.store, pos, &s.gen, world.WORLD_SAVE_DIR)
                    }
                    if ch != nil {
                        send_pkt(s, ev.endpoint, s.net_ids.chunk_4d, io.Packet_Chunk_4D{
                            coord  = {p.x, p.y, p.z, p.w},
                            blocks = op_chunk_blocks(ch),
                        }, io.encode_Packet_Chunk_4D)
                    }
                }

            case s.net_ids.artifice_synthesize:
                if p, ok := io.decode_Packet_Artifice_Synthesize(body); ok {
                    handle_artifice_synthesize(s, ev.endpoint, p)
                }

            case s.net_ids.block_action:
                if p, ok := io.decode_Packet_Block_Action(body); ok {
                    handle_block_action(s, ev.endpoint, p)
                }

            case s.net_ids.chest_action:
                if p, ok := io.decode_Packet_Chest_Action(body); ok {
                    handle_chest_action(s, ev.endpoint, p)
                }

            case s.net_ids.soul_action:
                if p, ok := io.decode_Packet_Soul_Action(body); ok {
                // handle_soul_action(s, ev.endpoint, p):
                // вызов ecs.op_soul_in_body / ecs.op_soul_drive_materia / ecs.ecs_add_body_part
                // + синхронизация Packet_Soul_State_Sync и Packet_Entity_Morphology_Sync
                    _ = p
                }
            }
        }
    }
}

server_tick :: proc(s: ^Server_State) {
    s.tick_counter += 1
    dt := 1.0 / f64(TICK_RATE)

    network.inbox_pull_server(&s.inbox, &s.conn)
    server_apply_inbox(s)
    network.inbox_clear(&s.inbox)

    physics.system_step(&s.entities, &s.store, s.blocks_view, dt)
    stats_system_step(s, dt)

    for &m in s.mods {
        if m.on_tick != nil do m.on_tick(m.state, dt, s.blocks_view)
    }

    if s.tick_counter % AUTOSAVE_INTERVAL_TICKS == 0 {
        save_all_players(s, only_dirty = true)
    }

    network.outbox_flush_server(&s.outbox, &s.conn)
    free_all(context.temp_allocator)
}

console_input_worker :: proc(t: ^thread.Thread) {
    running := cast(^bool)t.data
    buf: [256]u8

    for sync.atomic_load(running) {
        n, ok := res_read_stdin(buf[:])
        if !ok do break

        cmd := op_str_trim_ascii(string(buf[:n]))
        if op_str_eq_fold(cmd, "stop") ||
        op_str_eq_fold(cmd, "shutdown") ||
        op_str_eq_fold(cmd, "exit") {
            fmt.println("[server] Получена команда остановки...")
            sync.atomic_store(running, false)
            break
        }
    }
}

main :: proc() {
    state := Server_State{
        blocks_cfg = registers.Blocks_Init_Config{
            palette_path      = "world/blocks.palette",
            tags_palette_path = "world/tags.palette",
        },
        blocks_defs_path = res_path_exists("resources/blocks") ? "resources/blocks" : "resources/blocks.json",
        packets_pal_path = "world/packets.palette",
        mods_root_dir    = "mods",
    }

    register_builtin_mods(&state)

    if !server_init(&state) {
        fmt.eprintln("[server] Не удалось запустить сервер на порту", SERVER_PORT)
        os.exit(1)
    }
    defer server_exit(&state)

    fmt.println("[server] порт", SERVER_PORT, "| чанков в мире:", ck.chunk_store_count(&state.store), "| тик", TICK_RATE, "Гц")

    running := true
    input_thread := thread.create(console_input_worker)
    input_thread.data = &running
    thread.start(input_thread)

    tick_len := time.Duration(1_000_000_000 / TICK_RATE)

    for sync.atomic_load(&running) {
        t0 := time.tick_now()
        server_tick(&state)

        elapsed := time.tick_diff(t0, time.tick_now())
        if elapsed < tick_len do time.sleep(tick_len - elapsed)
    }

    fmt.println("[server] Остановка сервера...")
    server_pre_exit(&state)

    thread.join(input_thread)
    thread.destroy(input_thread)

    fmt.println("[server] Сервер успешно остановлен.")
}