package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import "../network"
import io "server_io"
import "catalog"
import ck "chunk"
import "craft/artifice"
import ct "contracts"
import "ecs"
import interact "interacts"
import inv "inventory"
import "physics"
import prof "profiles"
import "registers"
import "world"
import cr "core"
import "../auth"

// =============================================================================
// INIT
// =============================================================================

register_builtin_mods :: proc(s: ^Server_State) {
    _ = s
}

@(private = "file")
spawn_physics_fit_ctx :: struct {
    store: ^ck.Chunk_Store,
    view:  registers.Blocks_Read_View,
}


@(private = "file")
spawn_physics_fit_cb :: proc(raw: rawptr, pos: world.Quant_Pos) -> bool {
    ctx := (^spawn_physics_fit_ctx)(raw)
    p   := ct.Position_component{pos[0], pos[1], pos[2], pos[3]}
    return !physics.components_overlaps_solid(p, catalog.HUMAN_AABB_DEFAULT, ctx.store, ctx.view)
}

@(private = "file")
spawn_entity_from_spec :: proc(
w: ^ecs.World,
spec: catalog.Entity_Spec,
pos: ct.Quant_Pos,
) -> (entity: ecs.Entity, soul: ct.Soul_Id, ok: bool) {
    e := ecs.create_entity(w)
    if e == ct.INVALID_ENTITY do return ct.INVALID_ENTITY, ct.INVALID_SOUL, false

    morph, soma, mat := catalog.op_spec_resolve_body(spec)
    cr.set_entity_position(w, e, pos)
    cr.set_entity_aabb(w, e, {spec.aabb.x, spec.aabb.y, spec.aabb.z, spec.aabb.w})
    cr.set_entity_phys_flags(w, e, spec.phys_flags)
    cr.set_entity_kind_mask(w, e, spec.kind_mask)
    cr.set_entity_stats(w, e, spec.stats)
    cr.set_entity_morphology(w, e, morph)
    cr.set_entity_soma_summary(w, e, soma)
    cr.set_entity_materia(w, e, mat)

    sid := ct.INVALID_SOUL
    if spec.has_soul {
        sid = ecs.create_soul(w, spec.anima)
        if sid == ct.INVALID_SOUL {
            ecs.remove_entity(w, e)
            return ct.INVALID_ENTITY, ct.INVALID_SOUL, false
        }
        if sr, s_ok := cr.get_soul(w, sid); s_ok {
            sr.host_entity    = e
            sr.is_native_host = spec.native_soul
        }
        cr.set_entity_soul_id(w, e, sid)
    }
    return e, sid, true
}

@(private = "file")
despawn_entity_and_soul :: proc(w: ^ecs.World, e: ecs.Entity) {
    if e == ct.INVALID_ENTITY do return
    if sid, ok := cr.get_entity_soul_id(w, e); ok && sid != ct.INVALID_SOUL {
        if sr, s_ok := cr.get_soul(w, sid); s_ok && sr.is_native_host {
            ecs.remove_soul(w, sid)
        }
    }
    ecs.remove_entity(w, e)
}

world_generate :: proc(s: ^Server_State) -> bool {
    fmt.println("[server] Инициализация генератора мира...")
    res_ensure_dir(world.WORLD_SAVE_DIR)

    s.gen.blocks = op_build_gen_block_palette(&s.blocks)
    if !world.world_gen_init(&s.gen, world.WORLD_GEN_SEED, world.WORLD_GEN_FREQUENCY, world.WORLD_GEN_BASE_HEIGHT, world.WORLD_GEN_HEIGHT_AMP) {
        fmt.eprintln("[server] КРИТИЧЕСКАЯ ОШИБКА: Не удалось запустить FastNoise2.")
        return false
    }
    s.init_flags.gen_inited = true

    if !world.world_cascade_setup(&s.gen, world.WORLD_GEN_SEED, world.WORLD_SEA_LEVEL) {
        fmt.eprintln("[server] КРИТИЧЕСКАЯ ОШИБКА: Не удалось настроить каскадную генерацию.")
        return false
    }
    s.init_flags.cascade_inited = true

    fit_ctx := spawn_physics_fit_ctx{store = &s.store, view = s.blocks_view}
    spawn_q, found := world.world_find_safe_spawn_point(&s.store, &s.gen, s.blocks_view, spawn_physics_fit_cb, &fit_ctx)
    s.spawn_point = spawn_q
    if !found do fmt.eprintln("[server] ВНИМАНИЕ: суша для спавна не найдена, использован fallback")

    spawn_bx := spawn_q[0] >> world.QUANT_SHIFT
    spawn_bz := spawn_q[2] >> world.QUANT_SHIFT
    fmt.printfln("[server] мировой спавн: (%d, %d, %d, %d)", spawn_bx, spawn_q[1] >> world.QUANT_SHIFT, spawn_bz, spawn_q[3] >> world.QUANT_SHIFT)

    world.world_export_planet_maps(s.gen.cascade.geo_map, s.gen.sea_level, world.WORLD_SAVE_DIR, spawn_bx, spawn_bz, s.gen.planet, s.gen.cascade.rivers)

    fmt.println("[server] Генерация стартовых чанков вокруг спавна...")
    world.world_pregen_spawn_area(&s.store, &s.gen, spawn_q, i32(world.WORLD_SPAWN_RADIUS_XZ), 2)
    world.chunk_store_save_all(&s.store, world.WORLD_SAVE_DIR)
    return true
}

@(private = "file")
load_all_block_sjsons :: proc(s: ^Server_State) -> bool {
    defined_ids: registers.Id_Set
    defer registers.mem_id_set_destroy(&defined_ids)

    if res_path_exists(s.blocks_defs_path) {
        n, ok := registers.sjson_load_path(&s.blocks.blocks, &s.blocks.tags, s.blocks_defs_path, &defined_ids)
        if !ok do return false
        fmt.printfln("[registers] базовые блоки (%s): %d", s.blocks_defs_path, n)
    }

    for &m in s.mods {
        if len(m.assets_dir) == 0 || !res_path_exists(m.assets_dir) do continue
        n, ok := registers.sjson_load_path(&s.blocks.blocks, &s.blocks.tags, m.assets_dir, &defined_ids)
        if !ok {
            fmt.eprintfln("[mods] Ошибка загрузки ассетов мода %q из %s", m.name, m.assets_dir)
            return false
        }
        fmt.printfln("[mods] мод %q: загружено блоков %d", m.name, n)
    }

    res_discover_mod_block_dirs(s.mods_root_dir, &s.mod_asset_dirs)
    cr.op_sort_strings(s.mod_asset_dirs[:])
    for dir in s.mod_asset_dirs {
        n, ok := registers.sjson_load_path(&s.blocks.blocks, &s.blocks.tags, dir, &defined_ids)
        if !ok {
            fmt.eprintfln("[mods] Ошибка загрузки data-мода из %s", dir)
            return false
        }
        fmt.printfln("[mods] data-пак (%s): загружено блоков %d", dir, n)
    }
    return true
}

