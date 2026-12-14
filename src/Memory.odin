package main

import "core:net"
import "core:os"
import "core:strings"
import "ecs"
import inv "inventory"
import ct "contracts"
import io "server_io"
import ck "chunk"
import "../auth"
import "../network"


// ============================================================================
// [Memory :: Physical] — Контейнеры и строки корневого Server_State
// ============================================================================

server_mem_init :: proc(s: ^Server_State) -> bool {
    if s == nil do return false
    s.players           = make(map[net.Endpoint]Player)
    s.item_defs         = make([dynamic]ct.Item_Def)
    s.crafted_instances = make([dynamic]ct.Crafted_Instance_Def)
    s.blueprints        = make([dynamic]ct.Craft_Blueprint_Def)
    s.pending_auths  = make(map[net.Endpoint]auth.Pending_Handshake)
    s.crypto_scratch = make([dynamic]byte, network.MAX_MESSAGE_SIZE + auth.AUTH_AEAD_OVERHEAD)

    // Индекс 0 в crafted_instances зарезервирован (meta == 0 означает обычный предмет)
    append(&s.crafted_instances, ct.Crafted_Instance_Def{})
    // Индекс 0 в item_defs зарезервирован под пустой слот
    append(&s.item_defs, ct.Item_Def{})

    s.init_flags.mem_inited = true
    return true
}

server_mem_exit :: proc(s: ^Server_State) {
    if s == nil do return

    // В server_mem_exit:
    for ep in s.players {
        if pl, ok := &s.players[ep]; ok {
            auth.session_destroy(&pl.session)
            inv.inventory_destroy(&pl.inventory)
            delete(pl.nickname)
            delete(pl.auth_pub)
        }
    }
    delete(s.players)
    s.players = nil

    for ep in s.pending_auths {
        if p, ok := &s.pending_auths[ep]; ok do auth.op_zero_pending(p)
    }
    delete(s.pending_auths)
    s.pending_auths = nil

    delete(s.crypto_scratch)
    s.crypto_scratch = nil

    for it in s.item_defs do delete(it.name)
    delete(s.item_defs)
    s.item_defs = nil

    delete(s.crafted_instances)
    s.crafted_instances = nil

    for bp in s.blueprints {
        delete(bp.name)
        delete(bp.ingredients)
    }
    delete(s.blueprints)
    s.blueprints = nil
    s.item_view = {}

    delete(s.gp_dig)
    delete(s.gp_active)
    delete(s.gp_extended)
    s.gp_dig, s.gp_active, s.gp_extended = nil, nil, nil
    s.gp_view = {}

    // ... остальная очистка mods, net_channels, wire_scratch, mod_asset_dirs как у вас
    s.init_flags.mem_inited = false
}

server_mem_resize_gameplay_tables :: proc(s: ^Server_State, block_count: int) -> bool {
    if s == nil || block_count <= 0 do return false
    resize(&s.gp_dig, block_count)
    resize(&s.gp_active, block_count)
    resize(&s.gp_extended, block_count)
    s.gp_view = ct.Block_Gameplay_View{
        dig      = s.gp_dig[:],
        active   = s.gp_active[:],
        extended = s.gp_extended[:],
    }
    return true
}

server_mem_sync_item_view :: proc(s: ^Server_State) {
    if s == nil do return
    s.item_view = ct.Item_Read_View{
        items      = s.item_defs[:],
        instances  = s.crafted_instances[:],
        blueprints = s.blueprints[:],
    }
}

server_mem_push_item_def :: proc(s: ^Server_State, def: ct.Item_Def) -> u16 {
    if s == nil do return 0
    d := def
    d.id   = u16(len(s.item_defs))
    d.name = strings.clone(def.name)
    append(&s.item_defs, d)
    server_mem_sync_item_view(s)
    return d.id
}

server_mem_push_blueprint :: proc(s: ^Server_State, name: string, min_depth: ct.Artifice_Depth, res_id, res_cnt: u16, ingr: []ct.Blueprint_Ingredient) {
    if s == nil do return
    owned_ingr := make([]ct.Blueprint_Ingredient, len(ingr))
    copy(owned_ingr, ingr)
    append(&s.blueprints, ct.Craft_Blueprint_Def{
        id             = u16(len(s.blueprints) + 1),
        name           = strings.clone(name),
        min_depth      = min_depth,
        result_item_id = res_id,
        result_count   = res_cnt,
        ingredients    = owned_ingr,
    })
    server_mem_sync_item_view(s)
}

