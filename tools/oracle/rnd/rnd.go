// Package rnd fills gophertunnel packets with deterministic random values.
package rnd

import (
	"bytes"
	"fmt"
	"math/rand"
	"reflect"
	"sort"
	"strings"
	"unsafe"

	"github.com/go-gl/mathgl/mgl32"
	"github.com/sandertv/gophertunnel/minecraft/nbt"
	"github.com/sandertv/gophertunnel/minecraft/protocol"
	"github.com/sandertv/gophertunnel/minecraft/protocol/packet"
	native "github.com/shawtymarco/go-multiversion/data/v2259"
	"github.com/shawtymarco/go-multiversion/mapping"
	"hash/fnv"
	"maps"
)

type Registry []mapping.BlockState

func (r Registry) BlockCount() int { return len(r) }
func (r Registry) AirRuntimeID() uint32 {
	for id, s := range r {
		if s.Name == "minecraft:air" {
			return uint32(id)
		}
	}
	panic("no air")
}
func (r Registry) RuntimeIDToState(id uint32) (string, map[string]any, bool) {
	if id >= uint32(len(r)) {
		return "", nil, false
	}
	return r[id].Name, maps.Clone(r[id].Properties), true
}

func fnv1(s string) uint64 { h := fnv.New64(); h.Write([]byte(s)); return h.Sum64() }

func Load() (Registry, []protocol.ItemEntry) {
	states, err := native.BlockStates()
	if err != nil {
		panic(err)
	}
	sort.SliceStable(states, func(i, j int) bool { return fnv1(states[i].Name) < fnv1(states[j].Name) })
	items, err := native.Items()
	if err != nil {
		panic(err)
	}
	entries := make([]protocol.ItemEntry, 0, len(items))
	for name, it := range items {
		entries = append(entries, Entry(name, it))
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].RuntimeID < entries[j].RuntimeID })
	reg := make(Registry, len(states))
	for i, st := range states {
		reg[i] = mapping.BlockState{Name: st.Name, Properties: st.Properties, Version: st.Version}
	}
	return reg, entries
}

type Filler struct {
	R      *rand.Rand
	Items  []protocol.ItemEntry
	Blocks int
	// Full makes every optional present, slices of one element, for layout dumps.
	Full bool
	// NoNBT leaves NBT maps small.
	depth int
}

var txData = []reflect.Type{
	reflect.TypeOf(&protocol.NormalTransactionData{}), reflect.TypeOf(&protocol.MismatchTransactionData{}),
	reflect.TypeOf(&protocol.UseItemTransactionData{}), reflect.TypeOf(&protocol.UseItemOnEntityTransactionData{}),
	reflect.TypeOf(&protocol.ReleaseItemTransactionData{}),
}

func (f *Filler) n(max int) int { return f.R.Intn(max) }

func (f *Filler) integer() uint64 {
	switch f.n(8) {
	case 0, 1, 2:
		return uint64(f.n(4))
	case 3, 4:
		return uint64(f.n(24))
	case 5:
		return uint64(f.n(200))
	case 6:
		return uint64(f.n(40000))
	default:
		return f.R.Uint64()
	}
}

var words = []string{"", "a", "minecraft:stone", "minecraft:diamond_sword", "hello world", "minecraft:pig", "minecraft:oak_log", "x.y.z", "minecraft:zombie_spawn_egg", "1.21.0", "{\"rawtext\":[]}", "minecraft:lit_pumpkin", "stone", "\u00e9\u00fc", "minecraft:ice_caves"}

func (f *Filler) str() string {
	if f.n(6) == 0 {
		return strings.Repeat("q", f.n(300))
	}
	return words[f.n(len(words))]
}

func (f *Filler) NBTMap(depth int) map[string]any {
	m := map[string]any{}
	// One key at most: the reference re-encodes compounds in Go's random map
	// order, so a second key would make its output differ from run to run.
	for i, n := 0, f.n(2); i < n; i++ {
		k := string(rune('a' + f.n(26)))
		switch f.n(9) {
		case 0:
			m[k] = byte(f.n(256))
		case 1:
			m[k] = int16(f.R.Uint32())
		case 2:
			m[k] = int32(f.integer())
		case 3:
			m[k] = int64(f.integer())
		case 4:
			m[k] = f.R.Float32()
		case 5:
			m[k] = f.str()
		case 6:
			if depth < 2 {
				m[k] = f.NBTMap(depth + 1)
			}
		case 7:
			m[k] = []any{int32(1), int32(f.integer())}
		case 8:
			m[k] = f.R.Float64()
		}
	}
	return m
}

func (f *Filler) bytes(n int) []byte {
	b := make([]byte, n)
	f.R.Read(b)
	return b
}

func (f *Filler) setItem(id reflect.Value) {
	if f.n(6) == 0 {
		id.SetInt(0)
		return
	}
	id.SetInt(int64(f.Items[f.n(len(f.Items))].RuntimeID))
}

