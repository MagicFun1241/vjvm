module core

import strconv
import math

// Java-compatible number formatting: Double.toString/Float.toString use the
// shortest round-trip digits from strconv with Java's notation-switch rules
// (< 1e7 and >= 1e-3 print in decimal), plus the printf formatter for
// String.format/PrintStream.printf.

pub fn java_double_str(x f64) string {
	if math.is_nan(x) {
		return 'NaN'
	}
	if math.is_inf(x, 1) {
		return 'Infinity'
	}
	if math.is_inf(x, -1) {
		return '-Infinity'
	}
	if x == 0.0 {
		return if math.f64_bits(x) != 0 { '-0.0' } else { '0.0' }
	}
	mag := math.abs(x)
	if mag >= 1e-3 && mag < 1e7 {
		s := strconv.f64_to_str_l(x)
		return ensure_java_decimal(s)
	}
	s := strconv.f64_to_str(x, 17)
	return java_sci(s)
}

// java_float_str formats per Float.toString semantics.
pub fn java_float_str(x f32) string {
	if math.is_nan(x) {
		return 'NaN'
	}
	if x == f32(math.inf(1)) {
		return 'Infinity'
	}
	if x == -f32(math.inf(1)) {
		return '-Infinity'
	}
	if x == 0.0 {
		return if math.f32_bits(x) != 0 { '-0.0' } else { '0.0' }
	}
	mag := math.abs(x)
	if mag >= 1e-3 && mag < 1e7 {
		return ensure_java_decimal(strconv.f32_to_str_l(x))
	}
	return java_sci(strconv.f32_to_str(x, 9))
}

// ensure_java_decimal guarantees at least one fractional digit: Java prints
// 1.0, not 1.
fn ensure_java_decimal(s string) string {
	if s.contains('.') || s.contains('e') || s.contains('E') {
		return s
	}
	return '${s}.0'
}

// java_sci reformats scientific notation to Java style: 1.0E10, mantissa
// always with a fractional digit, no plus sign in the exponent.
fn java_sci(s string) string {
	mut e_idx := -1
	for i, c in s {
		if c == `e` || c == `E` {
			e_idx = i
			break
		}
	}
	if e_idx < 0 {
		return ensure_java_decimal(s)
	}
	mut mant := s[..e_idx]
	mut exp := s[e_idx + 1..]
	if !mant.contains('.') {
		mant = '${mant}.0'
	}
	mut eneg := false
	if exp.starts_with('+') {
		exp = exp[1..]
	} else if exp.starts_with('-') {
		eneg = true
		exp = exp[1..]
	}
	exp = exp.trim_left('0')
	if exp.len == 0 {
		exp = '0'
	}
	return '${mant}E${if eneg { '-' } else { '' }}${exp}'
}

// --------------------------------------------------------------------------
// printf formatter (String.format / PrintStream.printf)
// --------------------------------------------------------------------------

pub fn java_format(fmt string, args0 []JavaValue, conv fn (mut vm Vm, mut ts &ThreadState, v JavaValue) !string, mut vm Vm, mut ts &ThreadState) !string {
	mut args := args0.clone()
	mut out := []u16{}
	fb := fmt.bytes()
	mut ai := 0
	mut i := 0
	for i < fb.len {
		b := fb[i]
		if b != `%` {
			out << u16(b)
			i++
			continue
		}
		i++
		if i >= fb.len {
			out << u16(`%`)
			break
		}
		if fb[i] == `%` {
			out << u16(`%`)
			i++
			continue
		}
		if fb[i] == `n` {
			out << u16(`\n`)
			i++
			continue
		}
		// flags
		mut left := false
		mut zero := false
		mut plus := false
		mut alt := false
		for i < fb.len {
			c := fb[i]
			if c == `-` {
				left = true
			} else if c == `0` {
				zero = true
			} else if c == `+` {
				plus = true
			} else if c == `#` {
				alt = true
			} else {
				break
			}
			i++
		}
		// width
		mut width := 0
		for i < fb.len && fb[i] >= `0` && fb[i] <= `9` {
			width = width * 10 + int(fb[i] - `0`)
			i++
		}
		// precision
		mut prec := -1
		if i < fb.len && fb[i] == `.` {
			i++
			prec = 0
			for i < fb.len && fb[i] >= `0` && fb[i] <= `9` {
				prec = prec * 10 + int(fb[i] - `0`)
				i++
			}
		}
		if i >= fb.len {
			break
		}
		conv_c := fb[i]
		i++
		// printf/format arguments arrive boxed for wrapper conversions
		if ai < args.len && args[ai].kind == .reference && conv_c !in [`s`, `S`, `b`, `n`] {
			if !is_null(args[ai]) {
				args[ai] = vm.unbox(args[ai].ref) or { args[ai] }
			}
		}
		if conv_c == `s` || conv_c == `S` {
			if ai >= args.len {
				return VmError{ kind: .runtime, message: 'format: missing argument', offset: -1 }
			}
			a := args[ai]
			ai++
			mut s := if conv_c == `S` {
				conv(mut vm, mut ts, a)!.to_upper()
			} else {
				conv(mut vm, mut ts, a)!
			}
			out << string_to_units(pad_string(s, width, left))
		} else if conv_c == `d` {
			if ai >= args.len {
				return VmError{ kind: .runtime, message: 'format: missing argument', offset: -1 }
			}
			a := args[ai]
			ai++
			mut s := a.i.str()
			if plus && a.i >= 0 {
				s = '+${s}'
			}
			out << string_to_units(pad_num(s, width, left, zero))
		} else if conv_c == `f` {
			if ai >= args.len {
				return VmError{ kind: .runtime, message: 'format: missing argument', offset: -1 }
			}
			a := args[ai]
			ai++
			p := if prec >= 0 { prec } else { 6 }
			mut s := format_fixed(a.f, p, plus)
			out << string_to_units(pad_num(s, width, left, zero))
		} else if conv_c == `e` || conv_c == `E` {
			if ai >= args.len {
				return VmError{ kind: .runtime, message: 'format: missing argument', offset: -1 }
			}
			a := args[ai]
			ai++
			p := if prec >= 0 { prec } else { 6 }
			mut s := format_sci(a.f, p, conv_c == `E`, plus)
			out << string_to_units(pad_num(s, width, left, false))
		} else if conv_c == `x` || conv_c == `X` {
			if ai >= args.len {
				return VmError{ kind: .runtime, message: 'format: missing argument', offset: -1 }
			}
			a := args[ai]
			ai++
			mut s := hex_u64(u64(a.i), false)
			if conv_c == `X` {
				s = s.to_upper()
			}
			if alt {
				s = '0x${s}'
			}
			out << string_to_units(pad_num(s, width, left, zero))
		} else if conv_c == `o` {
			if ai >= args.len {
				return VmError{ kind: .runtime, message: 'format: missing argument', offset: -1 }
			}
			a := args[ai]
			ai++
			mut s := oct_u64(u64(a.i))
			out << string_to_units(pad_num(s, width, left, zero))
		} else if conv_c == `c` {
			if ai >= args.len {
				return VmError{ kind: .runtime, message: 'format: missing argument', offset: -1 }
			}
			a := args[ai]
			ai++
			out << u16(a.i)
		} else if conv_c == `b` {
			if ai >= args.len {
				return VmError{ kind: .runtime, message: 'format: missing argument', offset: -1 }
			}
			a := args[ai]
			ai++
			s := if a.kind == .boolean || a.kind == .int {
				if a.i != 0 { 'true' } else { 'false' }
			} else {
				'true'
			}
			out << string_to_units(pad_string(s, width, left))
		} else {
			return VmError{ kind: .runtime, message: 'format: unsupported conversion %${conv_c.ascii_str()}', offset: -1 }
		}
	}
	return units_to_string(out)
}

