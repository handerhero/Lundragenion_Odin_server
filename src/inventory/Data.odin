package inventory

import "core:mem"
import ct "../contracts"

DEFAULT_MAX_STACK :: u16(64)
BLOB_ALIGN        :: 16

Inventory :: ct.Inventory

ALL_BAG_ITEMS_MASK :: ct.Slot_Accept_Mask{
    .Common_Item, .Material, .Tool, .Block_Item,
    .Head, .Torso, .Hands, .Legs, .Feet, .Main_Hand, .Off_Hand,
    .Artifact, .Backpack,
}

PRESET_HOTBAR_SLOTS         :: 9
PRESET_MAIN_SLOTS           :: 27
PRESET_BODY_SLOTS           :: len(ct.Body_Slot)
PRESET_BASE_ARTIFACT_SLOTS  :: 2
PRESET_MAX_ARTIFACT_SLOTS   :: 6
PRESET_MAX_BACKPACK_SLOTS   :: 2
PRESET_MAX_BACKPACK_STORAGE :: 27
PRESET_CRAFT_INPUT_SLOTS    :: 4

@(rodata)
BODY_SLOT_MASKS := [PRESET_BODY_SLOTS]ct.Slot_Accept_Mask{
ct.Body_Slot.Head      = {.Head},
ct.Body_Slot.Torso     = {.Torso},
ct.Body_Slot.Hands     = {.Hands},
ct.Body_Slot.Legs      = {.Legs},
ct.Body_Slot.Feet      = {.Feet},
ct.Body_Slot.Main_Hand = {.Main_Hand, .Tool, .Block_Item},
ct.Body_Slot.Off_Hand  = {.Off_Hand, .Tool, .Block_Item},
}


DEFAULT_HOTBAR_FLAGS :: ct.Ext_Flags{.Unlocked, .Visible, .Auto_Insert, .Count_For_Craft}
DEFAULT_MAIN_FLAGS   :: ct.Ext_Flags{.Unlocked, .Visible, .Auto_Insert, .Count_For_Craft}
DEFAULT_BODY_FLAGS   :: ct.Ext_Flags{.Unlocked, .Visible, .Equip_Stats, .Provides_Capacity, .Per_Slot_Masks}
DEFAULT_ART_FLAGS    :: ct.Ext_Flags{.Unlocked, .Visible, .Equip_Stats}
DEFAULT_BPEQ_FLAGS   :: ct.Ext_Flags{.Unlocked, .Visible, .Provides_Capacity}
DEFAULT_BPST_FLAGS   :: ct.Ext_Flags{.Unlocked, .Visible, .Auto_Insert, .Count_For_Craft}
DEFAULT_CRAFT_FLAGS  :: ct.Ext_Flags{.Unlocked, .Visible, .Craft_Source, .Mark_Craft_Dirty}

Ext_Desc :: struct {
    kind:               ct.Ext_Kind,
    name:               string,
    flags:              ct.Ext_Flags,
    priority:           i16,
    slot_cap:           u16,
    slot_count:         u16,
    explicit_count:     bool,
    accept_mask:        ct.Slot_Accept_Mask,
    slot_masks:         []ct.Slot_Accept_Mask,
    max_stack_override: u16,
    owner_ext:          ct.Ext_Id,
    owner_slot:         u16,
    initial_data_size:  u32,
    aux:                [4]u64,
}

// Планы изменений, рассчитываемые в Operations и исполняемые в Orchestration через Memory (п. 5.3.2)

Ext_Add_Plan :: struct {
    ext:           ct.Inventory_Extension,
    old_slots_len: int,
    new_slots_len: int,
    old_blob_len:  int,
    new_blob_len:  int,
    select_hotbar: bool,
}

Ext_Remove_Plan :: struct {
    ext_idx:       int,
    id:            ct.Ext_Id,
    slot_off:      int,
    slot_cap:      int,
    old_slots_len: int,
    new_slots_len: int,
    old_blob_len:  int,
    new_blob_len:  int,
    mark_dirty:    bool,
}

Ext_Resize_Plan :: struct {
    ext_idx:           int,
    id:                ct.Ext_Id,
    old_cap:           u16,
    new_cap:           u16,
    new_active:        u16,
    old_slots_len:     int,
    new_slots_len:     int,
    old_blob_len:      int,
    new_blob_len:      int,
    old_masks_aligned: int,
    new_masks_aligned: int,
}

Ext_Blob_Data_Plan :: struct {
    ext_idx:          int,
    new_size:         u32,
    old_blob_len:     int,
    new_blob_len:     int,
    old_aligned_cap:  int,
    new_aligned_cap:  int,
    data_off:         u32,
}

Capacity_Sync_Plan :: struct {
    art_id:       ct.Ext_Id,
    art_target:   u16,
    art_grow:     bool,
    bag_id:       ct.Ext_Id,
    bag_target:   u16,
    bag_grow:     bool,
}

// Состояние ветки инвентарей для макро-цикла Init -> Run -> Exit
Inventory_Branch_State :: struct {
    initialized:    bool,
    allocator:      mem.Allocator,
    slot_predicate: ct.Slot_Predicate_Proc, // O-хук, привязывается только в Init
    inventories:    []Inventory,
}