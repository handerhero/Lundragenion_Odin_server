package profiles

import ct "../contracts"
import "../../auth"

PROFILE_VERSION :: u32(3)

Profile_Stats_Save :: struct {
    hp:          f32,
    max_hp:      f32,
    stamina:     f32,
    max_stamina: f32,
    hunger:      f32,
    max_hunger:  f32,
    oxygen:      f32,
    max_oxygen:  f32,
    level:       u16,
    xp:          u32,
}

Profile_Item_Save :: struct {
    slot:       u16,
    item_id:    u16,
    count:      u16,
    durability: u16,
    meta:       u16,
}

Profile_Ext_Save :: struct {
    id:                 u32,
    kind:               ct.Ext_Kind,
    flags:              u32,
    priority:           i16,
    slot_count:         u16,
    slot_cap:           u16,
    accept_mask:        u32,
    max_stack_override: u16,
    owner_ext:          u32,
    owner_slot:         u16,
    name:               string,
    slot_masks:         []u32,
    data:               []u8,
    aux:                [4]u64,
}

Player_Profile :: struct {
    version:        u32,
    nickname:       string,
    auth_pub:         string,
    session:          auth.Session_Cipher,
    pos:            [4]i64,
    stats:          Profile_Stats_Save,
    selected_ext:   u32,
    selected_local: u16,
    next_ext_id:    u32,
    extensions:     []Profile_Ext_Save,
    inventory:      []Profile_Item_Save,
}