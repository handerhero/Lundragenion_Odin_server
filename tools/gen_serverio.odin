package main

import "core:crypto/hash"
import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:slice"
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

Ct_Decl :: struct {
    src_text: string,
    deps:     [dynamic]string,
    visiting: bool,
    emitted:  bool,
}

Skip_Span :: struct {
    start, end: int,
}

expr_text :: proc(src: string, node: ^ast.Node) -> string {
    return src[node.pos.offset : node.end.offset]
}

unquote :: proc(s: string) -> string {
    t := strings.trim_space(s)
    if len(t) >= 2 && t[0] == '"' && t[len(t) - 1] == '"' do return t[1 : len(t) - 1]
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

// --- Сбор зависимостей AST ---

Ast_Scan_Ctx :: struct {
    idents:   ^[dynamic]string,
    ct_roots: ^[dynamic]string,
    spans:    ^[dynamic]Skip_Span,
}

scan_ast_node :: proc(node: ^ast.Node, ctx: ^Ast_Scan_Ctx) {
    if node == nil do return
    v := ast.Visitor{
        data = ctx,
        visit = proc(vis: ^ast.Visitor, n: ^ast.Node) -> ^ast.Visitor {
            if n == nil do return nil
            c := (^Ast_Scan_Ctx)(vis.data)
            #partial switch d in n.derived {
            case ^ast.Field:
                ast.walk(vis, d.type)
                return nil
            case ^ast.Selector_Expr:
                if base_id, ok := d.expr.derived_expr.(^ast.Ident); ok && base_id.name == "ct" {
                    if c.ct_roots != nil do append(c.ct_roots, d.field.name)
                    if c.spans    != nil do append(c.spans, Skip_Span{d.expr.pos.offset, d.field.pos.offset})
                    return nil
                }
            case ^ast.Ident:
                if c.idents != nil do append(c.idents, d.name)
            }
            return vis
        },
    }
    ast.walk(&v, node)
}

apply_skip_spans :: proc(src: string, start_off: int, spans: []Skip_Span) -> string {
    sorted := slice.clone(spans)
    defer delete(sorted)
    slice.sort_by(sorted, proc(a, b: Skip_Span) -> bool {
        if a.start != b.start do return a.start < b.start
        return a.end < b.end
    })

    b := strings.builder_make()
    cur := start_off
    for sp in sorted {
        if sp.end <= cur do continue
        if sp.start > cur do strings.write_string(&b, src[cur:sp.start])
        if sp.end > cur   do cur = sp.end
    }
    if cur < len(src) do strings.write_string(&b, src[cur:])
    return strings.to_string(b)
}

// --- Парсинг src/contracts ---

load_contracts_decls :: proc(contracts_dir: string) -> (decls: [dynamic]Ct_Decl, by_name: map[string]int) {
    paths := make([dynamic]string)
    defer {
        for p in paths do delete(p)
        delete(paths)
    }

    w := os.walker_create(contracts_dir)
    defer os.walker_destroy(&w)
    for info in os.walker_walk(&w) {
        if _, err := os.walker_error(&w); err != nil do continue
        if info.type != .Directory && strings.ends_with(info.name, ".odin") {
            append(&paths, strings.clone(info.fullpath))
        }
    }
    slice.sort(paths[:])

    for path in paths {
        raw, err := os.read_entire_file(path, context.allocator)
        if err != nil do continue
        src := string(raw)
        p := parser.default_parser()
        af := ast.File{fullpath = path, src = src}
        if !parser.parse_file(&p, &af) || p.error_count > 0 do continue

        for stmt in af.decls {
            vd, is_vd := stmt.derived_stmt.(^ast.Value_Decl)
            if !is_vd do continue

            idx := len(decls)
            entry := Ct_Decl{
                src_text = strings.clone(expr_text(src, stmt)),
                deps     = make([dynamic]string),
            }
            ctx := Ast_Scan_Ctx{idents = &entry.deps}
            scan_ast_node(vd.type, &ctx)
            for val in vd.values do scan_ast_node(val, &ctx)
            append(&decls, entry)

            for name_expr in vd.names {
                if id, ok := name_expr.derived_expr.(^ast.Ident); ok {
                    by_name[strings.clone(id.name)] = idx
                }
            }
        }
    }
    return
}

