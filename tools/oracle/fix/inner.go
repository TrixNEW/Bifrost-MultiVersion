package main
import ("reflect"; "unsafe"; "github.com/sandertv/gophertunnel/minecraft/protocol/packet")
// setInner replaces the native packet inside a historical wrapper.
func setInner(outer, native packet.Packet) bool {
	v := reflect.ValueOf(outer)
	for v.Kind() == reflect.Ptr {
		e := v.Elem()
		if e.Kind() == reflect.Struct {
			for i := 0; i < e.NumField(); i++ {
				ft := e.Type().Field(i)
				if ft.Type.String() == "packet.Packet" {
					p := reflect.NewAt(ft.Type, unsafe.Pointer(e.Field(i).UnsafeAddr())).Elem()
					if reflect.TypeOf(p.Interface()) == reflect.TypeOf(native) {
						p.Set(reflect.ValueOf(native))
						return true
					}
					v = reflect.ValueOf(p.Interface())
					goto next
				}
			}
		}
		if e.Type() == reflect.TypeOf(native).Elem() {
			e.Set(reflect.ValueOf(native).Elem())
			return true
		}
		return false
	next:
	}
	return false
}