@(private = "file")
server_init_blocks_and_mods :: proc(s: ^Server_State) -> bool {
    if !registers.blocks_init(&s.blocks, s.blocks_cfg) {
        fmt.eprintln("[server] Не удалось инициализировать реестр блоков.")
        return false
    }
    s.init_flags.blocks_inited = true
    registers.op_register_core_components(&s.blocks)

    for &m in s.mods {
        if m.on_init != nil && !m.on_init(m.state) {
            fmt.eprintfln("[mods] Ошибка on_init в моде %q", m.name)
            return false
        }
        s.init_flags.mods_inited_count += 1
    }

    for &m in s.mods {
        if m.on_register_schemas != nil && !m.on_register_schemas(m.state, &s.blocks) {
            fmt.eprintfln("[mods] Ошибка on_register_schemas в моде %q", m.name)
            return false
        }
    }

    if !load_all_block_sjsons(s)                do return false
    if !registers.registry_bake(&s.blocks.blocks) do return false

    total_blocks := registers.id_count(&s.blocks.blocks.ids)
    if !server_mem_resize_gameplay_tables(s, total_blocks) do return false
    op_bake_gameplay_tables(&s.blocks, s.gp_dig[:], s.gp_active[:], s.gp_extended[:])

    server_init_builtin_items(s)

    if !registers.mem_hot_blocks_resize(&s.blocks, total_blocks) do return false
    registers.op_hot_blocks_fill(&s.blocks)
    s.blocks_view = registers.blocks_read_view(&s.blocks)

    for &m in s.mods {
        if m.on_post_bake != nil && !m.on_post_bake(m.state, s.blocks_view, &s.blocks) {
            fmt.eprintfln("[mods] Ошибка on_post_bake в моде %q", m.name)
            return false
        }
    }
    return true
}

@(private = "file")
server_init_network :: proc(s: ^Server_State) -> bool {
    if !io.net_registry_init(&s.net_reg, server_mem_chunk_codec_hooks(), s.packets_pal_path) {
        fmt.eprintln("[server] Не удалось инициализировать реестр пакетов.")
        return false
    }
    s.init_flags.net_reg_inited = true

    for &m in s.mods {
        if m.on_register_net != nil && !m.on_register_net(m.state, &s.net_reg) {
            fmt.eprintfln("[mods] Ошибка on_register_net в моде %q", m.name)
            return false
        }
    }

    if !io.op_resolve_core_packet_ids(&s.net_reg, &s.net_ids) {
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
    if !server_mem_init(s) { server_exit(s); return false }

    prof.profiles_init_dir(world.WORLD_SAVE_DIR)
    ck.chunk_store_init(&s.store);            s.init_flags.store_inited    = true
    ecs.world_init(&s.entities);              s.init_flags.ecs_inited      = true
    if !artifice.init(&s.artifice_state)    { server_exit(s); return false }
    s.init_flags.artifice_inited = true
    if !interact.ext_store_init(&s.ext_store) { server_exit(s); return false }
    s.init_flags.interact_inited = true

    res_ensure_dir(world.WORLD_SAVE_DIR)
    if !auth.server_identity_init(&s.auth_id, auth.AUTH_KEY_PATH) {
        fmt.eprintln("[server] Не удалось загрузить/создать ключ сервера:", auth.AUTH_KEY_PATH)
        server_exit(s)
        return false
    }
    s.init_flags.auth_inited = true

    if !server_init_blocks_and_mods(s) { server_exit(s); return false }
    if !server_init_network(s)         { server_exit(s); return false }
    if !world_generate(s)              { server_exit(s); return false }
    return true
}

// =============================================================================
// PRE_EXIT & EXIT
// =============================================================================

server_pre_exit :: proc(s: ^Server_State) {
    if s == nil do return

    if s.init_flags.net_started {
        network.server_stop(&s.conn)
        s.init_flags.net_started = false
    }
    for i := s.init_flags.mods_inited_count - 1; i >= 0; i -= 1 {
        if s.mods[i].on_pre_exit != nil do s.mods[i].on_pre_exit(s.mods[i].state)
    }
    if s.init_flags.mem_inited && s.init_flags.ecs_inited do save_all_players(s, only_dirty = false)
    if s.init_flags.store_inited                          do world.chunk_store_save_all(&s.store, world.WORLD_SAVE_DIR)
    if s.init_flags.blocks_inited                         do registers.blocks_pre_exit(&s.blocks, s.blocks_cfg)
    if s.init_flags.net_reg_inited                        do io.net_registry_save_palette(&s.net_reg, s.packets_pal_path)
}

server_exit :: proc(s: ^Server_State) {
    if s == nil do return

    if s.init_flags.auth_inited {
        auth.server_identity_destroy(&s.auth_id)
        s.init_flags.auth_inited = false
    }

    if s.init_flags.cascade_inited  { world.world_cascade_shutdown(&s.gen);  s.init_flags.cascade_inited  = false }
    if s.init_flags.gen_inited      { world.world_gen_shutdown(&s.gen);      s.init_flags.gen_inited      = false }
    if s.init_flags.net_started     { network.server_stop(&s.conn);          s.init_flags.net_started     = false }
    network.inbox_destroy(&s.inbox)
    network.outbox_destroy(&s.outbox)
    if s.init_flags.net_reg_inited  { io.net_registry_exit(&s.net_reg);      s.init_flags.net_reg_inited  = false }

    for i := s.init_flags.mods_inited_count - 1; i >= 0; i -= 1 {
        if s.mods[i].on_exit != nil do s.mods[i].on_exit(s.mods[i].state)
    }
    s.init_flags.mods_inited_count = 0

    if s.init_flags.blocks_inited   { registers.blocks_exit(&s.blocks);      s.init_flags.blocks_inited   = false }
    if s.init_flags.ecs_inited      { ecs.world_destroy(&s.entities);        s.init_flags.ecs_inited      = false }
    if s.init_flags.store_inited    { ck.chunk_store_destroy(&s.store);      s.init_flags.store_inited    = false }
    if s.init_flags.interact_inited { interact.ext_store_exit(&s.ext_store); s.init_flags.interact_inited = false }
    if s.init_flags.artifice_inited { artifice.exit(&s.artifice_state);      s.init_flags.artifice_inited = false }
    if s.init_flags.mem_inited      do server_mem_exit(s)
}

// =============================================================================
// СЕТЕВЫЕ ХЕЛПЕРЫ (МАРШРУТИЗАЦИЯ)
// =============================================================================



@(private = "file")
send_raw_wire :: proc(s: ^Server_State, ep: net.Endpoint, ch: u8, raw_wire: []byte) {
    if pl, ok := &s.players[ep]; ok && pl.session.active {
        server_mem_ensure_crypto_scratch(s, len(raw_wire) + auth.AUTH_AEAD_OVERHEAD)
        if sealed, s_ok := auth.session_seal(&pl.session, ch, raw_wire, s.crypto_scratch[:]); s_ok {
            network.outbox_to(&s.outbox, ep, ch, sealed)
        }
        return
    }
    network.outbox_to(&s.outbox, ep, ch, raw_wire)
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
        send_raw_wire(s, ep, ch, wire)
    }
}

