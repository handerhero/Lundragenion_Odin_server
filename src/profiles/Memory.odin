package profiles

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import ct "../contracts"

// [Memory :: Physical]
profile_destroy :: proc(p: ^Player_Profile) {
    if p == nil do return
    delete(p.nickname)
    delete(p.hash_key)
    delete(p.inventory)
    p^ = {}
}

mem_profile_alloc_strings :: proc(p: ^Player_Profile, nick, hash_key: string) {
    p.nickname = strings.clone(nick)
    p.hash_key = strings.clone(hash_key)
}

mem_items_alloc_for_save :: proc(player_inv: ^ct.Inventory) -> []Profile_Item_Save {
    items := make([dynamic]Profile_Item_Save)
    for slot, idx in player_inv.slots {
        if slot.item_id != 0 && slot.count != 0 {
            append(&items, Profile_Item_Save{
                slot       = u16(idx),
                item_id    = slot.item_id,
                count      = slot.count,
                durability = slot.durability,
                meta       = slot.meta,
            })
        }
    }
    return items[:]
}

mem_items_free :: proc(items: []Profile_Item_Save) {
    if items != nil do delete(items)
}

mem_bytes_free :: proc(data: []u8) {
    if data != nil do delete(data)
}

// [Memory :: Resources]
profiles_init_dir :: proc(save_dir: string) {
    if len(save_dir) == 0 do return
    if !os.exists(save_dir) {
        os.make_directory(save_dir)
    }
    dir := fmt.aprintf("%s/players", save_dir)
    defer delete(dir)
    if !os.exists(dir) {
        os.make_directory(dir)
    }
}

res_profile_path :: proc(save_dir, nick: string) -> string {
    lower := strings.to_lower(nick)
    defer delete(lower)
    return fmt.aprintf("%s/players/%s.json", save_dir, lower)
}

res_file_exists :: proc(path: string) -> bool {
    return os.exists(path)
}

res_file_read :: proc(path: string) -> ([]u8, os.Error) {
    return os.read_entire_file(path, context.allocator)
}

res_file_write :: proc(path: string, data: []u8) -> os.Error {
    return os.write_entire_file(path, data)
}

res_json_unmarshal_profile :: proc(raw: []u8, prof: ^Player_Profile) -> json.Unmarshal_Error {
    return json.unmarshal(raw, prof)
}

res_json_marshal_profile :: proc(file_data: Player_Profile) -> ([]u8, json.Marshal_Error) {
    return json.marshal(file_data, {pretty = true})
}