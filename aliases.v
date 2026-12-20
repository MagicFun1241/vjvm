module vjvm

import vjvm.core

// Public API surface. The engine lives in the core submodule; the root module
// re-exports it so embedders import only `vjvm`. Struct types alias cleanly;
// fn types are re-declared (aliasing an alias is not allowed in V).

pub type Vm = core.Vm
pub type VmConfig = core.VmConfig
pub type VmState = core.VmState
pub type VmError = core.VmError
pub type ErrorKind = core.ErrorKind
pub type JavaValue = core.JavaValue
pub type ObjectRef = core.ObjectRef
pub type ValueKind = core.ValueKind
pub type NativeContext = core.NativeContext
pub type HeapObject = core.HeapObject
pub type HeapKind = core.HeapKind
pub type RuntimeClass = core.RuntimeClass
pub type JavaClass = core.JavaClass
pub type FieldInfo = core.FieldInfo
pub type MethodInfo = core.MethodInfo
pub type MethodDesc = core.MethodDesc
pub type MethodTarget = core.MethodTarget
pub type ClassLoader = core.ClassLoader
pub type LoaderEntry = core.LoaderEntry
pub type LoaderEntryKind = core.LoaderEntryKind
pub type ThreadState = core.ThreadState
pub type FrameSnapshot = core.FrameSnapshot
pub type Frame = core.Frame
pub type CallSite = core.CallSite
pub type CallSiteKind = core.CallSiteKind
pub type Monitor = core.Monitor
pub type JavaMap = core.JavaMap
pub type MapEntry = core.MapEntry
pub type IterState = core.IterState
pub type IterKind = core.IterKind
pub type LambdaData = core.LambdaData
pub type Constant = core.Constant
pub type CpKind = core.CpKind
pub type ResolvedCpEntry = core.ResolvedCpEntry
pub type CpResolvedKind = core.CpResolvedKind
pub type BootstrapMethod = core.BootstrapMethod
pub type ExceptionHandler = core.ExceptionHandler
pub type LayoutEntry = core.LayoutEntry
pub type LineEntry = core.LineEntry
pub type InitState = core.InitState
pub type StackMapFrame = core.StackMapFrame
pub type VTypeInfo = core.VTypeInfo
pub type ObjectMethodsData = core.ObjectMethodsData
pub type FieldTarget = core.FieldTarget
pub type RecordComponent = core.RecordComponent
pub type InlineCache = core.InlineCache
pub type JarFile = core.JarFile
pub type JarEntry = core.JarEntry

pub type JdkClass = core.JdkClass
pub type JdkMethod = core.JdkMethod
pub type JdkField = core.JdkField

pub fn jdk_iface(name string, ifaces []string) JdkClass { return core.jdk_iface(name, ifaces) }

pub fn jdk_class(name string, super_c string) JdkClass { return core.jdk_class(name, super_c) }

pub fn jdk_method(name string, desc string, f NativeFn) JdkMethod {
	return core.jdk_method(name, desc, f)
}

pub fn jdk_field(name string, desc string) JdkField { return core.jdk_field(name, desc) }

pub fn jdk_static_field(name string, desc string) JdkField {
	return core.jdk_static_field(name, desc)
}

pub type NativeFn = fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue

pub type InitHook = fn (mut vm Vm, mut rc &RuntimeClass) !

// Value constructors and helpers (values.v free fns cannot be type-aliased).
pub fn int_value(v int) JavaValue { return core.int_value(v) }

pub fn int_value_i64(v i64) JavaValue { return core.int_value_i64(v) }

pub fn long_value(v i64) JavaValue { return core.long_value(v) }

pub fn double_value(v f64) JavaValue { return core.double_value(v) }

pub fn float_value(v f32) JavaValue { return core.float_value(v) }

pub fn short_value(v i16) JavaValue { return core.short_value(v) }

pub fn byte_value(v i8) JavaValue { return core.byte_value(v) }

pub fn bool_value(v bool) JavaValue { return core.bool_value(v) }

pub fn char_value(v u16) JavaValue { return core.char_value(v) }

pub fn void_value() JavaValue { return core.void_value() }

pub fn reference_value(r ObjectRef) JavaValue { return core.reference_value(r) }

pub fn null_value() JavaValue { return core.null_value() }

pub fn is_null(v JavaValue) bool { return core.is_null(v) }

pub fn jint(v i64) i64 { return core.jint(v) }

pub fn jbyte(v i64) i64 { return core.jbyte(v) }

pub fn jshort(v i64) i64 { return core.jshort(v) }

pub fn jchar(v i64) i64 { return core.jchar(v) }

pub fn new_error(kind ErrorKind, message string) VmError { return core.new_error(kind, message) }

pub fn field_descriptor_kind(desc string) !ValueKind { return core.field_descriptor_kind(desc) }

pub fn string_to_units(s string) []u16 { return core.string_to_units(s) }

pub fn units_to_string(units []u16) string { return core.units_to_string(units) }

pub fn units_key(units []u16) string { return core.units_key(units) }

pub fn simple_name(class_name string) string { return core.simple_name(class_name) }

pub fn class_dotted(name string) string { return core.class_dotted(name) }

pub fn java_float_str(v f32) string { return core.java_float_str(v) }

pub fn java_double_str(v f64) string { return core.java_double_str(v) }

pub fn java_format(fmt string, args []JavaValue, conv fn (mut vm Vm, mut ts &ThreadState, v JavaValue) !string, mut vm Vm, mut ts &ThreadState) !string {
	return core.java_format(fmt, args, conv, mut vm, mut ts)
}

pub fn float_to_java_int(x f64) i64 { return core.float_to_java_int(x) }

pub fn float_to_java_long(x f64) i64 { return core.float_to_java_long(x) }

pub fn array_element_descriptor(desc string) !string { return core.array_element_descriptor(desc) }

pub fn descriptor_internal_name(desc string) string { return core.descriptor_internal_name(desc) }