op_inv_to_net_sync :: proc "contextless" (
p_inv: ^inv.Inventory,
dst_exts: []io.Wire_Inventory_Ext,
) -> io.Packet_Inventory_Sync {
    if p_inv == nil do return {}
    n_ext := min(len(p_inv.extensions), len(dst_exts))
    for i in 0 ..< n_ext {
        e := p_inv.extensions[i]
        dst_exts[i] = io.Wire_Inventory_Ext{
            id          = u32(e.id),
            kind        = e.kind,
            flags       = transmute(u32)e.flags,
            priority    = e.priority,
            slot_offset = e.slot_offset,
            slot_count  = e.slot_count,
            slot_cap    = e.slot_cap,
        }
    }
    return io.Packet_Inventory_Sync{
        selected_ext   = u32(p_inv.selected_ext),
        selected_local = p_inv.selected_local,
        extensions     = dst_exts[:n_ext],
        slots          = p_inv.slots[:],
    }
}

@(private = "file")
broadcast_pkt :: proc(
s: ^Server_State,
pid: io.Packet_Id,
pkt: $T,
encode_fn: proc(buf: ^[dynamic]byte, p: T, ctx: ^io.Codec_Context) -> bool,
) {
    if wire, ch, ok := io.packet_pack(&s.net_reg, &s.wire_scratch, pid, pkt, encode_fn); ok {
        for ep, _ in s.players do send_raw_wire(s, ep, ch, wire)
    }
}

@(private = "file")
server_reply_cb :: proc(ctx: rawptr, ep: net.Endpoint, ch: u8, raw_wire: []byte) {
    send_raw_wire((^Server_State)(ctx), ep, ch, raw_wire)
}

rollback_client_position :: proc(s: ^Server_State, ep: net.Endpoint, e: ecs.Entity, q: world.Quant_Pos) {
    send_pkt(s, ep, s.net_ids.move, io.Packet_Move{entity_id = u32(e), pos = q}, io.encode_Packet_Move)
}

reject_join :: proc(s: ^Server_State, ep: net.Endpoint, reason: string) {
    send_pkt(s, ep, s.net_ids.join_reject, io.Packet_Join_Reject{reason = reason}, io.encode_Packet_Join_Reject)
}

// =============================================================================
// RUN: ОБРАБОТЧИКИ И СИСТЕМЫ (ТОЛЬКО МАРШРУТИЗАЦИЯ МЕЖДУ ВЕТКАМИ)
// =============================================================================

sync_catalogs_to_client :: proc(s: ^Server_State, ep: net.Endpoint) {
    for it in s.item_defs {
        if it.id == 0 do continue
        send_pkt(s, ep, s.net_ids.item_def_sync, op_item_def_to_net(it), io.encode_Packet_Item_Def_Sync)
        send_pkt(s, ep, s.net_ids.item_def_name, io.Packet_Item_Def_Name{id = it.id, name = it.name}, io.encode_Packet_Item_Def_Name)
    }
    for i in 0 ..< s.artifice_state.catalog_count {
        m := s.artifice_state.catalog[i]
        send_pkt(s, ep, s.net_ids.material_def_sync, io.Packet_Material_Def_Sync{id = u32(m.id), name = m.name, raw = m.raw}, io.encode_Packet_Material_Def_Sync)
    }
    for bp in s.blueprints {
        tmp := server_mem_temp_blueprint_ingredients(len(bp.ingredients))
        send_pkt(s, ep, s.net_ids.blueprint_def_sync, op_blueprint_to_net(bp, tmp), io.encode_Packet_Blueprint_Def_Sync)
    }
    send_pkt(s, ep, s.net_ids.catalog_sync_done, io.Packet_Catalog_Sync_Done{
        total_items      = u32(len(s.item_defs)),
        total_materials  = u32(s.artifice_state.catalog_count),
        total_blueprints = u32(len(s.blueprints)),
    }, io.encode_Packet_Catalog_Sync_Done)
}

handle_artifice_synthesize :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Artifice_Synthesize) {
    pl, ok := &s.players[ep]
    if !ok do return

    comps: [16]ct.Component_Input
    n := inv.inventory_collect_craft_inputs(&pl.inventory, s.item_view, comps[:])
    if n == 0 do return

    report: ct.Synthesis_Report
    if !artifice.run(&s.artifice_state, ct.Synthesis_Request{depth = p.depth, skills = pl.skills, components = comps[:n]}, &report) do return

    result_slot: ct.Item_Slot
    if !p.preview_only {
        inv.inventory_consume_craft_inputs(&pl.inventory, 1)
        dec := op_artifice_resolve_craft(p, report, &pl.activity)
        if !dec.is_slag {
            if meta_id, m_ok := server_mem_push_crafted_instance(s, dec.inst); m_ok {
                send_pkt(s, ep, s.net_ids.crafted_instance_sync, op_crafted_instance_to_net(meta_id, dec.inst), io.encode_Packet_Crafted_Instance_Sync)
                inv.inventory_add_item(&pl.inventory, dec.base_item_id, 1, dec.inst.max_durability, meta_id, 1, s.item_view)
                result_slot = {item_id = dec.base_item_id, count = 1, durability = dec.inst.max_durability, meta = meta_id}
            }
        }
        tmp_exts := server_mem_temp_wire_exts(len(pl.inventory.extensions))
        send_pkt(s, ep, s.net_ids.inventory_sync, op_inv_to_net_sync(&pl.inventory, tmp_exts), io.encode_Packet_Inventory_Sync)
        pl.sheet_dirty   = true
        pl.profile_dirty = true
    }

    pl.inventory.craft_dirty = false
    send_pkt(s, ep, s.net_ids.artifice_report, op_artifice_report_to_net(report, p.preview_only, result_slot), io.encode_Packet_Artifice_Report)
}