emit_ct_closure :: proc(name: string, decls: []Ct_Decl, by_name: ^map[string]int, b: ^strings.Builder) {
    idx, ok := by_name[name]
    if !ok do return
    d := &decls[idx]
    if d.emitted || d.visiting do return
    d.visiting = true
    for dep in d.deps do emit_ct_closure(dep, decls, by_name, b)
    d.visiting = false
    d.emitted  = true
    fmt.sbprintln(b, d.src_text)
    fmt.sbprintln(b, "")
}

// --- Разбор server_io/*.odin ---

extract_module_body :: proc(path: string, strip_ct_reexports := false) -> (body: string, ct_roots: [dynamic]string) {
    raw, err := os.read_entire_file(path, context.allocator)
    if err != nil {
        fmt.eprintfln("Не удалось прочитать %s: %v", path, err)
        os.exit(1)
    }
    src := string(raw)
    p := parser.default_parser()
    af := ast.File{fullpath = path, src = src}
    if !parser.parse_file(&p, &af) || p.error_count > 0 {
        fmt.eprintfln("Ошибка парсинга %s", path)
        os.exit(1)
    }

    if len(af.decls) == 0 do return "", ct_roots

    spans := make([dynamic]Skip_Span)
    defer delete(spans)

    start_off := af.decls[0].pos.offset
    for stmt in af.decls {
        if _, is_imp := stmt.derived_stmt.(^ast.Import_Decl); is_imp {
            end_off := stmt.end.offset
            for end_off < len(src) && (src[end_off] == '\n' || src[end_off] == '\r') do end_off += 1
            append(&spans, Skip_Span{stmt.pos.offset, end_off})
            continue
        }
        if strip_ct_reexports {
            if vd, is_vd := stmt.derived_stmt.(^ast.Value_Decl); is_vd && len(vd.names) == 1 && len(vd.values) == 1 {
                if n_id, ok_n := vd.names[0].derived_expr.(^ast.Ident); ok_n {
                    if sel, ok_s := vd.values[0].derived_expr.(^ast.Selector_Expr); ok_s {
                        if b_id, ok_b := sel.expr.derived_expr.(^ast.Ident); ok_b && b_id.name == "ct" && sel.field.name == n_id.name {
                            append(&ct_roots, sel.field.name)
                            end_off := stmt.end.offset
                            for end_off < len(src) && (src[end_off] == '\n' || src[end_off] == '\r') do end_off += 1
                            append(&spans, Skip_Span{stmt.pos.offset, end_off})
                            continue
                        }
                    }
                }
            }
        }
        ctx := Ast_Scan_Ctx{ct_roots = &ct_roots, spans = &spans}
        scan_ast_node(stmt, &ctx)
    }

    return apply_skip_spans(src, start_off, spans[:]), ct_roots
}

format_hash_consts :: proc(digest: [32]u8, b: ^strings.Builder) {
    fmt.sbprint(b, "PROTOCOL_HASH :: [32]u8{")
    for v, i in digest {
        if i > 0 do fmt.sbprint(b, ", ")
        fmt.sbprintf(b, "0x%02x", v)
    }
    fmt.sbprintln(b, "}")

    HEX := "0123456789abcdef"
    fmt.sbprint(b, `PROTOCOL_HASH_HEX :: "`)
    for v in digest {
        strings.write_byte(b, HEX[v >> 4])
        strings.write_byte(b, HEX[v & 0x0F])
    }
    fmt.sbprintln(b, `"`)
}

