package server_io

import "core:mem"

op_read_packet_id :: #force_inline proc "contextless" (raw: []byte) -> (id: Packet_Id, body: []byte, ok: bool) {
    if len(raw) < 2 do return 0, nil, false
    id = Packet_Id(u16(raw[0]) | (u16(raw[1]) << 8))
    return id, raw[2:], true
}

op_read_struct :: #force_inline proc "contextless" (b: []byte, $T: typeid) -> (val: T, ok: bool) {
    if len(b) < size_of(T) do return {}, false
    mem.copy(&val, raw_data(b), size_of(T))
    return val, true
}

op_packet_lookup :: #force_inline proc "contextless" (r: ^Net_Registry, name: string) -> (Packet_Id, bool) {
    if r == nil do return 0, false
    return r.pkt_by_name[name]
}

op_channel_lookup :: #force_inline proc "contextless" (r: ^Net_Registry, name: string) -> (Channel_Id, bool) {
    if r == nil do return 0, false
    return r.ch_by_name[name]
}

op_packet_allowed :: #force_inline proc "contextless" (r: ^Net_Registry, id: Packet_Id, origin: Packet_Origin) -> bool {
    if r == nil || int(id) == 0 || int(id) >= len(r.pkt_specs) do return false
    switch r.pkt_specs[id].direction {
    case .Both:             return true
    case .Client_To_Server: return origin == .From_Client
    case .Server_To_Client: return origin == .From_Server
    }
    return false
}

op_packet_channel :: #force_inline proc "contextless" (r: ^Net_Registry, id: Packet_Id) -> u8 {
    if r == nil || int(id) >= len(r.pkt_specs) do return 0
    return u8(r.pkt_specs[id].channel)
}

op_resolve_core_packet_ids :: proc(r: ^Net_Registry, ids: ^Core_Packet_Ids) -> bool {
    Entry :: struct { name: string, dst: ^Packet_Id }
    table := [?]Entry{
        {"base:auth_hello",        &ids.auth_hello},
        {"base:spawn",                  &ids.spawn},
        {"base:move",                   &ids.move},
        {"base:chat",                   &ids.chat},
        {"base:chunk",                  &ids.chunk},
        {"base:chunk_request",          &ids.chunk_request},
        {"base:view_radius",            &ids.view_radius},
        {"base:join_accept",            &ids.join_accept},
        {"base:join_reject",            &ids.join_reject},
        {"base:stats_sync",             &ids.stats_sync},
        {"base:inventory_sync",         &ids.inventory_sync},
        {"base:inventory_slot",         &ids.inventory_slot},
        {"base:select_slot",            &ids.select_slot},
        {"base:inventory_action",       &ids.inventory_action},
        {"base:chunk_4d",               &ids.chunk_4d},
        {"base:chunk_request_4d",       &ids.chunk_request_4d},
        {"base:client_frame_4d",        &ids.client_frame_4d},
        {"base:despawn",                &ids.despawn},
        {"base:item_def_sync",          &ids.item_def_sync},
        {"base:item_def_name",          &ids.item_def_name},
        {"base:material_def_sync",      &ids.material_def_sync},
        {"base:blueprint_def_sync",     &ids.blueprint_def_sync},
        {"base:catalog_sync_done",      &ids.catalog_sync_done},
        {"base:artifice_synthesize",    &ids.artifice_synthesize},
        {"base:artifice_report",        &ids.artifice_report},
        {"base:crafted_instance_sync",  &ids.crafted_instance_sync},
        {"base:character_sheet_sync",   &ids.character_sheet_sync},
        {"base:block_action",           &ids.block_action},
        {"base:block_mining_progress",  &ids.block_mining_progress},
        {"base:block_delta",            &ids.block_delta},
        {"base:block_batch_delta",      &ids.block_batch_delta},
        {"base:chest_open",             &ids.chest_open},
        {"base:chest_slot",             &ids.chest_slot},
        {"base:chest_action",           &ids.chest_action},
        {"base:entity_materia_sync",    &ids.entity_materia_sync},
        {"base:entity_morphology_sync", &ids.entity_morphology_sync},
        {"base:soul_state_sync",        &ids.soul_state_sync},
        {"base:soul_action",            &ids.soul_action},
        {"base:body_hit_event",         &ids.body_hit_event},
        {"base:vessel_state_sync",      &ids.vessel_state_sync},
        {"base:exercise_command",       &ids.exercise_command},
        {"base:exercise_state",         &ids.exercise_state},
        {"base:training_progress",      &ids.training_progress},
        {"base:auth_challenge", &ids.auth_challenge},
        {"base:auth_join",      &ids.auth_join},
    }
    for e in table {
        pid, ok := op_packet_lookup(r, e.name)
        if !ok do return false
        e.dst^ = pid
    }
    return true
}