// pad_string pads to width, left-aligning when requested.
pub fn pad_string(s string, width int, left bool) string {
	if width <= s.len {
		return s
	}
	pad := ' '.repeat(width - s.len)
	return if left { '${s}${pad}' } else { '${pad}${s}' }
}

fn pad_num(s string, width int, left bool, zero bool) string {
	if width <= s.len {
		return s
	}
	n := width - s.len
	if zero && !left && s != '' && (s[0] == `-` || s[0] == `+`) {
		return '${s[0..1]}${'0'.repeat(n)}${s[1..]}'
	}
	pad := if zero { '0'.repeat(n) } else { ' '.repeat(n) }
	return if left { '${s}${pad}' } else { '${pad}${s}' }
}

fn format_fixed(x f64, prec int, plus bool) string {
	if math.is_nan(x) {
		return 'NaN'
	}
	if math.is_inf(x, 1) {
		return 'Infinity'
	}
	if math.is_inf(x, -1) {
		return '-Infinity'
	}
	mut s := strconv.f64_to_str_lnd1(x, prec)
	if s.len == 0 {
		s = '0'
	}
	// f64_to_str_lnd1 rounds to prec decimals; make sure the dot exists
	if prec > 0 && !s.contains('.') {
		s = '${s}.${'0'.repeat(prec)}'
	}
	if plus && x >= 0 && !s.starts_with('-') {
		s = '+${s}'
	}
	return s
}

fn format_sci(x f64, prec int, upper bool, plus bool) string {
	if math.is_nan(x) {
		return 'NaN'
	}
	if math.is_inf(x, 1) {
		return 'Infinity'
	}
	if math.is_inf(x, -1) {
		return '-Infinity'
	}
	s := strconv.f64_to_str(x, prec + 1)
	mut r := java_sci(s)
	// adjust mantissa precision
	if r.contains('.') {
		dot := r.index('.') or { 0 }
		e := r.index('E') or { r.len }
		mut mant := r[..dot] + '.' + r[dot + 1..e]
		digits := e - dot - 1
		if digits > prec {
			mant = r[..dot] + r[dot..dot + 1 + prec]
		} else if digits < prec {
			mant = '${r[..e]}${'0'.repeat(prec - digits)}'
		}
		r = '${mant}${r[e..]}'
	}
	if upper {
		r = r.replace('e', 'E')
	}
	if plus && x >= 0 && !r.starts_with('-') {
		r = '+${r}'
	}
	return r
}

fn hex_u64(v u64, _lower bool) string {
	if v == 0 {
		return '0'
	}
	digits := '0123456789abcdef'
	mut out := []u8{}
	mut x := v
	for x > 0 {
		out << digits[x & 0xF]
		x >>= 4
	}
	out.reverse()
	return out.bytestr()
}

fn oct_u64(v u64) string {
	if v == 0 {
		return '0'
	}
	mut out := []u8{}
	mut x := v
	for x > 0 {
		out << u8(`0` + (x & 7))
		x >>= 3
	}
	out.reverse()
	return out.bytestr()
}
