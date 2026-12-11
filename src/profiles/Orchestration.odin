package profiles

import "core:fmt"
import ct "../contracts"

profile_create_default :: proc(
nick, hash_key: string,
spawn_pos: ct.Quant_Pos,
starter_inv := ct.Inventory{},
) -> (Player_Profile, ct.Inventory) {
    prof := Player_Profile{
        version       = PROFILE_VERSION,
        pos           = spawn_pos,
        stats         = ecs_stats_to_save(ct.DEFAULT_ENTITY_STATS),
        selected_slot = starter_inv.selected_slot,
    }
    mem_profile_alloc_strings(&prof, nick, hash_key)
    return prof, starter_inv
}

profile_load :: proc(save_dir, nick: string) -> (prof: Player_Profile, player_inv: ct.Inventory, found: bool, ok: bool) {
    path := res_profile_path(save_dir, nick)
    defer delete(path)

    if !res_file_exists(path) do return {}, {}, false, true

    raw, read_err := res_file_read(path)
    if read_err != nil {
        fmt.eprintfln("[Profiles] Ошибка чтения %s: %v", path, read_err)
        return {}, {}, true, false
    }
    defer mem_bytes_free(raw)

    if uerr := res_json_unmarshal_profile(raw, &prof); uerr != nil {
        fmt.eprintfln("[Profiles] Повреждённый профиль %s: %v", path, uerr)
        profile_destroy(&prof)
        return {}, {}, true, false
    }

    op_apply_loaded_inventory(&prof, &player_inv)
    return prof, player_inv, true, true
}

profile_save :: proc(
save_dir, nick, hash_key: string,
pos: ct.Quant_Pos,
stats: ct.Entity_Stats,
player_inv: ^ct.Inventory,
) -> bool {
    items := mem_items_alloc_for_save(player_inv)
    defer mem_items_free(items)

    file_data := Player_Profile{
        version       = PROFILE_VERSION,
        nickname      = nick,
        hash_key      = hash_key,
        pos           = pos,
        stats         = ecs_stats_to_save(stats),
        selected_slot = player_inv.selected_slot,
        inventory     = items,
    }

    encoded, merr := res_json_marshal_profile(file_data)
    if merr != nil {
        fmt.eprintfln("[Profiles] Ошибка сериализации %s: %v", nick, merr)
        return false
    }
    defer mem_bytes_free(encoded)

    path := res_profile_path(save_dir, nick)
    defer delete(path)

    if werr := res_file_write(path, encoded); werr != nil {
        fmt.eprintfln("[Profiles] Ошибка записи %s: %v", path, werr)
        return false
    }
    return true
}