package vjvm

// capiVersion is the C-ABI version string of the companion shared library.
const capiVersion = "vjvm-capi 0.1.0"

// Status codes returned by C-ABI calls (capi/capi.v).
const (
	statusOK       = int32(0)
	statusExit     = int32(1)
	statusUncaught = int32(2)
	statusError    = int32(3)
	statusMisuse   = int32(-1)
)

// capValue mirrors the V struct CapValue (capi/capi.v) field-for-field.
// Do not reorder: the layout must match the V/C side exactly.
type capValue struct {
	Tag int32
	I   int64
	F   float64
	Ref uint64
}

// valueToCap marshals a Go Value into the C-ABI struct.
func valueToCap(v Value) capValue {
	return capValue{Tag: int32(v.Kind), I: v.Int, F: v.Double, Ref: v.Ref}
}

// capToValue unmarshals a C-ABI struct back into a Go Value.
func capToValue(c capValue) Value {
	return Value{Kind: ValueKind(c.Tag), Int: c.I, Double: c.F, Ref: c.Ref}
}
