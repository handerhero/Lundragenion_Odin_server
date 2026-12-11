package main

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:strconv"
import "core:strings"

Field_Kind :: enum { POD, String, Fixed_Len_Slice, Dyn_Slice }

Field_Def :: struct {
    name, type_str, elem_type_str, len_const: string,
    kind: Field_Kind,
}

Struct_Def :: struct {
    name:   string,
    fields: [dynamic]Field_Def,
    is_pod: bool,
}

Packet_Binding :: struct {
    id_hint:     u16,
    wire_name:   string,
    dir_str:     string,
    channel_str: string,
    struct_name: string,
}

expr_text :: proc(src: string, node: ^ast.Node) -> string {
    return src[node.pos.offset : node.end.offset]
}

unquote :: proc(s: string) -> string {
    t := strings.trim_space(s)
    if len(t) >= 2 && t[0] == '"' && t[len(t)-1] == '"' do return t[1 : len(t)-1]
    return t
}

parse_net_len_tag :: proc(tag_text: string) -> string {
    if len(tag_text) == 0 do return ""
    idx := strings.index(tag_text, `net:"`)
    if idx < 0 do return ""
    rest := tag_text[idx + 5:]
    end := strings.index_byte(rest, '"')
    if end < 0 do return ""
    net_val := rest[:end]
    l_idx := strings.index(net_val, "len=")
    if l_idx < 0 do return ""
    val := net_val[l_idx + 4:]
    if comma := strings.index_byte(val, ','); comma >= 0 do val = val[:comma]
    return strings.trim_space(val)
}

resolve_is_pod :: proc(name: string, structs: ^map[string]Struct_Def) -> bool {
    sd, exists := structs[name]
    if !exists do return true
    for f in sd.fields {
        if f.kind != .POD do return false
        if !resolve_is_pod(f.type_str, structs) do return false
    }
    return true
}