handle_block_action :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Block_Action) {
    pl, ok := &s.players[ep]
    if !ok do return

    pos, pos_ok  := cr.get_entity_position(&s.entities, pl.entity)
    psize, bb_ok := cr.get_entity_aabb(&s.entities, pl.entity)
    if !pos_ok || !bb_ok do return

    eye   := op_eye_quant_pos(pos, physics.EYE_HEIGHT)
    coord := op_wire_to_coord(p.coord)
    st, _ := cr.get_entity_stats(&s.entities, pl.entity)
    sheet := inv.inventory_compute_stat_sheet(&pl.inventory, st, s.item_view)

    out: interact.Interact_Outcome
    switch p.action {
    case .Mine_Tick:
        out = interact.interact_mine_step(&s.store, &s.ext_store, s.blocks_view, s.gp_view, &pl.mining, coord, eye, sheet.dig_power, sheet.dig_tier, clamp(p.dt, 0.001, 0.25))
    case .Place:
        _, held_def, has_held := inv.inventory_get_active_hand_item(&pl.inventory, s.item_view)
        if !has_held || held_def.place_block == 0 do return
        out = interact.interact_place_block(&s.store, &s.ext_store, s.blocks_view, s.gp_view, coord, p.face, held_def.place_block, pos, eye, psize)
    case .Activate:
        out = interact.interact_activate_block(&s.store, &s.ext_store, s.blocks_view, s.gp_view, coord, pos, eye, psize)
    }

    switch out.kind {
    case .Mining_Progress:
        send_pkt(s, ep, s.net_ids.block_mining_progress, io.Packet_Block_Mining_Progress{
            entity_id = u32(pl.entity), coord = p.coord, progress = out.mining_progress, active = true,
        }, io.encode_Packet_Block_Mining_Progress)

    case .Block_Broken, .Block_Placed, .Active_Toggled:
        sync := op_apply_block_outcome(&pl.inventory, &pl.activity, out, s.item_view)
        if sync.sync_hotbar {
            if upd, u_ok := op_inv_selected_slot_update(&pl.inventory); u_ok {
                send_pkt(s, ep, s.net_ids.inventory_slot, upd, io.encode_Packet_Inventory_Slot_Update)
            }
        }
        if sync.sync_inventory {
            tmp_exts := server_mem_temp_wire_exts(len(pl.inventory.extensions))
            send_pkt(s, ep, s.net_ids.inventory_sync, op_inv_to_net_sync(&pl.inventory, tmp_exts), io.encode_Packet_Inventory_Sync)
        }
        if out.changed_count > 0 {
            raw_blocks := server_mem_temp_u16(out.changed_count)
            interact.op_read_changed_blocks(&s.store, out.changed_coords[:out.changed_count], raw_blocks)
            deltas := server_mem_temp_block_deltas(out.changed_count)
            op_pack_block_deltas(out.changed_coords[:out.changed_count], raw_blocks, deltas)
            if len(deltas) == 1 {
                broadcast_pkt(s, s.net_ids.block_delta, io.Packet_Block_Delta{coord = deltas[0].coord, new_block = deltas[0].new_block}, io.encode_Packet_Block_Delta)
            } else {
                broadcast_pkt(s, s.net_ids.block_batch_delta, io.Packet_Block_Batch_Delta{deltas = deltas}, io.encode_Packet_Block_Batch_Delta)
            }
        }
        pl.sheet_dirty   |= sync.dirty_flags
        pl.profile_dirty |= sync.dirty_flags

    case .Open_Extended_UI:
        slots_buf: [ct.EXTENDED_BANK_SLOTS * 2]io.Item_Slot
        if kind, paired, total, has := interact.op_fill_chest_open_slots(&s.ext_store, out.open_coord, slots_buf[:]); has {
            pl.open_chest_valid = true
            pl.open_chest_coord = out.open_coord
            send_pkt(s, ep, s.net_ids.chest_open, io.Packet_Chest_Open{
                coord = op_coord_to_wire(out.open_coord), kind = kind, is_paired = paired, slots = slots_buf[:total],
            }, io.encode_Packet_Chest_Open)
        }

    case .None, .Denied_Reach, .Denied_Tier, .Denied_Blocked_By_Entity:
    }
}

handle_chest_action :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Chest_Action) {
    pl, ok := &s.players[ep]
    if !ok do return

    if p.action == .Close {
        pl.open_chest_valid = false
        return
    }
    coord := op_wire_to_coord(p.coord)
    if !pl.open_chest_valid || pl.open_chest_coord != coord do return

    chest_item, has_chest := interact.chest_peek_slot(&s.ext_store, coord, int(p.chest_slot))
    cap, valid := op_validate_chest_transfer(&pl.inventory, int(p.player_slot), chest_item, has_chest, p.to_player, s.item_view)
    if !valid do return

    if new_chest_item, moved := interact.chest_apply_slot_transfer(&s.ext_store, coord, int(p.chest_slot), &pl.inventory.slots[p.player_slot], cap, p.to_player); moved {
        inv.inventory_sync_capacities_in_place(&pl.inventory, s.item_view)
        pl.sheet_dirty   = true
        pl.profile_dirty = true
        send_pkt(s, ep, s.net_ids.inventory_slot, io.Packet_Inventory_Slot_Update{
            slot = p.player_slot, item = pl.inventory.slots[p.player_slot],
        }, io.encode_Packet_Inventory_Slot_Update)

        upd := io.Packet_Chest_Slot_Update{coord = p.coord, chest_slot = p.chest_slot, item = new_chest_item}
        for viewer_ep, viewer in s.players {
            if viewer.open_chest_valid && viewer.open_chest_coord == coord {
                send_pkt(s, viewer_ep, s.net_ids.chest_slot, upd, io.encode_Packet_Chest_Slot_Update)
            }
        }
    }
}

