// Command fix writes differential fixtures: what go-multiversion turns each
// packet into between the native protocol and 1.16.100.
//
// Record: u32 id, u32 seed, u32 len + input, u32 count, count * (u32 len + output).
// Inputs and outputs carry the packet header. A count of 0xffffffff marks an
// input the reference could not convert (it panicked).
package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"math/rand"
	"oracle/rnd"
	"os"
	"reflect"
	"sort"
	"strconv"

	"github.com/go-gl/mathgl/mgl32"
	"github.com/sandertv/gophertunnel/minecraft"
	"github.com/sandertv/gophertunnel/minecraft/protocol"
	"github.com/sandertv/gophertunnel/minecraft/protocol/packet"
	multiversion "github.com/shawtymarco/go-multiversion"
)

var shield int32

func header(b *bytes.Buffer, id uint32) {
	var tmp [5]byte
	n := binary.PutUvarint(tmp[:], uint64(id))
	b.Write(tmp[:n])
}

func enc(pk packet.Packet, id uint32, mk func(minecraft.ByteWriter) protocol.IO) (out []byte, err string) {
	defer func() {
		if x := recover(); x != nil {
			err = fmt.Sprint(x)
		}
	}()
	var b bytes.Buffer
	header(&b, id)
	pk.Marshal(mk(&b))
	return b.Bytes(), ""
}

func put(w *bytes.Buffer, v uint32) { binary.Write(w, binary.LittleEndian, v) }
func blob(w *bytes.Buffer, b []byte) { put(w, uint32(len(b))); w.Write(b) }