func (f *Filler) iface(v reflect.Value, name string, parent reflect.Value) {
	t := v.Type()
	pick := func(ts []reflect.Type) {
		p := reflect.New(ts[f.n(len(ts))].Elem())
		f.Fill(p.Elem(), "", reflect.Value{})
		v.Set(p)
	}
	switch t {
	case reflect.TypeOf((*protocol.InventoryTransactionData)(nil)).Elem():
		pick(txData)
		return
	}
	for _, c := range Ctors[t.String()] {
		_ = c
	}
	if c := Ctors[t.String()]; len(c) != 0 {
		x := c[f.n(len(c))]()
		p := reflect.ValueOf(x)
		f.Fill(p.Elem(), "", reflect.Value{})
		v.Set(p)
		return
	}
	if t.NumMethod() == 0 {
		pt := ""
		if parent.IsValid() {
			pt = parent.Type().String()
		}
		switch pt {
		case "protocol.GameRule":
			switch f.n(3) {
			case 0:
				v.Set(reflect.ValueOf(f.n(2) == 0))
			case 1:
				v.Set(reflect.ValueOf(uint32(f.integer())))
			case 2:
				v.Set(reflect.ValueOf(f.R.Float32()))
			}
		case "packet.RequestAbility":
			if f.n(2) == 0 {
				v.Set(reflect.ValueOf(f.n(2) == 0))
			} else {
				v.Set(reflect.ValueOf(f.R.Float32()))
			}
		case "protocol.PackSetting":
			switch f.n(3) {
			case 0:
				v.Set(reflect.ValueOf(f.n(2) == 0))
			case 1:
				v.Set(reflect.ValueOf(f.R.Float32()))
			case 2:
				v.Set(reflect.ValueOf(f.str()))
			}
		default:
			v.Set(reflect.ValueOf(f.str()))
		}
		return
	}
	panic(fmt.Sprintf("no constructor for interface %v (%v)", t, name))
}

// Ctors lists constructors for interface typed fields.
var Ctors = map[string][]func() any{}

func writable(v reflect.Value) reflect.Value {
	if v.CanSet() {
		return v
	}
	return reflect.NewAt(v.Type(), unsafe.Pointer(v.UnsafeAddr())).Elem()
}

func (f *Filler) Metadata() protocol.EntityMetadata {
	m := protocol.EntityMetadata{}
	for i, n := 0, f.n(8); i < n; i++ {
		k := uint32(f.n(140))
		switch f.n(9) {
		case 0:
			m[k] = byte(f.n(256))
		case 1:
			m[k] = int16(f.R.Uint32())
		case 2:
			m[k] = int32(f.integer())
		case 3:
			m[k] = f.R.Float32()
		case 4:
			m[k] = f.str()
		case 5:
			m[k] = f.NBTMap(1)
		case 6:
			m[k] = protocol.BlockPos{int32(f.integer()), int32(f.integer()), int32(f.integer())}
		case 7:
			m[k] = int64(f.integer())
		case 8:
			m[k] = mgl32.Vec3{f.R.Float32(), 2, 3}
		}
	}
	if f.n(2) == 0 {
		m[protocol.EntityDataKeyFlags] = int64(f.R.Uint64())
		m[protocol.EntityDataKeyFlagsTwo] = int64(f.R.Uint64())
	}
	return m
}