verify_and_apply_move :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Move) {
    pl, exists := &s.players[ep]
    if !exists || p.entity_id != u32(pl.entity) do return

    current_q, pos_ok := cr.get_entity_position(&s.entities, pl.entity)
    size_4d, bb_ok    := cr.get_entity_aabb(&s.entities, pl.entity)
    if !pos_ok || !bb_ok do return

    st, st_ok := cr.get_entity_stats(&s.entities, pl.entity)
    verdict := op_validate_move(current_q, p.pos, 1.0 / f64(TICK_RATE), st.stamina, st_ok)
    if verdict.kind != .Ok {
        rollback_client_position(s, ep, pl.entity, current_q)
        return
    }

    test_pos  := ct.Position_component{p.pos[0], p.pos[1], p.pos[2], p.pos[3]}
    test_size := ct.AABB_component{size_4d[0], size_4d[1], size_4d[2], size_4d[3]}
    if physics.components_overlaps_solid(test_pos, test_size, &s.store, s.blocks_view) {
        rollback_client_position(s, ep, pl.entity, current_q)
        return
    }

    is_grounded := physics.is_components_grounded(test_pos, test_size, &s.store, s.blocks_view)
    cr.set_entity_position(&s.entities, pl.entity, p.pos)

    morph_ptr, _ := cr.get_entity_morphology(&s.entities, pl.entity)
    sheet        := inv.inventory_compute_stat_sheet(&pl.inventory, st, s.item_view)
    eff          := op_apply_verified_move(pl.entity, current_q, p.pos, is_grounded, verdict, &st, &pl.training, morph_ptr, sheet.equip_load)

    if eff.stats_changed {
        cr.set_entity_stats(&s.entities, pl.entity, st)
        pl.stats_dirty = true
    }
    if eff.cancel_exercise {
        broadcast_pkt(s, s.net_ids.exercise_state, eff.stop_pkt, io.encode_Packet_Exercise_State)
    }
    pl.profile_dirty = true

    for other_ep, _ in s.players {
        if other_ep != ep do send_pkt(s, other_ep, s.net_ids.move, p, io.encode_Packet_Move)
    }
}

handle_exercise_command :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Exercise_Command) {
    pl, ok := &s.players[ep]
    if !ok do return

    st, st_ok := cr.get_entity_stats(&s.entities, pl.entity)
    if !st_ok do return

    if pkt, allowed := op_try_set_exercise(pl.entity, &pl.training, st, p.kind, p.start); allowed {
        broadcast_pkt(s, s.net_ids.exercise_state, pkt, io.encode_Packet_Exercise_State)
    }
}

save_player_profile :: proc(s: ^Server_State, pl: ^Player) -> bool {
    pos, pos_ok := cr.get_entity_position(&s.entities, pl.entity)
    if !pos_ok do pos = s.spawn_point
    st, st_ok := cr.get_entity_stats(&s.entities, pl.entity)
    if !st_ok do st = ecs.DEFAULT_ENTITY_STATS

    if prof.profile_save(world.WORLD_SAVE_DIR, pl.nickname, pl.auth_pub, pos, st, &pl.inventory) {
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
    if !ok do return
    if p.ext_id == 0 {
        if inv.inventory_select_hotbar(&pl.inventory, p.local_slot) {
            pl.profile_dirty = true
        }
        return
    }
    if ext, e_ok := inv.inventory_get_ext(&pl.inventory, ct.Ext_Id(p.ext_id)); e_ok && p.local_slot < ext.slot_count {
        pl.inventory.selected_ext   = ct.Ext_Id(p.ext_id)
        pl.inventory.selected_local = p.local_slot
        pl.profile_dirty = true
    }
}

handle_inventory_action :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Inventory_Action) {
    pl, ok := &s.players[ep]
    if !ok do return

    c_src, c_dst := inv.inventory_apply_action(&pl.inventory, p.action, p.src_slot, p.dst_slot, p.count, inv.DEFAULT_MAX_STACK, s.item_view)
    if c_src || c_dst {
        inv.inventory_sync_capacities_in_place(&pl.inventory, s.item_view)
        pl.sheet_dirty   = true
        pl.profile_dirty = true
    }
    if c_src && int(p.src_slot) < len(pl.inventory.slots) {
        send_pkt(s, ep, s.net_ids.inventory_slot, io.Packet_Inventory_Slot_Update{slot = p.src_slot, item = pl.inventory.slots[p.src_slot]}, io.encode_Packet_Inventory_Slot_Update)
    }
    if c_dst && int(p.dst_slot) < len(pl.inventory.slots) {
        send_pkt(s, ep, s.net_ids.inventory_slot, io.Packet_Inventory_Slot_Update{slot = p.dst_slot, item = pl.inventory.slots[p.dst_slot]}, io.encode_Packet_Inventory_Slot_Update)
    }
}

stats_system_step :: proc(s: ^Server_State, dt: f64) {
    for ep, &pl in s.players {
        st, ok := cr.get_entity_stats(&s.entities, pl.entity)
        if !ok do continue

        sheet        := inv.inventory_compute_stat_sheet(&pl.inventory, st, s.item_view)
        morph_ptr, _ := cr.get_entity_morphology(&s.entities, pl.entity)
        anima_ptr, _ := cr.get_soul_anima(&s.entities, pl.soul_id)

        eff := op_step_player_stats_and_training(&pl, &st, sheet.equip_load, morph_ptr, anima_ptr, dt)
        if eff.rebake_morph && morph_ptr != nil {
            soma, mat := catalog.op_bake_body_parts(morph_ptr)
            cr.set_entity_soma_summary(&s.entities, pl.entity, soma)
            cr.set_entity_materia(&s.entities, pl.entity, mat)
        }
        if eff.stats_changed   do cr.set_entity_stats(&s.entities, pl.entity, st)
        if eff.stop_exercise   do broadcast_pkt(s, s.net_ids.exercise_state, eff.stop_pkt, io.encode_Packet_Exercise_State)
        if eff.send_training   do send_pkt(s, ep, s.net_ids.training_progress, eff.training_pkt, io.encode_Packet_Training_Progress)
        if eff.send_stats_sync do send_pkt(s, ep, s.net_ids.stats_sync, eff.stats_pkt, io.encode_Packet_Stats_Sync)
    }
}

@(private = "file")
sweep_expired_pending_auths :: proc(s: ^Server_State) {
    tmp: [64]net.Endpoint
    n := op_collect_expired_pending_auths(&s.pending_auths, s.tick_counter, auth.AUTH_PENDING_TTL_TICKS, tmp[:])
    for i in 0 ..< n do server_mem_pending_remove(s, tmp[i])
}