main :: proc() {
// Использование:
//   gen_serverio [input_data.odin] [output_codecs.odin] [package_name] [reg_fn_name]
    data_path   := len(os.args) > 1 ? os.args[1] : "server_io/Data.odin"
    out_path    := len(os.args) > 2 ? os.args[2] : "server_io/Gen_Codecs.odin"
    pkg_name    := len(os.args) > 3 ? os.args[3] : "server_io"
    reg_fn_name := len(os.args) > 4 ? os.args[4] : "register_core_packets"
    is_core     := pkg_name == "server_io"

    src_bytes, read_err := os.read_entire_file(data_path, context.allocator)
    if read_err != nil {
        fmt.eprintfln("Не удалось прочитать %s: %v", data_path, read_err)
        os.exit(1)
    }
    defer delete(src_bytes)
    src := string(src_bytes)

    p := parser.default_parser()
    ast_file := ast.File{fullpath = data_path, src = src}
    if !parser.parse_file(&p, &ast_file) || p.error_count > 0 {
        fmt.eprintfln("Ошибка парсинга %s", data_path)
        os.exit(1)
    }

    structs  := make(map[string]Struct_Def)
    bindings := make([dynamic]Packet_Binding)

    for stmt in ast_file.decls {
        vd, is_vd := stmt.derived_stmt.(^ast.Value_Decl)
        if !is_vd || len(vd.names) != 1 || len(vd.values) != 1 do continue
        ident, is_id := vd.names[0].derived_expr.(^ast.Ident)
        if !is_id do continue

        if st, is_st := vd.values[0].derived_expr.(^ast.Struct_Type); is_st {
            sd := Struct_Def{name = ident.name}
            if st.fields != nil {
                for field in st.fields.list {
                    len_const := parse_net_len_tag(field.tag.text)
                    type_str  := expr_text(src, field.type)
                    kind      := Field_Kind.POD
                    elem_str  := ""

                    #partial switch t in field.type.derived_expr {
                    case ^ast.Ident:
                        if t.name == "string" do kind = .String
                    case ^ast.Array_Type:
                        if t.len == nil {
                            elem_str = expr_text(src, t.elem)
                            kind = .Fixed_Len_Slice if len_const != "" else .Dyn_Slice
                        }
                    }

                    for n in field.names {
                        f_id := n.derived_expr.(^ast.Ident)
                        append(&sd.fields, Field_Def{
                            name = f_id.name, kind = kind, type_str = type_str,
                            elem_type_str = elem_str, len_const = len_const,
                        })
                    }
                }
            }
            structs[ident.name] = sd
        } else if strings.ends_with(ident.name, "PACKET_DEFS") {
            cl, is_cl := vd.values[0].derived_expr.(^ast.Comp_Lit)
            if !is_cl do continue
            for elem in cl.elems {
                inner, ok := elem.derived_expr.(^ast.Comp_Lit)
                if !ok do continue
                var_b := Packet_Binding{}
                for ie, idx in inner.elems {
                    val_expr := ie
                    field_key := ""
                    if fv, is_fv := ie.derived_expr.(^ast.Field_Value); is_fv {
                        field_key = fv.field.derived_expr.(^ast.Ident).name
                        val_expr = fv.value
                    }
                    txt := expr_text(src, val_expr)
                    switch {
                    case field_key == "id_hint" || (field_key == "" && idx == 0):
                        v, _ := strconv.parse_uint(txt)
                        var_b.id_hint = u16(v)
                    case field_key == "name" || (field_key == "" && idx == 1):
                        var_b.wire_name = unquote(txt)
                    case field_key == "direction" || (field_key == "" && idx == 2):
                        var_b.dir_str = txt
                    case field_key == "channel" || (field_key == "" && idx == 3):
                        var_b.channel_str = unquote(txt)
                    case field_key == "type" || (field_key == "" && idx == 4):
                        var_b.struct_name = txt
                    }
                }
                if len(var_b.struct_name) > 0 && len(var_b.wire_name) > 0 {
                    append(&bindings, var_b)
                }
            }
        }
    }

    for k, &sd in structs do sd.is_pod = resolve_is_pod(k, &structs)

    content := gen_codecs(bindings[:], &structs, pkg_name, reg_fn_name, is_core)
    if err := os.write_entire_file(out_path, transmute([]byte)content); err != nil {
        fmt.eprintfln("Ошибка записи %s: %v", out_path, err)
        os.exit(1)
    }
    fmt.printfln("Сгенерировано: %s (пакетов: %d)", out_path, len(bindings))
}

