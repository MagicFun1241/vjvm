package vjvm

// Value is a marshalled Java value crossing the C-ABI. Construct with
// IntVal/LongVal/DoubleVal/BoolVal/StrVal/RefVal; read back with the
// As* accessors or Kind/Int/Double/Ref fields directly.
type Value struct {
	// Kind is one of KindVoid, KindInt, KindLong, KindDouble, KindRef.
	Kind ValueKind
	// Int holds int/boolean/char/short/byte payloads.
	Int int64
	// Double holds double/float payloads.
	Double float64
	// Ref holds a Java object reference handle (0 = null). String values
	// are object references; read them with StringOf.
	Ref uint64
	// str is retained only while marshalling StrVal values; CallStatic
	// materializes it into a java/lang/String before the call.
	str string
}

// ValueKind discriminates Value payloads.
type ValueKind int32

// Value kinds, matching the C-ABI tags in capi/capi.v.
const (
	KindVoid   ValueKind = 0
	KindInt    ValueKind = 1
	KindLong   ValueKind = 2
	KindDouble ValueKind = 3
	KindRef    ValueKind = 4
)

// IntVal wraps an int/boolean/char/short/byte value.
func IntVal(v int64) Value { return Value{Kind: KindInt, Int: v} }

// BoolVal wraps a boolean value.
func BoolVal(v bool) Value {
	if v {
		return Value{Kind: KindInt, Int: 1}
	}
	return Value{Kind: KindInt, Int: 0}
}

// LongVal wraps a long value.
func LongVal(v int64) Value { return Value{Kind: KindLong, Int: v} }

// DoubleVal wraps a double value.
func DoubleVal(v float64) Value { return Value{Kind: KindDouble, Double: v} }

// RefVal wraps a Java object reference handle (0 = null).
func RefVal(ref uint64) Value { return Value{Kind: KindRef, Ref: ref} }

// Int returns the payload as int64 when Kind is KindInt.
func (v Value) AsInt() (int64, bool) {
	if v.Kind != KindInt {
		return 0, false
	}
	return v.Int, true
}

// Bool returns the payload as bool when Kind is KindInt (nonzero = true).
func (v Value) AsBool() (bool, bool) {
	if v.Kind != KindInt {
		return false, false
	}
	return v.Int != 0, true
}

// Long returns the payload as int64 when Kind is KindLong.
func (v Value) AsLong() (int64, bool) {
	if v.Kind != KindLong {
		return 0, false
	}
	return v.Int, true
}

// Double returns the payload as float64 when Kind is KindDouble.
func (v Value) AsDouble() (float64, bool) {
	if v.Kind != KindDouble {
		return 0, false
	}
	return v.Double, true
}