@(private = "file")
send_pkt_temp_session :: proc(
s: ^Server_State,
ep: net.Endpoint,
sess: ^auth.Session_Cipher,
pid: io.Packet_Id,
pkt: $T,
encode_fn: proc(buf: ^[dynamic]byte, p: T, ctx: ^io.Codec_Context) -> bool,
) {
    if wire, ch, ok := io.packet_pack(&s.net_reg, &s.wire_scratch, pid, pkt, encode_fn); ok {
        server_mem_ensure_crypto_scratch(s, len(wire) + auth.AUTH_AEAD_OVERHEAD)
        if sealed, s_ok := auth.session_seal(sess, ch, wire, s.crypto_scratch[:]); s_ok {
            network.outbox_to(&s.outbox, ep, ch, sealed)
        }
    }
}

@(private = "file")
handle_auth_hello :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Auth_Hello) {
    if len(s.pending_auths) >= auth.AUTH_MAX_PENDING {
        sweep_expired_pending_auths(s)
        if len(s.pending_auths) >= auth.AUTH_MAX_PENDING do return
    }

    if !io.protocol_compatible(p.protocol_version, p.protocol_hash) {
        reject_join(s, ep, "Несовместимая версия или схема протокола")
        return
    }
    hello := auth.Msg_Client_Hello{
        protocol_version = p.protocol_version,
        protocol_hash    = p.protocol_hash,
        client_eph_pub   = p.client_eph_pub,
        client_nonce     = p.client_nonce,
    }
    ch, pending, ok := auth.server_handle_hello(&s.auth_id, io.PROTOCOL_VERSION, io.PROTOCOL_HASH, hello, s.tick_counter)
    if !ok {
        reject_join(s, ep, "Несовместимая версия протокола или невалидный ключ")
        return
    }

    server_mem_pending_put(s, ep, pending)
    send_pkt(s, ep, s.net_ids.auth_challenge, io.Packet_Auth_Challenge{
        server_eph_pub = ch.server_eph_pub,
        server_nonce   = ch.server_nonce,
        server_pub     = ch.server_pub,
        server_sig     = ch.server_sig,
    }, io.encode_Packet_Auth_Challenge)
}

@(private = "file")
server_init_builtin_items :: proc(s: ^Server_State) {

    total_blocks := registers.id_count(&s.blocks.blocks.ids)
    // 1. Для каждого блока (кроме air=0) создаём соответствующий Item_Def с тем же id
    for i in 1 ..< total_blocks {
        blk_name := registers.id_name(&s.blocks.blocks.ids, ct.Block(i))
        server_mem_push_item_def(s, ct.Item_Def{
            name        = blk_name,
            max_stack   = 64,
            slot_tags   = {.Common_Item, .Block_Item, .Main_Hand, .Off_Hand},
            place_block = ct.Block(i),
        })
    }

    // 2. Инструмент (кирка), рюкзак, артефакт и сырьё для тигля
    pick_id := server_mem_push_item_def(s, ct.Item_Def{
        name      = "base:stone_pickaxe",
        max_stack = 1,
        slot_tags = {.Common_Item, .Tool, .Main_Hand, .Off_Hand},
        dig_power = 3.5,
        dig_tier  = 2,
    })
    _ = server_mem_push_item_def(s, ct.Item_Def{
        name           = "base:leather_backpack",
        max_stack      = 1,
        slot_tags      = {.Common_Item, .Backpack},
        backpack_slots = 9,
    })
    _ = server_mem_push_item_def(s, ct.Item_Def{
        name                 = "base:thaumic_belt",
        max_stack            = 1,
        slot_tags            = {.Common_Item, .Artifact},
        artifact_slots_bonus = 2,
    })

    mat_id1: ct.Material_ID = s.artifice_state.catalog[0].id if s.artifice_state.catalog_count > 0 else 1
    ingot_id := server_mem_push_item_def(s, ct.Item_Def{
        name        = "base:raw_alloy",
        max_stack   = 64,
        slot_tags   = {.Common_Item, .Material},
        material_id = mat_id1,
    })

    server_mem_push_blueprint(s, "Stone Pickaxe", .Crude_Form, pick_id, 1, {
        {item_id = u16(s.blocks.core_ids.stone), count = 3},
        {item_id = ingot_id, count = 2},
    })
}

