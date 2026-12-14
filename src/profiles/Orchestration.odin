package profiles

import "core:fmt"
import ct "../contracts"

profile_create_default :: proc(
nick, hash_key: string,
spawn_pos: ct.Quant_Pos,
selected_slot: u8 = 0,
) -> Player_Profile {
    prof := Player_Profile{
        version       = PROFILE_VERSION,
        pos           = spawn_pos,
        stats         = ecs_stats_to_save(ct.DEFAULT_ENTITY_STATS),
    }
    mem_profile_alloc_strings(&prof, nick, hash_key)
    return prof
}

profile_load :: proc(save_dir, nick: string) -> (prof: Player_Profile, found: bool, ok: bool) {
    path := res_profile_path(save_dir, nick)
    defer delete(path)

    if !res_file_exists(path) do return {}, false, true

    raw, read_err := res_file_read(path)
    if read_err != nil {
        fmt.eprintfln("[Profiles] Ошибка чтения %s: %v", path, read_err)
        return {}, true, false
    }
    defer mem_bytes_free(raw)

    if uerr := res_json_unmarshal_profile(raw, &prof); uerr != nil {
        fmt.eprintfln("[Profiles] Повреждённый профиль %s: %v", path, uerr)
        profile_destroy(&prof)
        return {}, true, false
    }
    return prof, true, true
}

profile_save :: proc(
save_dir, nick, auth_pub: string,
pos: ct.Quant_Pos,
stats: ct.Entity_Stats,
player_inv: ^ct.Inventory,
) -> bool {
    item_cnt := op_count_nonempty_items(player_inv)
    items := mem_items_alloc(item_cnt)
    defer mem_items_free(items)
    op_fill_items_for_save(player_inv, items)

    ext_cnt := len(player_inv.extensions) if player_inv != nil else 0
    exts := mem_exts_alloc(ext_cnt)
    defer mem_exts_free(exts)
    for i in 0 ..< ext_cnt {
        nl, ml, dl := op_ext_save_sizes(player_inv, i)
        nb, mb, db := mem_ext_alloc_payload(nl, ml, dl)
        op_fill_ext_for_save(player_inv, i, &exts[i], nb, mb, db)
    }

    file_data := Player_Profile{
        version        = PROFILE_VERSION,
        nickname       = nick,
        auth_pub        = auth_pub,
        pos            = pos,
        stats          = ecs_stats_to_save(stats),
        selected_ext   = u32(player_inv.selected_ext),
        selected_local = player_inv.selected_local,
        next_ext_id    = player_inv.next_ext_id,
        extensions     = exts,
        inventory      = items,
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