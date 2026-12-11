package chunk_generation

import "core:dynlib"
import "core:fmt"
import "core:mem"
import geo "../planet/geoologial"
import rv "../planet/rivers"

// =============================================================================
// MEMORY: Кэш каскада высот (ключ: face, tx, tz), владение ресурсами
//         генератора и загрузка нативной библиотеки FastNoise2.
// =============================================================================

g_fn2:      FastNoise2_Lib
g_fn2_meta: FN2_Meta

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
    node:    FN2_Node,
    seed:    i32,
    planet:  geo.Geo_Planet_Params,
    geo_map: ^geo.Planet_Geo_Map,
    rivers:  ^rv.River_Network,
    blocks:  Gen_Block_Palette,
    levels:  [CASCADE_STEPS + 1]^Cascade_Cache_Level,
}

@(private = "file")
fn2_load_sym :: proc(lib: dynlib.Library, name: string, ptr: ^$T) -> bool {
    addr, found := dynlib.symbol_address(lib, name)
    if !found {
        fmt.eprintln("fn2_load: символ не найден:", name)
        return false
    }
    ptr^ = cast(T)addr
    return true
}

fn2_load :: proc(so_path: string) -> bool {
    lib, ok := dynlib.load_library(so_path)
    if !ok {
        fmt.eprintln("fn2_load: не удалось загрузить", so_path)
        return false
    }
    g_fn2.handle = lib

    all_ok := true
    if !fn2_load_sym(lib, "fnNewFromEncodedNodeTree", &g_fn2.new_from_tree)          do all_ok = false
    if !fn2_load_sym(lib, "fnDeleteNodeRef",          &g_fn2.delete_node)            do all_ok = false
    if !fn2_load_sym(lib, "fnGetActiveFeatureSet",    &g_fn2.get_active_feature_set) do all_ok = false
    if !fn2_load_sym(lib, "fnGenUniformGrid2D",       &g_fn2.gen_uniform_grid_2d)    do all_ok = false
    if !fn2_load_sym(lib, "fnGenUniformGrid3D",       &g_fn2.gen_uniform_grid_3d)    do all_ok = false

    if !all_ok {
        dynlib.unload_library(lib)
        g_fn2.handle = nil
    }
    return all_ok
}

fn2_unload :: proc() {
    if g_fn2.handle != nil {
        dynlib.unload_library(g_fn2.handle)
        g_fn2.handle = nil
    }
}

fn2_meta_load :: proc() -> bool {
    if g_fn2.handle == nil {
        fmt.eprintln("fn2_meta_load: библиотека FastNoise2 не загружена")
        return false
    }
    ok := true
    if !fn2_load_sym(g_fn2.handle, "fnGetMetadataCount",   &g_fn2_meta.get_count)             do ok = false
    if !fn2_load_sym(g_fn2.handle, "fnGetMetadataName",    &g_fn2_meta.get_name)              do ok = false
    if !fn2_load_sym(g_fn2.handle, "fnNewFromMetadata",    &g_fn2_meta.new_from_metadata)     do ok = false
    if !fn2_load_sym(g_fn2.handle, "fnGenPositionArray3D", &g_fn2_meta.gen_position_array_3d) do ok = false
    return ok
}

fn2_new_node_by_name :: proc(want: string) -> FN2_Node {
    count := g_fn2_meta.get_count()
    for id in 0 ..< count {
        if string(g_fn2_meta.get_name(id)) == want {
            return g_fn2_meta.new_from_metadata(id, ~u32(0))
        }
    }
    fmt.eprintln("fn2_new_node_by_name: узел не найден:", want)
    return nil
}

height_cascade_init :: proc(
c: ^Height_Cascade,
geo_map: ^geo.Planet_Geo_Map,
node: FN2_Node,
seed: i32,
planet: geo.Geo_Planet_Params,
blocks := Gen_Block_Palette{},
) {
    if c == nil do return
    c.node    = node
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