@(private = "file")
handle_auth_join :: proc(s: ^Server_State, ep: net.Endpoint, p: io.Packet_Auth_Join) {
    pending, has_pending := &s.pending_auths[ep]
    if !has_pending || s.tick_counter - pending.created_tick > auth.AUTH_PENDING_TTL_TICKS {
        server_mem_pending_remove(s, ep)
        reject_join(s, ep, "Время рукопожатия истекло, повторите вход")
        return
    }

    sealed := p.sealed_auth
    nick_buf: [auth.AUTH_MAX_NICK_LEN]u8
    nick_bytes, player_pub, sess, status := auth.server_verify_auth(
    pending, s.auth_id.server_pub, sealed[:], nil, nick_buf[:],
    )

    server_mem_pending_remove(s, ep)

    if status != .Ok {
        reject_join(s, ep, "Ошибка криптографической проверки входа")
        return
    }

    nick := string(nick_bytes)
    if !prof.is_valid_nickname(nick) {
        send_pkt_temp_session(s, ep, &sess, s.net_ids.join_reject, io.Packet_Join_Reject{reason = "Недопустимый никнейм"}, io.encode_Packet_Join_Reject)
        auth.session_destroy(&sess)
        return
    }
    if op_is_nickname_online(&s.players, nick, ep) {
        send_pkt_temp_session(s, ep, &sess, s.net_ids.join_reject, io.Packet_Join_Reject{reason = "Игрок с таким ником уже в сети"}, io.encode_Packet_Join_Reject)
        auth.session_destroy(&sess)
        return
    }

    // Если клиент переподключился с того же ep после краша до таймаута
    if old, exists := &s.players[ep]; exists {
        save_player_profile(s, old)
        despawn_entity_and_soul(&s.entities, old.entity)
        server_mem_player_remove(s, ep)
    }

    loaded_prof, found, load_ok := prof.profile_load(world.WORLD_SAVE_DIR, nick)
    if !load_ok {
        send_pkt_temp_session(s, ep, &sess, s.net_ids.join_reject, io.Packet_Join_Reject{reason = "Не удалось загрузить профиль"}, io.encode_Packet_Join_Reject)
        auth.session_destroy(&sess)
        return
    }
    defer prof.profile_destroy(&loaded_prof)

    pub_hex_buf: [auth.AUTH_PUB_HEX_LEN]u8
    pub_hex := auth.op_pub_to_hex(player_pub, pub_hex_buf[:])

    player_inv: inv.Inventory
    if found {
        stored_pub, pub_ok := auth.op_hex_to_pub(loaded_prof.auth_pub)
        if !pub_ok || !auth.op_pub_equal(player_pub, stored_pub) {
            send_pkt_temp_session(s, ep, &sess, s.net_ids.join_reject, io.Packet_Join_Reject{reason = "Неверный пароль для этого персонажа"}, io.encode_Packet_Join_Reject)
            auth.session_destroy(&sess)
            return
        }
        if !restore_inv_from_profile(&loaded_prof, &player_inv, s.item_view) {
            send_pkt_temp_session(s, ep, &sess, s.net_ids.join_reject, io.Packet_Join_Reject{reason = "Не удалось восстановить инвентарь"}, io.encode_Packet_Join_Reject)
            auth.session_destroy(&sess)
            return
        }
    } else {
        if !inv.inventory_init_standard(&player_inv) {
            send_pkt_temp_session(s, ep, &sess, s.net_ids.join_reject, io.Packet_Join_Reject{reason = "Не удалось инициализировать инвентарь"}, io.encode_Packet_Join_Reject)
            auth.session_destroy(&sess)
            return
        }
        inv.inventory_give_starter_kit(&player_inv)
        loaded_prof = prof.profile_create_default(nick, pub_hex, s.spawn_point)
    }

    spawn_quants := op_clamp_spawn_y(world.Quant_Pos(loaded_prof.pos), s.spawn_point)
    world.world_ensure_column_loaded(&s.store, &s.gen, spawn_quants, 1)

    entity, soul_id, spawn_ok := spawn_entity_from_spec(&s.entities, catalog.get_default_spec(.Human), spawn_quants)
    if !spawn_ok {
        inv.inventory_destroy(&player_inv)
        send_pkt_temp_session(s, ep, &sess, s.net_ids.join_reject, io.Packet_Join_Reject{reason = "Не удалось создать сущность игрока"}, io.encode_Packet_Join_Reject)
        auth.session_destroy(&sess)
        return
    }

    ecs_stats := prof.save_to_ecs_stats(loaded_prof.stats)
    cr.set_entity_stats(&s.entities, entity, ecs_stats)

    server_mem_player_set(s, ep, loaded_prof.nickname, pub_hex, entity, player_inv, sess, !found)
    pl_ptr := &s.players[ep]
    pl_ptr.soul_id = soul_id
    if !found do save_player_profile(s, pl_ptr)

    fmt.println("[Server] Игрок вошёл (auth OK):", pl_ptr.nickname, "| профиль из файла:", found)
    spawn_pos := io.Position{spawn_quants[0], spawn_quants[1], spawn_quants[2], spawn_quants[3]}

    send_pkt(s, ep, s.net_ids.join_accept, op_build_join_accept(entity), io.encode_Packet_Join_Accept)
    sync_catalogs_to_client(s, ep)
    send_pkt(s, ep, s.net_ids.spawn, io.Packet_Spawn{entity_id = u32(entity), entity_type = 1, pos = spawn_pos}, io.encode_Packet_Spawn)
    send_pkt(s, ep, s.net_ids.stats_sync, io.Packet_Stats_Sync{entity_id = u32(entity), stats = prof.ecs_stats_to_net(ecs_stats)}, io.encode_Packet_Stats_Sync)
    tmp_exts := server_mem_temp_wire_exts(len(pl_ptr.inventory.extensions))
    send_pkt(s, ep, s.net_ids.inventory_sync, op_inv_to_net_sync(&pl_ptr.inventory, tmp_exts), io.encode_Packet_Inventory_Sync)

    for other_ep, other_pl in s.players {
        if other_ep == ep do continue
        if other_q, ok := cr.get_entity_position(&s.entities, other_pl.entity); ok {
            send_pkt(s, ep, s.net_ids.spawn, io.Packet_Spawn{entity_id = u32(other_pl.entity), entity_type = 1, pos = io.Position(other_q)}, io.encode_Packet_Spawn)
        }
        send_pkt(s, other_ep, s.net_ids.spawn, io.Packet_Spawn{entity_id = u32(entity), entity_type = 1, pos = spawn_pos}, io.encode_Packet_Spawn)
    }
}

@(private = "file")
handle_chunk_request :: proc(s: ^Server_State, ep: net.Endpoint, coord: ck.Chunk_Coord, is_4d: bool) {
    ch := cr.chunk_find(&s.store, coord)
    if ch == nil do ch = world.chunk_load_or_generate(&s.store, coord, &s.gen, world.WORLD_SAVE_DIR)
    if ch == nil do return

    if is_4d {
        send_pkt(s, ep, s.net_ids.chunk_4d, io.Packet_Chunk_4D{coord = {coord.x, coord.y, coord.z, coord.w}, blocks = op_chunk_blocks(ch)}, io.encode_Packet_Chunk_4D)
    } else {
        send_pkt(s, ep, s.net_ids.chunk, io.Packet_Chunk{coord = {coord.x, coord.y, coord.z}, blocks = op_chunk_blocks(ch)}, io.encode_Packet_Chunk)
    }
}

