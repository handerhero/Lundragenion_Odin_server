package interact

import ct "../contracts"

ext_store_init :: proc(es: ^Extended_Store) -> bool {
    if es == nil do return false
    ext_store_exit(es)
    es.records = make(map[ct.Block_Coord_4D]Extended_Block_Record)
    return true
}

// Zero-init safe и идемпотентно
ext_store_exit :: proc(es: ^Extended_Store) {
    if es == nil do return
    if es.records != nil {
        delete(es.records)
    }
    es^ = {}
}

ext_store_put :: proc(es: ^Extended_Store, coord: ct.Block_Coord_4D, rec: Extended_Block_Record) {
    if es == nil || es.records == nil do return
    es.records[coord] = rec
}

ext_store_remove :: proc(es: ^Extended_Store, coord: ct.Block_Coord_4D) {
    if es == nil || es.records == nil do return
    delete_key(&es.records, coord)
}

ext_store_get :: proc "contextless" (es: ^Extended_Store, coord: ct.Block_Coord_4D) -> (^Extended_Block_Record, bool) {
    if es == nil || es.records == nil do return nil, false
    return &es.records[coord]
}