gen_codecs :: proc(bindings: []Packet_Binding, structs: ^map[string]Struct_Def, pkg_name, reg_fn_name: string, is_core: bool) -> string {
    b := strings.builder_make()
    fmt.sbprintln(&b, "// AUTO-GENERATED BY tools/gen_serverio.odin — DO NOT EDIT")
    fmt.sbprintfln(&b, "package %s\n", pkg_name)

    has_slices, has_strings := false, false
    for bind in bindings {
        sd, ok := structs[bind.struct_name]
        if !ok do continue
        for f in sd.fields {
            if f.kind == .String do has_strings = true
            if f.kind == .Fixed_Len_Slice || f.kind == .Dyn_Slice do has_slices = true
        }
    }
    if has_slices  do fmt.sbprintln(&b, `import "core:slice"`)
    if has_strings do fmt.sbprintln(&b, `import "core:strings"`)
    if !is_core    do fmt.sbprintln(&b, `import io "../server_io"`)
    fmt.sbprintln(&b, "")

    p := is_core ? "" : "io."

    // 1. Функция регистрации пакетов в Net_Registry
    fmt.sbprintfln(&b, "%s :: proc(r: ^%sNet_Registry) -> bool {{", reg_fn_name, p)
    for bind in bindings {
        fmt.sbprintfln(&b, `    if _, ok := %spacket_register(r, %q, %s, %q, %d); !ok do return false`,
        p, bind.wire_name, bind.dir_str, bind.channel_str, bind.id_hint)
    }
    fmt.sbprintln(&b, "    return true")
    fmt.sbprintln(&b, "}\n")

    // 2. Типизированные encode / decode / destroy для каждого пакета
    for bind in bindings {
        sd, ok_sd := structs[bind.struct_name]
        if !ok_sd {
            fmt.eprintfln("Предупреждение: структура %s не найдена", bind.struct_name)
            continue
        }

        is_chunk_pkt := bind.struct_name == "Packet_Chunk" || bind.struct_name == "Packet_Chunk_4D"
        coord_type   := "[4]i32" if bind.struct_name == "Packet_Chunk_4D" else "[3]i32"

        // encode_<Struct>
        fmt.sbprintfln(&b, "encode_%s :: proc(buf: ^[dynamic]byte, pkt: %s, ctx: ^%sCodec_Context = nil) -> bool {{",
        bind.struct_name, bind.struct_name, p)
        if is_chunk_pkt {
            fmt.sbprintfln(&b, "    if len(pkt.blocks) != %sCHUNK_BLOCK_COUNT do return false", p)
            fmt.sbprintfln(&b, "    %smem_append_struct(buf, pkt.coord)", p)
            fmt.sbprintln(&b, "    if ctx != nil && ctx.chunk_codec.encode_blocks != nil {")
            fmt.sbprintln(&b, "        base_off := len(buf)")
            fmt.sbprintln(&b, "        resize(buf, base_off + ctx.chunk_codec.max_encoded_bytes)")
            fmt.sbprintln(&b, "        written, ok := ctx.chunk_codec.encode_blocks(pkt.blocks, buf[base_off:], ctx.chunk_scratch)")
            fmt.sbprintln(&b, "        if !ok do return false")
            fmt.sbprintln(&b, "        resize(buf, base_off + written)")
            fmt.sbprintln(&b, "        return true")
            fmt.sbprintln(&b, "    }")
            fmt.sbprintfln(&b, "    %smem_append_bytes(buf, slice.to_bytes(pkt.blocks))", p)
            fmt.sbprintln(&b, "    return true")
        } else if sd.is_pod {
            fmt.sbprintfln(&b, "    %smem_append_struct(buf, pkt)", p)
            fmt.sbprintln(&b, "    return true")
        } else {
            for f in sd.fields {
                switch f.kind {
                case .POD:
                    fmt.sbprintfln(&b, "    %smem_append_struct(buf, pkt.%s)", p, f.name)
                case .String:
                    fmt.sbprintfln(&b, "    if !%smem_append_string(buf, pkt.%s) do return false", p, f.name)
                case .Fixed_Len_Slice:
                    fmt.sbprintfln(&b, "    if len(pkt.%s) != %s do return false", f.name, f.len_const)
                    fmt.sbprintfln(&b, "    %smem_append_bytes(buf, slice.to_bytes(pkt.%s))", p, f.name)
                case .Dyn_Slice:
                    fmt.sbprintfln(&b, "    %smem_append_slice_dyn(buf, pkt.%s)", p, f.name)
                }
            }
            fmt.sbprintln(&b, "    return true")
        }
        fmt.sbprintln(&b, "}\n")

        // decode_<Struct>
        fmt.sbprintfln(&b, "decode_%s :: proc(data: []byte, ctx: ^%sCodec_Context = nil) -> (%s, bool) {{",
        bind.struct_name, p, bind.struct_name)
        if is_chunk_pkt {
            fmt.sbprintfln(&b, "    v_coord, ok_coord := %sop_read_struct(data, %s)", p, coord_type)
            fmt.sbprintln(&b, "    if !ok_coord do return {}, false")
            fmt.sbprintfln(&b, "    payload := data[size_of(%s):]", coord_type)
            fmt.sbprintfln(&b, "    if len(payload) == %sCHUNK_BLOCK_COUNT * size_of(u16) {{", p)
            fmt.sbprintfln(&b, "        blocks, ok := %smem_read_slice_fixed_alloc(payload, u16, %sCHUNK_BLOCK_COUNT)", p, p)
            fmt.sbprintfln(&b, "        return %s{{coord = v_coord, blocks = blocks}}, ok", bind.struct_name)
            fmt.sbprintln(&b, "    }")
            fmt.sbprintln(&b, "    if ctx == nil || ctx.chunk_codec.decode_blocks == nil do return {}, false")
            fmt.sbprintfln(&b, "    blocks := make([]u16, %sCHUNK_BLOCK_COUNT)", p)
            fmt.sbprintln(&b, "    if !ctx.chunk_codec.decode_blocks(payload, blocks) { delete(blocks); return {}, false }")
            fmt.sbprintfln(&b, "    return %s{{coord = v_coord, blocks = blocks}}, true", bind.struct_name)
        } else if sd.is_pod {
            fmt.sbprintfln(&b, "    return %sop_read_struct(data, %s)", p, bind.struct_name)
        } else {
            fmt.sbprintln(&b, "    off := 0")
            alloced := make([dynamic]string)
            defer delete(alloced)

            emit_cleanup :: proc(b: ^strings.Builder, alloced: []string) {
                for a in alloced do fmt.sbprintfln(b, "        delete(v_%s)", a)
            }

            for f in sd.fields {
                switch f.kind {
                case .POD:
                    fmt.sbprintfln(&b, "    v_%s, ok_%s := %sop_read_struct(data[off:], %s)", f.name, f.name, p, f.type_str)
                    fmt.sbprintfln(&b, "    if !ok_%s {{", f.name); emit_cleanup(&b, alloced[:]); fmt.sbprintln(&b, "        return {}, false\n    }")
                    fmt.sbprintfln(&b, "    off += size_of(%s)", f.type_str)
                case .String:
                    fmt.sbprintfln(&b, "    v_%s, ok_%s := %smem_read_string_alloc(data[off:])", f.name, f.name, p)
                    fmt.sbprintfln(&b, "    if !ok_%s {{", f.name); emit_cleanup(&b, alloced[:]); fmt.sbprintln(&b, "        return {}, false\n    }")
                    fmt.sbprintfln(&b, "    off += size_of(u16) + len(v_%s)", f.name)
                    append(&alloced, f.name)
                case .Fixed_Len_Slice:
                    fmt.sbprintfln(&b, "    v_%s, ok_%s := %smem_read_slice_fixed_alloc(data[off:], %s, %s)", f.name, f.name, p, f.elem_type_str, f.len_const)
                    fmt.sbprintfln(&b, "    if !ok_%s {{", f.name); emit_cleanup(&b, alloced[:]); fmt.sbprintln(&b, "        return {}, false\n    }")
                    fmt.sbprintfln(&b, "    off += %s * size_of(%s)", f.len_const, f.elem_type_str)
                    append(&alloced, f.name)
                case .Dyn_Slice:
                    fmt.sbprintfln(&b, "    v_%s, step_%s, ok_%s := %smem_read_slice_dyn_alloc(data[off:], %s)", f.name, f.name, f.name, p, f.elem_type_str)
                    fmt.sbprintfln(&b, "    if !ok_%s {{", f.name); emit_cleanup(&b, alloced[:]); fmt.sbprintln(&b, "        return {}, false\n    }")
                    fmt.sbprintfln(&b, "    off += step_%s", f.name)
                    append(&alloced, f.name)
                }
            }
            fmt.sbprintfln(&b, "    return %s{{", bind.struct_name)
            for f in sd.fields do fmt.sbprintfln(&b, "        %s = v_%s,", f.name, f.name)
            fmt.sbprintln(&b, "    }, true")
        }
        fmt.sbprintln(&b, "}\n")

        // destroy_<Struct> (только если есть аллокации)
        if !sd.is_pod {
            fmt.sbprintfln(&b, "destroy_%s :: proc(pkt: ^%s) {{", bind.struct_name, bind.struct_name)
            for f in sd.fields {
                if f.kind != .POD do fmt.sbprintfln(&b, "    delete(pkt.%s)", f.name)
            }
            fmt.sbprintln(&b, "}\n")
        }
    }

    return strings.to_string(b)
}