server_apply_inbox :: proc(s: ^Server_State) {
    for &ev in s.inbox.events {
        #partial switch ev.type {
        case .Client_Connected:
            fmt.println("[Server] Клиент подключился:", ev.endpoint)

        case .Client_Disconnected:
            fmt.println("[Server] Клиент отключился:", ev.endpoint)
            server_mem_pending_remove(s, ev.endpoint)
            if pl, ok := &s.players[ev.endpoint]; ok {
                save_player_profile(s, pl)
                despawn_entity_and_soul(&s.entities, pl.entity)
                server_mem_player_remove(s, ev.endpoint)
            }


        case .Data_Received:
            payload := ev.payload
            is_authed := false
            if pl, ok := &s.players[ev.endpoint]; ok && pl.session.active {
                server_mem_ensure_crypto_scratch(s, len(ev.payload))
                if plain, d_ok := auth.session_open(&pl.session, ev.channel, ev.payload, s.crypto_scratch[:]); d_ok {
                    payload = plain
                    is_authed = true
                } else {
                // Допускаем только повторное рукопожатие при быстром реконнекте после краша клиента
                    r_pid, r_body, r_ok := io.op_read_packet_id(ev.payload)
                    if r_ok && r_pid == s.net_ids.auth_hello {
                        if p, p_ok := io.decode_Packet_Auth_Hello(r_body); p_ok do handle_auth_hello(s, ev.endpoint, p)
                    } else if r_ok && r_pid == s.net_ids.auth_join && (ev.endpoint in s.pending_auths) {
                        if p, p_ok := io.decode_Packet_Auth_Join(r_body); p_ok do handle_auth_join(s, ev.endpoint, p)
                    }
                    continue
                }
            }

            pid, body, pid_ok := io.op_read_packet_id(payload)
            if !pid_ok || !io.op_packet_allowed(&s.net_reg, pid, .From_Client) do continue

            if !is_authed {
                switch pid {
                case s.net_ids.auth_hello:
                    if p, ok := io.decode_Packet_Auth_Hello(body); ok do handle_auth_hello(s, ev.endpoint, p)
                case s.net_ids.auth_join:
                    if p, ok := io.decode_Packet_Auth_Join(body); ok do handle_auth_join(s, ev.endpoint, p)
                }
                continue
            }

            switch pid {
            case s.net_ids.auth_hello, s.net_ids.auth_join:
            // Игнорируем auth-пакеты внутри уже активной сессии
            case s.net_ids.move:
                if p, ok := io.decode_Packet_Move(body); ok do verify_and_apply_move(s, ev.endpoint, p)
            case s.net_ids.chat:
                if p, ok := io.decode_Packet_Chat(body); ok {
                    defer io.destroy_Packet_Chat(&p)
                    broadcast_pkt(s, s.net_ids.chat, p, io.encode_Packet_Chat)
                }
            case s.net_ids.chunk_request:
                if p, ok := io.decode_Packet_Need_Chunk(body); ok do handle_chunk_request(s, ev.endpoint, {p.x, p.y, p.z, 0}, false)
            case s.net_ids.chunk_request_4d:
                if p, ok := io.decode_Packet_Need_Chunk_4D(body); ok do handle_chunk_request(s, ev.endpoint, {p.x, p.y, p.z, p.w}, true)
            case s.net_ids.select_slot:
                if p, ok := io.decode_Packet_Select_Slot(body); ok do handle_select_slot(s, ev.endpoint, p)
            case s.net_ids.inventory_action:
                if p, ok := io.decode_Packet_Inventory_Action(body); ok do handle_inventory_action(s, ev.endpoint, p)
            case s.net_ids.artifice_synthesize:
                if p, ok := io.decode_Packet_Artifice_Synthesize(body); ok do handle_artifice_synthesize(s, ev.endpoint, p)
            case s.net_ids.block_action:
                if p, ok := io.decode_Packet_Block_Action(body); ok do handle_block_action(s, ev.endpoint, p)
            case s.net_ids.chest_action:
                if p, ok := io.decode_Packet_Chest_Action(body); ok do handle_chest_action(s, ev.endpoint, p)
            case s.net_ids.exercise_command:
                if p, ok := io.decode_Packet_Exercise_Command(body); ok do handle_exercise_command(s, ev.endpoint, p)
            case s.net_ids.soul_action:
                if p, ok := io.decode_Packet_Soul_Action(body); ok do _ = p
            case:
                io.packet_dispatch(&s.net_reg, ev.endpoint, payload, .From_Client, s, server_reply_cb)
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

    if s.tick_counter % TICK_RATE == 0 && len(s.pending_auths) > 0 {
        sweep_expired_pending_auths(s)
    }

    physics.system_step(&s.entities, &s.store, s.blocks_view, dt)
    stats_system_step(s, dt)

    for &m in s.mods {
        if m.on_tick != nil do m.on_tick(m.state, dt, s.blocks_view)
    }

    if s.tick_counter % AUTOSAVE_INTERVAL_TICKS == 0 do save_all_players(s, only_dirty = true)

    network.outbox_flush_server(&s.outbox, &s.conn)
    free_all(context.temp_allocator)
}

console_input_worker :: proc(t: ^thread.Thread) {
    running := cast(^bool)t.data
    buf: [256]u8

    for sync.atomic_load(running) {
        n, ok := res_read_stdin(buf[:])
        if !ok do break
        if op_is_stop_command(string(buf[:n])) {
            fmt.println("[server] Получена команда остановки...")
            sync.atomic_store(running, false)
            break
        }
    }
}

@(private = "file")
restore_inv_from_profile :: proc(loaded_prof: ^prof.Player_Profile, player_inv: ^inv.Inventory, view: ct.Item_Read_View) -> bool {
    if !inv.inventory_init_empty(player_inv, context.allocator, len(loaded_prof.inventory), len(loaded_prof.extensions), 256) {
        return false
    }
    for &e in loaded_prof.extensions {
        masks_tmp := make([]ct.Slot_Accept_Mask, len(e.slot_masks), context.temp_allocator)
        for m, mi in e.slot_masks do masks_tmp[mi] = transmute(ct.Slot_Accept_Mask)m

        assigned_id, ok := inv.inventory_add_extension(player_inv, inv.Ext_Desc{
            kind               = e.kind,
            name               = e.name,
            flags              = transmute(ct.Ext_Flags)e.flags,
            priority           = e.priority,
            slot_cap           = e.slot_cap,
            slot_count         = e.slot_count,
            explicit_count     = true,
            accept_mask        = transmute(ct.Slot_Accept_Mask)e.accept_mask,
            slot_masks         = masks_tmp,
            max_stack_override = e.max_stack_override,
            owner_ext          = ct.Ext_Id(e.owner_ext),
            owner_slot         = e.owner_slot,
            aux                = e.aux,
        })
        if !ok {
            inv.inventory_destroy(player_inv)
            return false
        }
        if len(e.data) > 0 && !inv.inventory_ext_set_bytes(player_inv, assigned_id, e.data) {
            inv.inventory_destroy(player_inv)
            return false
        }
        inv.op_restore_ext_metadata(player_inv, assigned_id, ct.Ext_Id(e.id), e.slot_count)
    }
    inv.op_restore_inv_header(player_inv, loaded_prof.next_ext_id, ct.Ext_Id(loaded_prof.selected_ext), loaded_prof.selected_local)
    op_apply_profile_items(loaded_prof, player_inv)
    inv.inventory_sync_capacities_in_place(player_inv, view)
    return true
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

    fmt.println("[server] порт", SERVER_PORT, "| чанков в мире:", cr.chunk_store_count(&state.store), "| тик", TICK_RATE, "Гц")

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