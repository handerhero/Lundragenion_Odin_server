package server_io

import "core:mem"

op_read_packet_id :: #force_inline proc "contextless" (raw: []byte) -> (id: Packet_Id, body: []byte, ok: bool) {
    if len(raw) < 2 do return 0, nil, false
    id = Packet_Id(u16(raw[0]) | (u16(raw[1]) << 8))
    return id, raw[2:], true
}

op_read_struct :: #force_inline proc "contextless" (b: []byte, $T: typeid) -> (val: T, ok: bool) {
    if len(b) < size_of(T) do return {}, false
    mem.copy(&val, raw_data(b), size_of(T))
    return val, true
}

op_packet_lookup :: #force_inline proc "contextless" (r: ^Net_Registry, name: string) -> (Packet_Id, bool) {
    if r == nil do return 0, false
    return r.pkt_by_name[name]
}

op_channel_lookup :: #force_inline proc "contextless" (r: ^Net_Registry, name: string) -> (Channel_Id, bool) {
    if r == nil do return 0, false
    return r.ch_by_name[name]
}

op_packet_allowed :: #force_inline proc "contextless" (r: ^Net_Registry, id: Packet_Id, origin: Packet_Origin) -> bool {
    if r == nil || int(id) == 0 || int(id) >= len(r.pkt_specs) do return false
    switch r.pkt_specs[id].direction {
    case .Both:             return true
    case .Client_To_Server: return origin == .From_Client
    case .Server_To_Client: return origin == .From_Server
    }
    return false
}

op_packet_channel :: #force_inline proc "contextless" (r: ^Net_Registry, id: Packet_Id) -> u8 {
    if r == nil || int(id) >= len(r.pkt_specs) do return 0
    return u8(r.pkt_specs[id].channel)
}