func (f *Filler) Fill(v reflect.Value, name string, parent reflect.Value) {
	t := v.Type()
	switch t.String() {
	case "protocol.Bitset":
		b := protocol.NewBitset(f.bitsetSize(name, parent))
		for i := 0; i < b.Len(); i++ {
			if f.n(4) == 0 {
				b.Set(i)
			}
		}
		v.Set(reflect.ValueOf(b))
		return
	case "protocol.InputFlags":
		b := protocol.NewInputFlags(packet.InputFlagCount)
		for i := 0; i < b.Len(); i++ {
			if f.n(8) == 0 {
				b.Set(i)
			}
		}
		v.Set(reflect.ValueOf(b))
		return
	case "protocol.EntityMetadata":
		v.Set(reflect.ValueOf(f.Metadata()))
		return
	case "map[string]interface {}":
		v.Set(reflect.ValueOf(f.NBTMap(0)))
		return
	case "protocol.ItemType":
		f.setItem(v.FieldByName("NetworkID"))
		if v.FieldByName("NetworkID").Int() != 0 {
			v.FieldByName("MetadataValue").SetUint(uint64(f.n(20)))
		}
		return
	}
	switch v.Kind() {
	case reflect.Struct:
		for i := 0; i < v.NumField(); i++ {
			fv := writable(v.Field(i))
			f.Fill(fv, t.Field(i).Name, v)
		}
		if strings.HasPrefix(t.String(), "protocol.Optional[") {
			if f.Full {
				writable(v.Field(0)).SetBool(true)
			}
			if !writable(v.Field(0)).Bool() {
				writable(v.Field(1)).SetZero()
			}
		}
		if t.String() == "protocol.Skin" {
			sk := v.Addr().Interface().(*protocol.Skin)
			sz := [][2]uint32{{0, 0}, {1, 2}, {4, 4}, {64, 1}}
			d := sz[1+f.n(3)]
			sk.SkinImageWidth, sk.SkinImageHeight, sk.SkinData = d[0], d[1], f.bytes(int(d[0]*d[1]*4))
			d = sz[f.n(4)]
			sk.CapeImageWidth, sk.CapeImageHeight, sk.CapeData = d[0], d[1], f.bytes(int(d[0]*d[1]*4))
			for i := range sk.Animations {
				d = sz[1+f.n(3)]
				a := &sk.Animations[i]
				a.ImageWidth, a.ImageHeight, a.ImageData = d[0], d[1], f.bytes(int(d[0]*d[1]*4))
			}
			sk.SkinGeometry, sk.AnimationData, sk.SkinResourcePatch = []byte("{}"), []byte{}, []byte("{\"a\":1}")
		}
		if t.String() == "protocol.ShapedRecipe" {
			r := v.Addr().Interface().(*protocol.ShapedRecipe)
			r.Width, r.Height = int32(1+f.n(3)), int32(1+f.n(3))
			r.Input = make([]protocol.ItemDescriptorCount, r.Width*r.Height)
			for i := range r.Input {
				f.Fill(reflect.ValueOf(&r.Input[i]).Elem(), "", reflect.Value{})
			}
		}
		if t.String() == "protocol.ItemStack" && v.FieldByName("ItemType").FieldByName("NetworkID").Int() == 0 {
			v.SetZero()
		}
	case reflect.Slice:
		if f.depth > 12 {
			return
		}
		n := []int{0, 1, 1, 2, 3, 5}[f.n(6)]
		if f.Full {
			n = 1
		}
		if t.Elem().Kind() == reflect.Uint8 {
			n = f.n(40)
			if name == "SerialisedBiomeDefinitions" {
				n = 0
			}
		}
		f.depth++
		s := reflect.MakeSlice(t, n, n)
		for i := 0; i < n; i++ {
			f.Fill(s.Index(i), name, parent)
		}
		f.depth--
		v.Set(s)
	case reflect.Array:
		for i := 0; i < v.Len(); i++ {
			f.Fill(v.Index(i), name, parent)
		}
	case reflect.Map:
		panic("map " + t.String())
	case reflect.Interface:
		f.iface(v, name, parent)
	case reflect.Ptr:
		p := reflect.New(t.Elem())
		f.Fill(p.Elem(), name, parent)
		v.Set(p)
	case reflect.Bool:
		v.SetBool(f.n(2) == 0)
	case reflect.String:
		v.SetString(f.str())
	case reflect.Float32, reflect.Float64:
		v.SetFloat(float64(float32(f.R.Intn(20000)-10000) / 64))
	case reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		x := int64(f.integer())
		if f.n(4) == 0 {
			x = -x
		}
		v.SetInt(reflect.ValueOf(x).Convert(t).Int())
		if name == "ItemNetworkID" || name == "NetworkID" {
			f.setItem(v)
		}
		if name == "BlockRuntimeID" {
			v.SetInt(int64(f.n(f.Blocks)))
		}
	case reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64, reflect.Uint:
		v.SetUint(reflect.ValueOf(f.integer()).Convert(t).Uint())
		if strings.Contains(name, "BlockRuntimeID") {
			v.SetUint(uint64(f.n(f.Blocks)))
		}
	default:
		panic("kind " + v.Kind().String())
	}
}

func (f *Filler) bitsetSize(name string, parent reflect.Value) int {
	return BitsetSizes[name]
}

// BitsetSizes maps field names to sizes.
var BitsetSizes = map[string]int{}

// Encode marshals natively, reporting whether the packet was representable.
func Encode(pk packet.Packet, shield int32) (out []byte, ok bool) {
	defer func() {
		if r := recover(); r != nil {
			ok = false
			LastPanic = fmt.Sprint(r)
		}
	}()
	var b bytes.Buffer
	pk.Marshal(protocol.NewWriter(&b, shield))
	return b.Bytes(), true
}

var LastPanic string

// Decode decodes natively into a fresh packet, requiring all bytes used.
func Decode(c func() packet.Packet, in []byte, shield int32) (pk packet.Packet, ok bool) {
	defer func() {
		if r := recover(); r != nil {
			ok = false
			LastPanic = fmt.Sprint(r)
		}
	}()
	pk = c()
	r := bytes.NewBuffer(bytes.Clone(in))
	pk.Marshal(protocol.NewReader(r, shield, false))
	return pk, r.Len() == 0
}

var _ = nbt.NetworkLittleEndian
