package inventory

import ct "../contracts"

DEFAULT_MAX_STACK :: u16(64)

Inventory :: ct.Inventory

ALL_BAG_ITEMS_MASK :: ct.Slot_Accept_Mask{
    .Common_Item, .Material, .Tool, .Block_Item,
    .Head, .Torso, .Hands, .Legs, .Feet, .Main_Hand, .Off_Hand,
    .Artifact, .Backpack,
}

// Маски для частей тела — расширяются синхронно с ct.Body_Slot
@(rodata)
BODY_SLOT_MASKS := [ct.INVENTORY_BODY_SLOTS]ct.Slot_Accept_Mask{
    ct.Body_Slot.Head      = {.Head},
    ct.Body_Slot.Torso     = {.Torso},
    ct.Body_Slot.Hands     = {.Hands},
    ct.Body_Slot.Legs      = {.Legs},
    ct.Body_Slot.Feet      = {.Feet},
    ct.Body_Slot.Main_Hand = {.Main_Hand, .Tool, .Block_Item},
    ct.Body_Slot.Off_Hand  = {.Off_Hand, .Tool, .Block_Item},
}