package interact

import ct "../contracts"

MAX_INTERACT_REACH_BLOCKS :: f64(5.5)
MAX_CHEST_VIEW_SLOTS      :: ct.EXTENDED_BANK_SLOTS * 2 // 54 слота для двойного сундука

Extended_Block_Record :: struct {
    kind:       ct.Extended_Kind,
    pair_group: u16,
    facing:     ct.Facing_4,
    is_paired:  bool,
    is_primary: bool,              // true у левой половины (слоты 0..<27) или у одиночного
    partner:    ct.Block_Coord_4D, // Координата второй половины (если is_paired)
    bank:       [ct.EXTENDED_BANK_SLOTS]ct.Item_Slot,
}

Extended_Store :: struct {
    records: map[ct.Block_Coord_4D]Extended_Block_Record,
}

Mining_Tracker :: struct {
    active:   bool,
    target:   ct.Block_Coord_4D,
    progress: f32, // [0.0 .. 1.0]
}

Interact_Result_Kind :: enum u8 {
    None = 0,
    Denied_Reach,
    Denied_Tier,
    Denied_Blocked_By_Entity,
    Mining_Progress,
    Block_Broken,
    Block_Placed,
    Active_Toggled,
    Open_Extended_UI,
}

// Выходной снимок для Spine (чтобы обновить чанки по сети, выдать дроп в инвентарь или открыть UI сундука)
Interact_Outcome :: struct {
    kind:              Interact_Result_Kind,
    changed_count:     int,
    changed_coords:    [4]ct.Block_Coord_4D, // До 4 затронутых координат (например, дверь или двойной сундук)
    drop_item_id:      u16,
    drop_count:        u16,
    extra_drops:       [ct.EXTENDED_BANK_SLOTS]ct.Item_Slot, // Вещи из сломанного сундука
    extra_drop_count:  int,
    consume_held_item: bool,
    open_coord:        ct.Block_Coord_4D,
    mining_progress:   f32,
}