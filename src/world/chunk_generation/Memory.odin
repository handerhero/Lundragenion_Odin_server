package chunk_generation

import "core:fmt"
import "core:mem"
import geo "../planet/geoologial"
import rv "../planet/rivers"

// =============================================================================
// MEMORY: Кэш каскада высот (ключ: face, tx, tz), владение ресурсами
//         генератора и загрузка нативной библиотеки FastNoise2.
// =============================================================================


Cascade_Slot :: struct {
    face:   geo.Cube_Face,
    tx, tz: i64,
    valid:  bool,
    age:    u32,
    tile:   Height_Tile,
}

Cascade_Cache_Level :: struct {
    sets:    [CASCADE_CACHE_SETS][2]Cascade_Slot,
    counter: u32,
}

Height_Cascade :: struct {
    seed:    i32,
    planet:  geo.Geo_Planet_Params,
    geo_map: ^geo.Planet_Geo_Map,
    rivers:  ^rv.River_Network,
    blocks:  Gen_Block_Palette,
    levels:  [CASCADE_STEPS + 1]^Cascade_Cache_Level,
}



height_cascade_init :: proc(
c: ^Height_Cascade,
geo_map: ^geo.Planet_Geo_Map,
seed: i32,
planet: geo.Geo_Planet_Params,
blocks := Gen_Block_Palette{},
) {
    if c == nil do return
    c.seed    = seed
    c.planet  = planet
    c.geo_map = geo_map
    c.blocks  = blocks
    for level in 1 ..= CASCADE_STEPS {
        c.levels[level] = new(Cascade_Cache_Level)
    }
}

cascade_clear_level :: proc(c: ^Height_Cascade, level: int) {
    if c == nil do return
    if c.levels[level] != nil {
        mem.zero_slice(c.levels[level].sets[:])
        c.levels[level].counter = 0
    }
}

height_cascade_destroy :: proc(c: ^Height_Cascade) {
    if c == nil do return
    for level in 1 ..= CASCADE_STEPS {
        if c.levels[level] != nil {
            free(c.levels[level])
            c.levels[level] = nil
        }
    }
}

// O(1) поиск/вытеснение слота по (face, tx, tz) без аллокаций
cascade_cache_lookup :: proc(lvl: ^Cascade_Cache_Level, face: geo.Cube_Face, tx, tz: i64) -> (tile: ^Height_Tile, hit: bool) {
    h := (u64(face) * 0x517CC1B727220A95) ~ (u64(tx) * 0x9E3779B97F4A7C15) ~ (u64(tz) * 0xBF58476D1CE4E5B9)
    set_idx := int((h ~ (h >> 16)) & (CASCADE_CACHE_SETS - 1))
    pair := &lvl.sets[set_idx]

    if pair[0].valid && pair[0].face == face && pair[0].tx == tx && pair[0].tz == tz {
        lvl.counter += 1
        pair[0].age = lvl.counter
        return &pair[0].tile, true
    }
    if pair[1].valid && pair[1].face == face && pair[1].tx == tx && pair[1].tz == tz {
        lvl.counter += 1
        pair[1].age = lvl.counter
        return &pair[1].tile, true
    }

    victim := 0 if (!pair[0].valid || (pair[1].valid && pair[0].age < pair[1].age)) else 1
    lvl.counter += 1
    pair[victim].face  = face
    pair[victim].tx    = tx
    pair[victim].tz    = tz
    pair[victim].valid = true
    pair[victim].age   = lvl.counter
    return &pair[victim].tile, false
}