func main() {
	blocks, items := rnd.Load()
	for _, it := range items {
		if it.Name == "minecraft:shield" {
			shield = int32(it.RuntimeID)
		}
	}
	ps, err := multiversion.ProtocolsWithRegistries(blocks, items)
	if err != nil {
		panic(err)
	}
	var old minecraft.Protocol
	for _, p := range ps {
		if p.ID() == 419 {
			old = p
		}
	}
	seeds := 24
	if len(os.Args) > 2 {
		seeds, _ = strconv.Atoi(os.Args[2])
	}
	dir := os.Args[1]
	native := func(w minecraft.ByteWriter) protocol.IO { return protocol.NewWriter(w, shield) }
	// The shield has another runtime ID in the 1.16.100 item table
	const oldShield = 355
	legacy := func(w minecraft.ByteWriter) protocol.IO { return old.NewWriter(w, oldShield) }
	fill := func(pk packet.Packet, seed int64, full bool) {
		f := &rnd.Filler{R: rand.New(rand.NewSource(seed)), Items: items, Blocks: len(blocks), Full: full}
		f.Fill(reflect.ValueOf(pk).Elem(), "", reflect.Value{})
	}
	stats := map[string]int{}

	// Clientbound: native in, 1.16.100 out.
	{
		var out bytes.Buffer
		pool := packet.NewServerPool()
		ids := []int{}
		for id := range pool {
			ids = append(ids, int(id))
		}
		sort.Ints(ids)
		for _, id := range ids {
			for seed := 0; seed < seeds; seed++ {
				pk := pool[uint32(id)]()
				ok := func() (ok bool) {
					defer func() { recover() }()
					fill(pk, int64(seed), seed%2 == 0)
					return true
				}()
				if !ok {
					continue
				}
				in, e := enc(pk, uint32(id), native)
				if e != "" {
					stats["native encode failed"]++
					continue
				}
				// Convert what a proxy would have read, not the filled struct.
				fresh := pool[uint32(id)]()
				if !func() (ok bool) {
					defer func() { recover() }()
					r := bytes.NewBuffer(bytes.Clone(in))
					binary.ReadUvarint(r)
					fresh.Marshal(protocol.NewReader(r, shield, false))
					return r.Len() == 0
				}() {
					stats["native decode failed"]++
					continue
				}
				var outs [][]byte
				failed := func() (failed bool) {
					defer func() {
						if x := recover(); x != nil {
							failed = true
						}
					}()
					for _, o := range old.ConvertFromLatest(fresh, nil) {
						b, e := enc(o, o.ID(), legacy)
						if e != "" {
							panic(e)
						}
						outs = append(outs, b)
					}
					return false
				}()
				put(&out, uint32(id))
				put(&out, uint32(seed))
				blob(&out, in)
				if failed {
					put(&out, 0xffffffff)
					stats["reference panicked (clientbound)"]++
					continue
				}
				put(&out, uint32(len(outs)))
				for _, o := range outs {
					blob(&out, o)
				}
				stats["clientbound"]++
			}
		}
		if err := os.WriteFile(dir+"/clientbound.bin", out.Bytes(), 0o644); err != nil {
			panic(err)
		}
	}

	// Serverbound: 1.16.100 in, native out.
	{
		var out bytes.Buffer
		pool := old.Packets(true)
		nativePool := packet.NewClientPool()
		ids := []int{}
		for id := range pool {
			ids = append(ids, int(id))
		}
		sort.Ints(ids)
		for _, id := range ids {
			for seed := 0; seed < seeds; seed++ {
				pk := pool[uint32(id)]()
				ok := func() (ok bool) {
					defer func() { recover() }()
					if c, has := nativePool[uint32(id)]; has {
						n := c()
						fill(n, int64(seed), seed%2 == 0)
						if setInner(pk, n) {
							return true
						}
					}
					fill(pk, int64(seed), seed%2 == 0)
					return true
				}()
				if !ok {
					continue
				}
				in, e := enc(pk, uint32(id), legacy)
				if e != "" {
					stats["legacy encode failed"]++
					continue
				}
				fresh := pool[uint32(id)]()
				if !func() (ok bool) {
					defer func() { recover() }()
					r := bytes.NewBuffer(bytes.Clone(in))
					binary.ReadUvarint(r)
					fresh.Marshal(old.NewReader(r, oldShield, false))
					return r.Len() == 0
				}() {
					stats["legacy decode failed"]++
					continue
				}
				var outs [][]byte
				failed := func() (failed bool) {
					defer func() {
						if x := recover(); x != nil {
							failed = true
						}
					}()
					for _, o := range old.ConvertToLatest(fresh, nil) {
						b, e := enc(o, o.ID(), native)
						if e != "" {
							panic(e)
						}
						outs = append(outs, b)
					}
					return false
				}()
				put(&out, uint32(id))
				put(&out, uint32(seed))
				blob(&out, in)
				if failed {
					put(&out, 0xffffffff)
					stats["reference panicked (serverbound)"]++
					continue
				}
				put(&out, uint32(len(outs)))
				for _, o := range outs {
					blob(&out, o)
				}
				stats["serverbound"]++
			}
		}
		if err := os.WriteFile(dir+"/serverbound.bin", out.Bytes(), 0o644); err != nil {
			panic(err)
		}
	}
	// Hand-made packets whose meaning, not only their layout, is translated.
	{
		block := func(name string) int32 {
			for i, st := range blocks {
				if st.Name == name {
					return int32(i)
				}
			}
			panic(name)
		}
		item := func(name string) int32 {
			for _, it := range items {
				if it.Name == name {
					return int32(it.RuntimeID)
				}
			}
			panic(name)
		}
		pos := mgl32.Vec3{1.5, 64, -3.25}
		event := func(kind, data int32) packet.Packet {
			return &packet.LevelEvent{EventType: kind, Position: pos, EventData: data}
		}
		sound := func(name string, extra int32) packet.Packet {
			return &packet.LevelSoundEvent{SoundType: name, Position: pos, ExtraData: extra, EntityType: "minecraft:player", EntityUniqueID: -1}
		}
		form := func(data string) packet.Packet {
			return &packet.ModalFormRequest{FormID: 7, FormData: []byte(data)}
		}
		list := []packet.Packet{
			event(2001, block("minecraft:stone")),
			event(2001, block("minecraft:oak_planks")),
			event(2001, block("minecraft:cherry_planks")),
			event(2014, 3<<24|block("minecraft:dirt")),
			event(0x4000|14, item("minecraft:diamond_sword")<<16|5),
			event(0x4000|14, item("minecraft:mace")<<16),
			event(0x4000|21, block("minecraft:sand")),
			event(0x4000|17, 0),
			event(0x4000|18, 0),
			event(0x4000|19, 0),
			event(0x4000|60, 9),
			event(1003, 0),
			event(3600, 40),
			sound("door.open", block("minecraft:wooden_door")),
			sound("trapdoor.close", 0),
			sound("fence_gate.open", -1),
			sound("place", block("minecraft:stone")),
			sound("hit", block("minecraft:grass_block")),
			sound("item.use.on", block("minecraft:dirt")),
			sound("place", -1),
			sound("note", 5<<8|3),
			sound("note", 8<<8|12),
			sound("note", 2<<8|1),
			sound("attack.nodamage", -1),
			sound("mace.smash_ground", -1),
			form(`{"type":"form","title":"Pick","content":"Top","elements":[{"type":"header","text":"Head"},{"type":"button","text":"One","tooltip":"tip"},{"type":"divider"},{"type":"label","text":"Note"},{"type":"button","text":"Two","image":{"type":"path","data":"textures/items/apple"}}]}`),
			form(`{"type":"form","title":"Pick","content":"","elements":[{"type":"label","text":""},{"type":"label","text":"Only"},{"type":"button","text":"Go"}]}`),
			form(`{"type":"form","title":"Old","content":"Body","buttons":[{"text":"One"}]}`),
			form(`{"type":"custom_form","title":"Set","content":[{"type":"header","text":"Head"},{"type":"divider"},{"type":"input","text":"Name","placeholder":"","default":"x","tooltip":"tip"},{"type":"toggle","text":"On","default":true},{"type":"slider","text":"S","min":0,"max":10,"step":1,"default":5}]}`),
			form(`{"type":"modal","title":"Sure","content":"Really","button1":"Yes","button2":"No"}`),
			form(`not a form`),
		}
		var out bytes.Buffer
		for n, pk := range list {
			in, e := enc(pk, pk.ID(), native)
			if e != "" {
				panic(e)
			}
			put(&out, pk.ID())
			put(&out, uint32(n))
			blob(&out, in)
			converted := old.ConvertFromLatest(pk, nil)
			put(&out, uint32(len(converted)))
			for _, o := range converted {
				b, e := enc(o, o.ID(), legacy)
				if e != "" {
					panic(e)
				}
				blob(&out, b)
			}
			stats["cases"]++
		}
		if err := os.WriteFile(dir+"/cases.bin", out.Bytes(), 0o644); err != nil {
			panic(err)
		}
	}
	keys := []string{}
	for k := range stats {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		fmt.Println(k, stats[k])
	}
}
