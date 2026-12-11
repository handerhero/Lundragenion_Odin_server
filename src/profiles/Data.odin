package profiles

PROFILE_VERSION :: u32(1)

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

Player_Profile :: struct {
    version:       u32,
    nickname:      string,
    hash_key:      string,
    pos:           [4]i64,
    stats:         Profile_Stats_Save,
    selected_slot: u8,
    inventory:     []Profile_Item_Save,
}