package main

import (
	"bytes"
	"encoding/binary"
	"oracle/rnd"

	"github.com/sandertv/gophertunnel/minecraft"
	"github.com/sandertv/gophertunnel/minecraft/protocol"
	"github.com/sandertv/gophertunnel/minecraft/protocol/packet"
	"github.com/shawtymarco/go-multiversion/mapping"
	multiversion "github.com/shawtymarco/go-multiversion"
)

type env struct {
	blocks rnd.Registry
	items  []protocol.ItemEntry
	old    minecraft.Protocol
	shield int32
}

var _ mapping.BlockState

func load() *env {
	e := &env{}
	e.blocks, e.items = rnd.Load()
	for _, it := range e.items {
		if it.Name == "minecraft:shield" {
			e.shield = int32(it.RuntimeID)
		}
	}
	ps, err := multiversion.ProtocolsWithRegistries(e.blocks, e.items)
	if err != nil {
		panic(err)
	}
	for _, p := range ps {
		if p.ID() == 419 {
			e.old = p
		}
	}
	return e
}

// down converts a native packet and returns the 1.16.100 bodies.
func (e *env) down(pk packet.Packet) (out [][]byte) {
	defer func() { recover() }()
	for _, o := range e.old.ConvertFromLatest(pk, nil) {
		var b bytes.Buffer
		o.Marshal(e.old.NewWriter(&b, e.shield))
		out = append(out, b.Bytes())
	}
	return out
}

// up decodes a 1.16.100 body of packet id and returns the native packets.
func (e *env) up(id uint32, body []byte) (out []packet.Packet) {
	defer func() { recover() }()
	pk := e.old.Packets(true)[id]()
	pk.Marshal(e.old.NewReader(bytes.NewBuffer(body), e.shield, false))
	return e.old.ConvertToLatest(pk, nil)
}

type rd struct {
	b []byte
	i int
}

func (r *rd) u8() byte { v := r.b[r.i]; r.i++; return v }
func (r *rd) vu() uint64 {
	v, n := binary.Uvarint(r.b[r.i:])
	r.i += n
	return v
}
func (r *rd) vi() int64 {
	v, n := binary.Varint(r.b[r.i:])
	r.i += n
	return v
}
