// Command tables writes the lookup tables the 1.16.100 adapter embeds. Every
// value is read off go-multiversion's own conversions, so the tables cannot
// drift from the reference they are compared with.
package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"hash/fnv"
	"os"
	"sort"

	"github.com/sandertv/gophertunnel/minecraft/protocol"
	"github.com/sandertv/gophertunnel/minecraft/protocol/packet"
)

type out struct{ bytes.Buffer }

func (o *out) le(v any) { binary.Write(&o.Buffer, binary.LittleEndian, v) }

func fnv1(s string) uint64 { h := fnv.New64(); h.Write([]byte(s)); return h.Sum64() }

// networkHash is the block network ID servers use when they enable hashed IDs:
// FNV-1a over the little-endian NBT of {name, states} with sorted state names.
func networkHash(name string, properties map[string]any) uint32 {
	if name == "minecraft:unknown" {
		return 0xfffffffe
	}
	keys := make([]string, 0, len(properties))
	for k := range properties {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b bytes.Buffer
	str := func(s string) { binary.Write(&b, binary.LittleEndian, uint16(len(s))); b.WriteString(s) }
	b.Write([]byte{10, 0, 0, 8})
	str("name")
	str(name)
	b.WriteByte(10)
	str("states")
	for _, k := range keys {
		switch v := properties[k].(type) {
		case string:
			b.WriteByte(8)
			str(k)
			str(v)
		case uint8:
			b.WriteByte(1)
			str(k)
			b.WriteByte(v)
		case bool:
			b.WriteByte(1)
			str(k)
			if v {
				b.WriteByte(1)
			} else {
				b.WriteByte(0)
			}
		case int32:
			b.WriteByte(3)
			str(k)
			binary.Write(&b, binary.LittleEndian, v)
		default:
			panic(fmt.Sprintf("%s %s %T", name, k, v))
		}
	}
	b.Write([]byte{0, 0})
	h := fnv.New32a()
	h.Write(b.Bytes())
	return h.Sum32()
}

func (e *env) downItem(stack protocol.ItemStack) (id, meta int64) {
	stack.Count = 1
	res := e.down(&packet.MobEquipment{NewItem: protocol.ItemInstance{Stack: stack}})
	if len(res) != 1 {
		return 0, 0
	}
	r := &rd{b: res[0]}
	r.vu()
	if id = r.vi(); id == 0 {
		return 0, 0
	}
	return id, r.vi() >> 8
}

func (e *env) upItem(id int64, meta int) (protocol.ItemStack, bool) {
	var b []byte
	b = append(b, 0)
	b = binary.AppendVarint(b, id)
	b = binary.AppendVarint(b, int64(meta)<<8|1)
	b = append(b, 0, 0, 0, 0, 0, 0, 0)
	res := e.up(packet.IDMobEquipment, b)
	if len(res) != 1 {
		return protocol.ItemStack{}, false
	}
	st := res[0].(*packet.MobEquipment).NewItem.Stack
	return st, st.NetworkID != 0
}

func main() {
	e := load()
	dir := os.Args[1]

	// Blocks.
	var oldCount uint32
	toOld := make([]uint16, len(e.blocks))
	for i := range e.blocks {
		res := e.down(&packet.UpdateBlock{NewBlockRuntimeID: uint32(i)})
		r := &rd{b: res[0]}
		r.vi()
		r.vu()
		r.vi()
		toOld[i] = uint16(r.vu())
	}
	var toNative []uint32
	for id := uint32(0); ; id++ {
		var b []byte
		b = append(b, 0, 0, 0)
		b = binary.AppendUvarint(b, uint64(id))
		b = append(b, 0, 0)
		res := e.up(packet.IDUpdateBlock, b)
		if len(res) != 1 {
			break
		}
		toNative = append(toNative, res[0].(*packet.UpdateBlock).NewBlockRuntimeID)
		oldCount = id + 1
	}
	var blocks out
	blocks.le(uint32(len(e.blocks)))
	blocks.le(oldCount)
	blocks.le(e.blocks.AirRuntimeID())
	blocks.le(toOld)
	blocks.le(toNative)
	type name struct {
		hash  uint64
		first uint32
	}
	var names []name
	for i, st := range e.blocks {
		if i == 0 || e.blocks[i-1].Name != st.Name {
			names = append(names, name{fnv1(st.Name), uint32(i)})
		}
	}
	blocks.le(uint32(len(names)))
	for _, n := range names {
		blocks.le(n.hash)
		blocks.le(n.first)
	}
	hashes := make([]uint32, len(e.blocks))
	order := make([]uint16, len(e.blocks))
	for i, st := range e.blocks {
		hashes[i] = networkHash(st.Name, st.Properties)
		order[i] = uint16(i)
	}
	blocks.le(hashes)
	// Runtime IDs in ascending hash order, for finding a state by its hash.
	sort.Slice(order, func(i, j int) bool { return hashes[order[i]] < hashes[order[j]] })
	for i := 1; i < len(order); i++ {
		if hashes[order[i]] == hashes[order[i-1]] {
			panic("two states share a network hash")
		}
	}
	blocks.le(order)
	must(os.WriteFile(dir+"/blocks.bin", blocks.Bytes(), 0o644))

	// Items, native to 1.16.100.
	var items out
	lo, hi := int32(0), int32(0)
	for _, it := range e.items {
		lo, hi = min(lo, int32(it.RuntimeID)), max(hi, int32(it.RuntimeID))
	}
	plain := make([]int16, hi-lo+1)
	type special struct{ native, old, meta int16 }
	var specials []special
	for _, it := range e.items {
		id := int32(it.RuntimeID)
		a, am := e.downItem(protocol.ItemStack{ItemType: protocol.ItemType{NetworkID: id, MetadataValue: 0}})
		b, bm := e.downItem(protocol.ItemStack{ItemType: protocol.ItemType{NetworkID: id, MetadataValue: 77}})
		switch {
		case a == 0 && b == 0:
		case a == b && am == 0 && bm == 77:
			plain[id-lo] = int16(a)
		case a == b && am == bm:
			specials = append(specials, special{int16(id), int16(a), int16(am)})
		default:
			panic(it.Name)
		}
	}
	items.le(int16(lo))
	items.le(uint16(len(plain)))
	items.le(plain)
	items.le(uint16(len(specials)))
	items.le(specials)
	// The item a block shows as, by native block runtime ID.
	byName := map[string]int32{}
	for _, it := range e.items {
		byName[it.Name] = int32(it.RuntimeID)
	}
	type blockItem struct{ id, meta int16 }
	blockItems := make([]blockItem, len(e.blocks))
	for i, st := range e.blocks {
		id, meta := e.downItem(protocol.ItemStack{ItemType: protocol.ItemType{NetworkID: byName[st.Name]}, BlockRuntimeID: int32(i)})
		blockItems[i] = blockItem{int16(id), int16(meta)}
	}
	items.le(blockItems)

	// Items, 1.16.100 to native.
	var entries []protocol.ItemEntry
	func() {
		defer func() { recover() }()
		pk := e.old.Packets(false)[packet.IDStartGame]()
		for _, o := range e.old.ConvertToLatest(pk, nil) {
			if reg, ok := o.(*packet.ItemRegistry); ok {
				entries = reg.Items
			}
		}
	}()
	sort.Slice(entries, func(i, j int) bool { return entries[i].RuntimeID < entries[j].RuntimeID })
	lo, hi = 0, 0
	for _, it := range entries {
		lo, hi = min(lo, int32(it.RuntimeID)), max(hi, int32(it.RuntimeID))
	}
	back := make([]int16, hi-lo+1)
	type variant struct {
		old        int16
		meta       uint16
		native     int16
		nativeMeta uint16
		block      uint32
	}
	var variants []variant
	for _, it := range entries {
		id := int64(it.RuntimeID)
		probe, ok := e.upItem(id, 200)
		if ok && probe.BlockRuntimeID == 0 && probe.MetadataValue == 200 {
			back[int32(id)-lo] = int16(probe.NetworkID)
		}
		for m := 0; m < 128; m++ {
			st, ok := e.upItem(id, m)
			if !ok {
				continue
			}
			if st.BlockRuntimeID == 0 && st.MetadataValue == uint32(m) && int16(st.NetworkID) == back[int32(id)-lo] {
				continue
			}
			variants = append(variants, variant{int16(id), uint16(m), int16(st.NetworkID), uint16(st.MetadataValue), uint32(st.BlockRuntimeID)})
		}
	}
	items.le(int16(lo))
	items.le(uint16(len(back)))
	items.le(back)
	items.le(uint32(len(variants)))
	items.le(variants)
	// Native item names, for backends whose registry differs from the stock one.
	sort.Slice(e.items, func(i, j int) bool { return e.items[i].Name < e.items[j].Name })
	items.le(uint16(len(e.items)))
	for _, it := range e.items {
		items.le(int16(it.RuntimeID))
		items.le(uint8(len(it.Name)))
		items.WriteString(it.Name)
	}
	must(os.WriteFile(dir+"/items.bin", items.Bytes(), 0o644))

	// The item table 1.16.100 expects inside StartGame, ready to splice in.
	var table out
	var tmp [binary.MaxVarintLen64]byte
	table.Write(tmp[:binary.PutUvarint(tmp[:], uint64(len(entries)))])
	for _, it := range entries {
		table.Write(tmp[:binary.PutUvarint(tmp[:], uint64(len(it.Name)))])
		table.WriteString(it.Name)
		table.le(it.RuntimeID)
		table.le(it.ComponentBased)
	}
	must(os.WriteFile(dir+"/start_game_items.bin", table.Bytes(), 0o644))
	for _, it := range entries {
		if it.Name == "minecraft:shield" {
			fmt.Println("old shield", it.RuntimeID)
		}
	}
	fmt.Println("blocks", len(e.blocks), "old blocks", oldCount, "names", len(names), "items", len(plain), "specials", specials, "old items", len(back), "variants", len(variants), "native shield", e.shield)
}

func must(err error) {
	if err != nil {
		panic(err)
	}
}