server_mem_push_crafted_instance :: proc(s: ^Server_State, inst: ct.Crafted_Instance_Def) -> (meta_id: u16, ok: bool) {
    if s == nil || len(s.crafted_instances) >= int(max(u16)) do return 0, false
    meta_id = u16(len(s.crafted_instances))
    append(&s.crafted_instances, inst)
    server_mem_sync_item_view(s)
    return meta_id, true
}

server_mem_register_mod :: proc(s: ^Server_State, mod: Mod_Desc) {
    if s == nil do return
    append(&s.mods, mod)
}

server_mem_player_set :: proc(
s: ^Server_State,
ep: net.Endpoint,
nickname, auth_pub: string,
entity: ecs.Entity,
inventory: inv.Inventory,
session: auth.Session_Cipher,
profile_dirty: bool,
) {
    if s == nil do return
    if old, exists := &s.players[ep]; exists {
        auth.session_destroy(&old.session)
        inv.inventory_destroy(&old.inventory)
        delete(old.nickname)
        delete(old.auth_pub)
    }
    s.players[ep] = Player{
        nickname      = strings.clone(nickname),
        auth_pub      = strings.clone(auth_pub),
        entity        = entity,
        inventory     = inventory,
        session       = session,
        profile_dirty = profile_dirty,
    }
}

server_mem_player_remove :: proc(s: ^Server_State, ep: net.Endpoint) {
    if s == nil do return
    if old, exists := &s.players[ep]; exists {
        auth.session_destroy(&old.session)
        inv.inventory_destroy(&old.inventory)
        delete(old.nickname)
        delete(old.auth_pub)
        delete_key(&s.players, ep)
    }
}

server_mem_sync_net_channels :: proc(s: ^Server_State) {
    if s == nil do return
    resize(&s.net_channels, len(s.net_reg.ch_specs))
    for ch, i in s.net_reg.ch_specs {
        s.net_channels[i] = {
            id                   = u8(ch.id),
            reliable             = ch.reliable,
            ordered              = ch.ordered,
            priority             = ch.priority,
            bandwidth_budget_bps = ch.bandwidth_budget_bps,
        }
    }
}

// ============================================================================
// [Memory :: Resources] — Файлы, директории модов, stdin
// ============================================================================

res_path_exists :: proc(path: string) -> bool {
    return len(path) > 0 && os.exists(path)
}

res_ensure_dir :: proc(path: string) {
    if len(path) > 0 && !os.exists(path) {
        os.make_directory(path)
    }
}

res_discover_mod_block_dirs :: proc(mods_root: string, out: ^[dynamic]string) {
    if out == nil || len(mods_root) == 0 || !os.is_dir(mods_root) do return

    w := os.walker_create(mods_root)
    defer os.walker_destroy(&w)

    for info in os.walker_walk(&w) {
        if _, werr := os.walker_error(&w); werr != nil do continue
        if info.type == .Directory && info.name == "blocks" {
            append(out, strings.clone(info.fullpath))
        }
    }
}

res_read_stdin :: proc(buf: []u8) -> (n: int, ok: bool) {
    read_n, err := os.read(os.stdin, buf)
    if err != nil || read_n == 0 do return 0, false
    return read_n, true
}

server_mem_chunk_codec_hooks :: proc() -> io.Chunk_Codec_Hooks {
    return io.Chunk_Codec_Hooks{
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
}

server_mem_temp_blueprint_ingredients :: proc(n: int) -> []io.Wire_Blueprint_Ingredient {
    return make([]io.Wire_Blueprint_Ingredient, n, context.temp_allocator)
}

server_mem_temp_block_deltas :: proc(n: int) -> []io.Wire_Block_Delta {
    return make([]io.Wire_Block_Delta, n, context.temp_allocator)
}

server_mem_temp_u16 :: proc(n: int) -> []u16 {
    return make([]u16, n, context.temp_allocator)
}

server_mem_pending_put :: proc(s: ^Server_State, ep: net.Endpoint, p: auth.Pending_Handshake) {
    if s == nil do return
    if old, exists := &s.pending_auths[ep]; exists do auth.op_zero_pending(old)
    s.pending_auths[ep] = p
}

server_mem_pending_remove :: proc(s: ^Server_State, ep: net.Endpoint) {
    if s == nil do return
    if old, exists := &s.pending_auths[ep]; exists {
        auth.op_zero_pending(old)
        delete_key(&s.pending_auths, ep)
    }
}

server_mem_ensure_crypto_scratch :: proc(s: ^Server_State, need: int) {
    if s != nil && len(s.crypto_scratch) < need {
        resize(&s.crypto_scratch, need)
    }
}

server_mem_temp_wire_exts :: proc(n: int) -> []io.Wire_Inventory_Ext {
    return make([]io.Wire_Inventory_Ext, n, context.temp_allocator)
}