main :: proc() {
    io_dir        := len(os.args) > 1 ? os.args[1] : "src/server_io"
    contracts_dir := len(os.args) > 2 ? os.args[2] : "src/contracts"
    standalone_out := len(os.args) > 3 ? os.args[3] : "exports/client_protocol.odin"
    standalone_pkg := len(os.args) > 4 ? os.args[4] : "protocol"

    data_path  := fmt.tprintf("%s/Data.odin", io_dir)
    mem_path   := fmt.tprintf("%s/Memory.odin", io_dir)
    ops_path   := fmt.tprintf("%s/Operations.odin", io_dir)
    orch_path  := fmt.tprintf("%s/Orchestration.odin", io_dir)
    codecs_out := fmt.tprintf("%s/Gen_Codecs.odin", io_dir)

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

    // 1. Генерируем тело кодеков (общее для сервера и клиента)
    codecs_body := gen_codecs_body(bindings[:], &structs, "register_core_packets")

    // 2. Собираем канонический код автономного протокола (contracts-типы + io-файлы + кодеки)
    ct_decls, ct_by_name := load_contracts_decls(contracts_dir)
    data_body, ct_roots := extract_module_body(data_path, strip_ct_reexports = true)
    mem_body,  _        := extract_module_body(mem_path)
    ops_body,  _        := extract_module_body(ops_path)
    orch_body, _        := extract_module_body(orch_path)

    canon := strings.builder_make()
    fmt.sbprintln(&canon, "// --- CONTRACTS WIRE SUBSET ---")
    for root in ct_roots {
        emit_ct_closure(root, ct_decls[:], &ct_by_name, &canon)
    }
    fmt.sbprintln(&canon, "// --- WIRE DATA ---")
    fmt.sbprintln(&canon, data_body)
    fmt.sbprintln(&canon, "// --- WIRE MEMORY ---")
    fmt.sbprintln(&canon, mem_body)
    fmt.sbprintln(&canon, "// --- WIRE OPERATIONS ---")
    fmt.sbprintln(&canon, ops_body)
    fmt.sbprintln(&canon, "// --- WIRE ORCHESTRATION ---")
    fmt.sbprintln(&canon, orch_body)
    fmt.sbprintln(&canon, "// --- WIRE CODECS ---")
    fmt.sbprintln(&canon, codecs_body)
    fmt.sbprintln(&canon, `
protocol_compatible :: proc "contextless" (remote_version: u32, remote_hash: [32]u8) -> bool {
    if remote_version != PROTOCOL_VERSION do return false
    expected := PROTOCOL_HASH
    for i in 0 ..< 32 {
        if remote_hash[i] != expected[i] do return false
    }
    return true
}`)

    canon_str := strings.to_string(canon)
    digest: [32]u8
    hash.hash_string_to_buffer(.SHA256, canon_str, digest[:])

    // 3. Пишем серверный Gen_Codecs.odin
    srv_b := strings.builder_make()
    fmt.sbprintln(&srv_b, "// AUTO-GENERATED BY tools/gen_serverio.odin — DO NOT EDIT")
    fmt.sbprintln(&srv_b, "package server_io\n")
    fmt.sbprintln(&srv_b, `import "core:slice"`)
    fmt.sbprintln(&srv_b, `import "core:strings"`)
    fmt.sbprintln(&srv_b, "")
    format_hash_consts(digest, &srv_b)
    fmt.sbprintfln(&srv_b, "#assert(len(CORE_PACKET_DEFS) == %d)", len(bindings))
    fmt.sbprintln(&srv_b, "")
    fmt.sbprintln(&srv_b, codecs_body)
    fmt.sbprintln(&srv_b, `
protocol_compatible :: proc "contextless" (remote_version: u32, remote_hash: [32]u8) -> bool {
    if remote_version != PROTOCOL_VERSION do return false
    expected := PROTOCOL_HASH
    for i in 0 ..< 32 {
        if remote_hash[i] != expected[i] do return false
    }
    return true
}`)

    if err := os.write_entire_file(codecs_out, transmute([]byte)strings.to_string(srv_b)); err != nil {
        fmt.eprintfln("Ошибка записи %s: %v", codecs_out, err)
        os.exit(1)
    }

    // 4. Пишем 1 самодостаточный файл протокола для клиента/SDK
    if slash := strings.last_index_byte(standalone_out, '/'); slash > 0 {
        dir := standalone_out[:slash]
        if !os.exists(dir) do os.make_directory(dir)
    }

    cli_b := strings.builder_make()
    fmt.sbprintln(&cli_b, "// AUTO-GENERATED STANDALONE PROTOCOL — DO NOT EDIT")
    fmt.sbprintfln(&cli_b, "package %s\n", standalone_pkg)
    fmt.sbprintln(&cli_b, `import "core:mem"`)
    fmt.sbprintln(&cli_b, `import "core:net"`)
    fmt.sbprintln(&cli_b, `import "core:os"`)
    fmt.sbprintln(&cli_b, `import "core:slice"`)
    fmt.sbprintln(&cli_b, `import "core:strings"`)
    fmt.sbprintln(&cli_b, "")
    format_hash_consts(digest, &cli_b)
    fmt.sbprintln(&cli_b, "")
    fmt.sbprintln(&cli_b, canon_str)

    if err := os.write_entire_file(standalone_out, transmute([]byte)strings.to_string(cli_b)); err != nil {
        fmt.eprintfln("Ошибка записи %s: %v", standalone_out, err)
        os.exit(1)
    }

    fmt.printfln("Сгенерировано:\n  1) %s\n  2) %s\n  Пакетов: %d | SHA-256: %x",
    codecs_out, standalone_out, len(bindings), digest[:])
}

gen_codecs_body :: proc(bindings: []Packet_Binding, structs: ^map[string]Struct_Def, reg_fn_name: string) -> string {
    b := strings.builder_make()

    fmt.sbprintfln(&b, "%s :: proc(r: ^Net_Registry) -> bool {{", reg_fn_name)
    for bind in bindings {
        fmt.sbprintfln(&b, `    if _, ok := packet_register(r, %q, %s, %q, %d); !ok do return false`,
        bind.wire_name, bind.dir_str, bind.channel_str, bind.id_hint)
    }
    fmt.sbprintln(&b, "    return true")
    fmt.sbprintln(&b, "}\n")

    for bind in bindings {
        sd, ok_sd := structs[bind.struct_name]
        if !ok_sd do continue

        is_chunk_pkt := bind.struct_name == "Packet_Chunk" || bind.struct_name == "Packet_Chunk_4D"
        coord_type   := "[4]i32" if bind.struct_name == "Packet_Chunk_4D" else "[3]i32"

        fmt.sbprintfln(&b, "encode_%s :: proc(buf: ^[dynamic]byte, pkt: %s, ctx: ^Codec_Context = nil) -> bool {{",
        bind.struct_name, bind.struct_name)
        if is_chunk_pkt {
            fmt.sbprintln(&b, "    if len(pkt.blocks) != CHUNK_BLOCK_COUNT do return false")
            fmt.sbprintln(&b, "    mem_append_struct(buf, pkt.coord)")
            fmt.sbprintln(&b, "    if ctx != nil && ctx.chunk_codec.encode_blocks != nil {")
            fmt.sbprintln(&b, "        base_off := len(buf)")
            fmt.sbprintln(&b, "        resize(buf, base_off + ctx.chunk_codec.max_encoded_bytes)")
            fmt.sbprintln(&b, "        written, ok := ctx.chunk_codec.encode_blocks(pkt.blocks, buf[base_off:], ctx.chunk_scratch)")
            fmt.sbprintln(&b, "        if !ok do return false")
            fmt.sbprintln(&b, "        resize(buf, base_off + written)")
            fmt.sbprintln(&b, "        return true")
            fmt.sbprintln(&b, "    }")
            fmt.sbprintln(&b, "    mem_append_bytes(buf, slice.to_bytes(pkt.blocks))")
            fmt.sbprintln(&b, "    return true")
        } else if sd.is_pod {
            fmt.sbprintln(&b, "    mem_append_struct(buf, pkt)")
            fmt.sbprintln(&b, "    return true")
        } else {
            for f in sd.fields {
                switch f.kind {
                case .POD:
                    fmt.sbprintfln(&b, "    mem_append_struct(buf, pkt.%s)", f.name)
                case .String:
                    fmt.sbprintfln(&b, "    if !mem_append_string(buf, pkt.%s) do return false", f.name)
                case .Fixed_Len_Slice:
                    fmt.sbprintfln(&b, "    if len(pkt.%s) != %s do return false", f.name, f.len_const)
                    fmt.sbprintfln(&b, "    mem_append_bytes(buf, slice.to_bytes(pkt.%s))", f.name)
                case .Dyn_Slice:
                    fmt.sbprintfln(&b, "    mem_append_slice_dyn(buf, pkt.%s)", f.name)
                }
            }
            fmt.sbprintln(&b, "    return true")
        }
        fmt.sbprintln(&b, "}\n")

        fmt.sbprintfln(&b, "decode_%s :: proc(data: []byte, ctx: ^Codec_Context = nil) -> (%s, bool) {{",
        bind.struct_name, bind.struct_name)
        if is_chunk_pkt {
            fmt.sbprintfln(&b, "    v_coord, ok_coord := op_read_struct(data, %s)", coord_type)
            fmt.sbprintln(&b, "    if !ok_coord do return {}, false")
            fmt.sbprintfln(&b, "    payload := data[size_of(%s):]", coord_type)
            fmt.sbprintln(&b, "    if len(payload) == CHUNK_BLOCK_COUNT * size_of(u16) {")
            fmt.sbprintln(&b, "        blocks, ok := mem_read_slice_fixed_alloc(payload, u16, CHUNK_BLOCK_COUNT)")
            fmt.sbprintfln(&b, "        return %s{{coord = v_coord, blocks = blocks}}, ok", bind.struct_name)
            fmt.sbprintln(&b, "    }")
            fmt.sbprintln(&b, "    if ctx == nil || ctx.chunk_codec.decode_blocks == nil do return {}, false")
            fmt.sbprintln(&b, "    blocks := make([]u16, CHUNK_BLOCK_COUNT)")
            fmt.sbprintln(&b, "    if !ctx.chunk_codec.decode_blocks(payload, blocks) { delete(blocks); return {}, false }")
            fmt.sbprintfln(&b, "    return %s{{coord = v_coord, blocks = blocks}}, true", bind.struct_name)
        } else if sd.is_pod {
            fmt.sbprintfln(&b, "    return op_read_struct(data, %s)", bind.struct_name)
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
                    fmt.sbprintfln(&b, "    v_%s, ok_%s := op_read_struct(data[off:], %s)", f.name, f.name, f.type_str)
                    fmt.sbprintfln(&b, "    if !ok_%s {{", f.name); emit_cleanup(&b, alloced[:]); fmt.sbprintln(&b, "        return {}, false\n    }")
                    fmt.sbprintfln(&b, "    off += size_of(%s)", f.type_str)
                case .String:
                    fmt.sbprintfln(&b, "    v_%s, ok_%s := mem_read_string_alloc(data[off:])", f.name, f.name)
                    fmt.sbprintfln(&b, "    if !ok_%s {{", f.name); emit_cleanup(&b, alloced[:]); fmt.sbprintln(&b, "        return {}, false\n    }")
                    fmt.sbprintfln(&b, "    off += size_of(u16) + len(v_%s)", f.name)
                    append(&alloced, f.name)
                case .Fixed_Len_Slice:
                    fmt.sbprintfln(&b, "    v_%s, ok_%s := mem_read_slice_fixed_alloc(data[off:], %s, %s)", f.name, f.name, f.elem_type_str, f.len_const)
                    fmt.sbprintfln(&b, "    if !ok_%s {{", f.name); emit_cleanup(&b, alloced[:]); fmt.sbprintln(&b, "        return {}, false\n    }")
                    fmt.sbprintfln(&b, "    off += %s * size_of(%s)", f.len_const, f.elem_type_str)
                    append(&alloced, f.name)
                case .Dyn_Slice:
                    fmt.sbprintfln(&b, "    v_%s, step_%s, ok_%s := mem_read_slice_dyn_alloc(data[off:], %s)", f.name, f.name, f.name, f.elem_type_str)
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