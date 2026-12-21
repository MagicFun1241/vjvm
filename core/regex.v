module core

// Backtracking regex engine over UTF-16 code units, compiled to a small
// instruction program (Thompson-style Split/Jmp backtracking VM). Supports
// the common Java subset: literals, '.', char classes with ranges/negation,
// \d \D \w \W \s \S \b \B \A \z, \Q..\E quoting, \xHH, capturing groups and
// (?:...) non-capturing, alternation, greedy + lazy quantifiers (* + ?
// {n} {n,} {n,m}), anchors ^ $, and the CASE_INSENSITIVE, MULTILINE, DOTALL
// flags. Progress guards prevent empty-body loops; a step cap aborts
// pathological backtracking. Deferred: lookarounds, backreferences,
// possessive semantics, Unicode classes, named groups.

pub const re_case_insensitive = 0x02
pub const re_multiline = 0x08
pub const re_dotall = 0x20

pub struct ReRange {
pub:
	lo u16
	hi u16
}

pub enum ReKind {
	lit
	any
	class
	group
	alt
	concat
	repeat
	bol
	eol
	bos_a
	eos_z
	word_b
	non_word_b
}

pub struct ReNode {
pub mut:
	kind          ReKind
	ch            u16
	class_builtin []ReRange
	class_neg     bool
	children      []ReNode
	min           int
	max           int // -1 = unbounded
	lazy          bool
	gidx          int // capturing group index; -1 = non-capturing group
}

pub enum ReOp {
	char_v
	any
	class_v
	save
	jmp
	split
	match_v
	wb
	nwb
	bol
	eol
	bos_a
	eos_z
	progress
}

pub struct ReInst {
pub mut:
	op   ReOp
	ch   u16
	cls  int
	x    int
	y    int
	slot int
}

pub struct ReClass {
pub mut:
	ranges  []ReRange
	negated bool
}

pub struct Regex {
pub mut:
	pattern string
	flags   int
	prog    []ReInst
	classes []ReClass
	ngroups int
	ntemps  int // temp slots appended after 2*(ngroups+1) capture slots
}

pub struct ReMatch {
pub:
	start int
	end   int
	caps  []int // 2*(ngroups+1)+ntemps slots, -1 = unset
}

fn re_digit_ranges() []ReRange {
	return [ReRange{ lo: u16(`0`), hi: u16(`9`) }]!
}

fn re_word_ranges() []ReRange {
	return [
		ReRange{ lo: u16(`0`), hi: u16(`9`) },
		ReRange{ lo: u16(`A`), hi: u16(`Z`) },
		ReRange{ lo: u16(`_`), hi: u16(`_`) },
		ReRange{ lo: u16(`a`), hi: u16(`z`) },
	]!
}

fn re_space_ranges() []ReRange {
	return [
		ReRange{ lo: 0x09, hi: 0x0D },
		ReRange{ lo: 0x20, hi: 0x20 },
	]!
}

fn re_fold(c u16) u16 {
	if c >= u16(`A`) && c <= u16(`Z`) {
		return c + 32
	}
	return c
}

fn re_hex(c u16) u16 {
	if c >= u16(`0`) && c <= u16(`9`) {
		return c - u16(`0`)
	}
	if c >= u16(`a`) && c <= u16(`f`) {
		return c - u16(`a`) + 10
	}
	if c >= u16(`A`) && c <= u16(`F`) {
		return c - u16(`A`) + 10
	}
	return 0
}

// --------------------------------------------------------------------------
// Parser
// --------------------------------------------------------------------------

struct ReParser {
mut:
	src     []u16
	pos     int
	flags   int
	ngroups int
}

fn (mut p ReParser) peek() u16 {
	if p.pos < p.src.len {
		return p.src[p.pos]
	}
	return 0
}

fn (mut p ReParser) peek_at(off int) u16 {
	if p.pos + off < p.src.len {
		return p.src[p.pos + off]
	}
	return 0
}

fn (mut p ReParser) next() u16 {
	c := p.peek()
	p.pos++
	return c
}

// parse_alt: concat ('|' concat)*
fn (mut p ReParser) parse_alt() !ReNode {
	first := p.parse_concat()!
	mut alts := []ReNode{cap: 4}
	alts << first
	for p.peek() == `|` {
		p.next()
		alts << p.parse_concat()!
	}
	if alts.len == 1 {
		return alts[0]
	}
	return ReNode{ kind: .alt, children: alts }
}

// parse_concat: sequence of repeat terms until '|', ')' or end
fn (mut p ReParser) parse_concat() !ReNode {
	mut seq := []ReNode{}
	for p.pos < p.src.len {
		c := p.peek()
		if c == `|` || c == `)` {
			break
		}
		seq << p.parse_repeat()!
	}
	if seq.len == 1 {
		return seq[0]
	}
	return ReNode{ kind: .concat, children: seq }
}

// parse_repeat: atom with an optional quantifier (+ optional lazy '?')
fn (mut p ReParser) parse_repeat() !ReNode {
	mut n := p.parse_atom()!
	mut min := 1
	mut max := 1
	mut quantified := false
	for {
		c := p.peek()
		if c == `*` {
			p.next()
			min = 0
			max = -1
			quantified = true
		} else if c == `+` {
			p.next()
			min = 1
			max = -1
			quantified = true
		} else if c == `?` && !quantified {
			p.next()
			min = 0
			max = 1
			quantified = true
		} else if c == `{` && p.quantifier_ahead() {
			mn, mx := p.parse_braces()
			min = mn
			max = mx
			quantified = true
		} else {
			break
		}
	}
	if !quantified {
		return n
	}
	if n.kind in [.bol, .eol, .bos_a, .eos_z, .word_b, .non_word_b] {
		return error('re: dangling quantifier on zero-width atom')
	}
	if p.peek() == `?` {
		p.next()
		n.lazy = true
	} else if p.peek() == `+` {
		p.next() // possessive: treat as greedy
	}
	return ReNode{ kind: .repeat, children: [n]!, min: min, max: max, lazy: n.lazy }
}

// quantifier_ahead reports whether the '{' at the cursor starts a real
// quantifier (Java treats a non-quantifier '{' as a literal).
fn (mut p ReParser) quantifier_ahead() bool {
	mut j := p.pos + 1
	if j >= p.src.len {
		return false
	}
	mut seen_digit := false
	for j < p.src.len && p.src[j] >= u16(`0`) && p.src[j] <= u16(`9`) {
		seen_digit = true
		j++
	}
	if !seen_digit {
		return false
	}
	if j < p.src.len && p.src[j] == `,` {
		j++
		for j < p.src.len && p.src[j] >= u16(`0`) && p.src[j] <= u16(`9`) {
			j++
		}
	}
	return j < p.src.len && p.src[j] == `}`
}

fn (mut p ReParser) parse_braces() (int, int) {
	p.next() // '{'
	mut min := 0
	for p.peek() >= u16(`0`) && p.peek() <= u16(`9`) {
		min = min * 10 + int(p.next() - u16(`0`))
	}
	mut max := min
	if p.peek() == `,` {
		p.next()
		if p.peek() == `}` {
			max = -1
		} else {
			max = 0
			for p.peek() >= u16(`0`) && p.peek() <= u16(`9`) {
				max = max * 10 + int(p.next() - u16(`0`))
			}
		}
	}
	p.next() // '}'
	return min, max
}

// parse_atom: one element (group, class, escape, anchor, literal)
fn (mut p ReParser) parse_atom() !ReNode {
	c := p.next()
	match c {
		`(` {
			mut capture := true
			if p.peek() == `?` {
				nc := p.peek_at(1)
				if nc == `:` {
					p.next()
					p.next()
					capture = false
				} else if nc in [`i`, `m`, `s`, `x`, `d`, `u`, `-`] {
					// inline flags (?imsx) — applied to the whole pattern
					p.next()
					mut scoped := false
					for p.pos < p.src.len && p.peek() != `)` {
						fc := p.next()
						if fc == `:` {
							scoped = true
							break
						}
						match fc {
							`i` { p.flags |= re_case_insensitive }
							`m` { p.flags |= re_multiline }
							`s` { p.flags |= re_dotall }
							`x` { return error('re: extended flag unsupported') }
							else { return error('re: bad inline flag') }
						}
					}
					if scoped {
						return error('re: scoped inline flags unsupported')
					}
					if p.peek() != `)` {
						return error('re: unterminated inline flags')
					}
					p.next()
					return ReNode{ kind: .concat } // zero-width, nothing emitted
				} else {
					return error('re: unsupported group form')
				}
			}
			inner := p.parse_alt()!
			if p.peek() != `)` {
				return error('re: unterminated group')
			}
			p.next()
			if !capture {
				return inner
			}
			g := p.ngroups + 1
			p.ngroups++
			return ReNode{ kind: .group, gidx: g, children: [inner]! }
		}
		`[` {
			return p.parse_class()
		}
		`.` {
			return ReNode{ kind: .any }
		}
		`^` {
			return ReNode{ kind: .bol }
		}
		`$` {
			return ReNode{ kind: .eol }
		}
		`\\` {
			return p.parse_escape(false)
		}
		`*`, `+`, `?` {
			return error('re: dangling quantifier')
		}
		`)` {
			return error('re: unmatched )')
		}
		else {
			return ReNode{ kind: .lit, ch: c }
		}
	}
}

// parse_escape handles \x; in_class=true restricts to class-valid escapes.
fn (mut p ReParser) parse_escape(in_class bool) !ReNode {
	if p.pos >= p.src.len {
		return error('re: trailing backslash')
	}
	e := p.next()
	match e {
		`d` { return ReNode{ kind: .class, class_builtin: re_digit_ranges() } }
		`D` { return ReNode{ kind: .class, class_builtin: re_digit_ranges(), class_neg: true } }
		`w` { return ReNode{ kind: .class, class_builtin: re_word_ranges() } }
		`W` { return ReNode{ kind: .class, class_builtin: re_word_ranges(), class_neg: true } }
		`s` { return ReNode{ kind: .class, class_builtin: re_space_ranges() } }
		`S` { return ReNode{ kind: .class, class_builtin: re_space_ranges(), class_neg: true } }
		`b` {
			if !in_class {
				return ReNode{ kind: .word_b }
			}
			return ReNode{ kind: .lit, ch: 0x08 } // backspace inside a class
		}
		`B` {
			if !in_class {
				return ReNode{ kind: .non_word_b }
			}
			return error('re: bad escape \\B in class')
		}
		`A` {
			if !in_class {
				return ReNode{ kind: .bos_a }
			}
			return error('re: bad escape \\A in class')
		}
		`z`, `Z` {
			if !in_class {
				return ReNode{ kind: .eos_z }
			}
			return error('re: bad escape \\z in class')
		}
		`Q` {
			// \Q...\E quote: literal run
			mut seq := []ReNode{}
			for p.pos < p.src.len {
				if p.peek() == `\\` && p.peek_at(1) == `E` {
					p.next()
					p.next()
					break
				}
				seq << ReNode{ kind: .lit, ch: p.next() }
			}
			if seq.len == 1 {
				return seq[0]
			}
			return ReNode{ kind: .concat, children: seq }
		}
		`t` { return ReNode{ kind: .lit, ch: 0x09 } }
		`n` { return ReNode{ kind: .lit, ch: 0x0A } }
		`r` { return ReNode{ kind: .lit, ch: 0x0D } }
		`f` { return ReNode{ kind: .lit, ch: 0x0C } }
		`0` { return ReNode{ kind: .lit, ch: 0x00 } }
		`x` {
			if p.peek() == `{` {
				p.next()
				mut v := u16(0)
				for p.peek() != `}` && p.pos < p.src.len {
					v = v * 16 + re_hex(p.next())
				}
				p.next()
				return ReNode{ kind: .lit, ch: v }
			}
			mut v := u16(0)
			for k := 0; k < 2 && p.pos < p.src.len; k++ {
				v = v * 16 + re_hex(p.next())
			}
			return ReNode{ kind: .lit, ch: v }
		}
		else {
			return ReNode{ kind: .lit, ch: e }
		}
	}
}

// parse_class: [...] with ranges, negation and builtin escapes
fn (mut p ReParser) parse_class() !ReNode {
	mut ranges := []ReRange{}
	mut negated := false
	if p.peek() == `^` {
		p.next()
		negated = true
	}
	for {
		if p.pos >= p.src.len {
			return error('re: unterminated class')
		}
		if p.peek() == `]` {
			p.next()
			break
		}
		mut lo := u16(0)
		if p.peek() == `\\` {
			p.next()
			n := p.parse_escape(true)!
			if n.kind != .lit {
				// builtin class spliced into this class
				ranges << n.class_builtin
				continue
			}
			lo = n.ch
		} else {
			lo = p.next()
		}
		if p.peek() == `-` && p.peek_at(1) != `]` && p.peek_at(1) != 0 {
			p.next()
			if p.peek() == `\\` {
				p.next()
				n := p.parse_escape(true)!
				if n.kind != .lit {
					return error('re: bad range end')
				}
				ranges << ReRange{ lo: lo, hi: n.ch }
			} else {
				ranges << ReRange{ lo: lo, hi: p.next() }
			}
		} else {
			ranges << ReRange{ lo: lo, hi: lo }
		}
	}
	if ranges.len == 0 {
		return error('re: empty class')
	}
	return ReNode{ kind: .class, class_builtin: ranges, class_neg: negated }
}

// --------------------------------------------------------------------------
// Program compiler
// --------------------------------------------------------------------------

struct ReProg {
mut:
	insts     []ReInst
	classes   []ReClass
	ntemps    int
	slot_base int // first temp slot index (after 2*(ngroups+1) capture slots)
}

fn (mut pr ReProg) emit(i ReInst) int {
	pr.insts << i
	return pr.insts.len - 1
}

fn (mut pr ReProg) here() int {
	return pr.insts.len
}

fn (mut pr ReProg) add_class(ranges []ReRange, negated bool) int {
	pr.classes << ReClass{ ranges: ranges, negated: negated }
	return pr.classes.len - 1
}

fn (mut pr ReProg) emit_node(n ReNode) {
	match n.kind {
		.lit { pr.emit(ReInst{ op: .char_v, ch: n.ch }) }
		.any { pr.emit(ReInst{ op: .any }) }
		.class {
			cls := pr.add_class(n.class_builtin, n.class_neg)
			pr.emit(ReInst{ op: .class_v, cls: cls })
		}
		.word_b { pr.emit(ReInst{ op: .wb }) }
		.non_word_b { pr.emit(ReInst{ op: .nwb }) }
		.bol { pr.emit(ReInst{ op: .bol }) }
		.eol { pr.emit(ReInst{ op: .eol }) }
		.bos_a { pr.emit(ReInst{ op: .bos_a }) }
		.eos_z { pr.emit(ReInst{ op: .eos_z }) }
		.concat {
			for c in n.children {
				pr.emit_node(c)
			}
		}
		.alt {
			mut jmps := []int{}
			for k, c in n.children {
				if k < n.children.len - 1 {
					s := pr.emit(ReInst{ op: .split })
					a := pr.here()
					pr.emit_node(c)
					jmps << pr.emit(ReInst{ op: .jmp })
					b := pr.here()
					pr.insts[s].x = a
					pr.insts[s].y = b
				} else {
					pr.emit_node(c)
				}
			}
			end := pr.here()
			for j in jmps {
				pr.insts[j].x = end
			}
		}
		.group {
			if n.gidx >= 0 {
				pr.emit(ReInst{ op: .save, slot: 2 * n.gidx })
				pr.emit_node(n.children[0])
				pr.emit(ReInst{ op: .save, slot: 2 * n.gidx + 1 })
			} else {
				pr.emit_node(n.children[0])
			}
		}
		.repeat {
			pr.emit_repeat(n)
		}
	}
}

// emit_repeat: min mandatory copies + star loop (unbounded) or a chain of
// nested optionals (bounded). A Save/Progress pair around star bodies kills
// empty-iteration loops.
fn (mut pr ReProg) emit_repeat(n ReNode) {
	for _ in 0 .. n.min {
		pr.emit_node(n.children[0])
	}
	if n.max == 0 {
		return
	}
	if n.max == -1 {
		t := pr.slot_base + pr.ntemps
		pr.ntemps++
		l1 := pr.here()
		pr.emit(ReInst{ op: .save, slot: t })
		s := pr.emit(ReInst{ op: .split })
		l2 := pr.here()
		pr.emit_node(n.children[0])
		pr.emit(ReInst{ op: .progress, slot: t })
		pr.emit(ReInst{ op: .jmp, x: l1 })
		l3 := pr.here()
		if n.lazy {
			pr.insts[s].x = l3
			pr.insts[s].y = l2
		} else {
			pr.insts[s].x = l2
			pr.insts[s].y = l3
		}
		return
	}
	// bounded: (max-min) chained optionals
	mut splits := []int{}
	for _ in 0 .. n.max - n.min {
		splits << pr.here()
		pr.emit(ReInst{ op: .split })
		pr.emit_node(n.children[0])
	}
	end := pr.here()
	for s in splits {
		if n.lazy {
			pr.insts[s].x = end
			pr.insts[s].y = s + 1
		} else {
			pr.insts[s].x = s + 1
			pr.insts[s].y = end
		}
	}
}

// regex_compile parses and compiles the full program.
pub fn regex_compile(pattern string, flags int) !&Regex {
	mut p := ReParser{ src: string_to_units(pattern), flags: flags }
	root := p.parse_alt()!
	if p.pos < p.src.len {
		return error('re: unexpected trailing input')
	}
	eff_flags := flags | p.flags // inline (?ims) fold into the runtime flags
	mut pr := ReProg{ slot_base: 2 * (p.ngroups + 1) }
	pr.emit(ReInst{ op: .save, slot: 0 })
	pr.emit_node(root)
	pr.emit(ReInst{ op: .save, slot: 1 })
	pr.emit(ReInst{ op: .match_v })
	mut rx := Regex{
		pattern: pattern
		flags:   eff_flags
		prog:    pr.insts
		classes: pr.classes
		ngroups: p.ngroups
		ntemps:  pr.ntemps
	}
	return &rx
}

// --------------------------------------------------------------------------
// VM
// --------------------------------------------------------------------------

struct ReThread {
	pc   int
	pos  int
	caps []int
}

fn re_in_class(ranges []ReRange, negated bool, c u16, ci bool) bool {
	mut hit := false
	for rg in ranges {
		if c >= rg.lo && c <= rg.hi {
			hit = true
			break
		}
		if ci {
			f := re_fold(c)
			if f >= rg.lo && f <= rg.hi {
				hit = true
				break
			}
			if f >= u16(`a`) && f <= u16(`z`) && (f - 32) >= rg.lo && (f - 32) <= rg.hi {
				hit = true
				break
			}
		}
	}
	return if negated { !hit } else { hit }
}

fn re_is_word(c u16) bool {
	return (c >= u16(`0`) && c <= u16(`9`)) || (c >= u16(`A`) && c <= u16(`Z`)) || c == u16(`_`)
		|| (c >= u16(`a`) && c <= u16(`z`))
}

fn re_char_eq(a u16, b u16, flags int) bool {
	if a == b {
		return true
	}
	if flags & re_case_insensitive != 0 {
		return re_fold(a) == re_fold(b)
	}
	return false
}

// regex_match_at attempts an anchored match at `start`.
pub fn regex_match_at(r &Regex, units []u16, start int) ?ReMatch {
	nslots := 2 * (r.ngroups + 1) + r.ntemps
	mut caps := []int{len: nslots, init: -1}
	caps[0] = start
	mut stack := []ReThread{}
	mut pc := 0
	mut pos := start
	mut steps := 0
	for {
		steps++
		if steps > 1_000_000 {
			return none
		}
		mut ok := true
		inst := r.prog[pc]
		match inst.op {
			.char_v {
				if pos < units.len && re_char_eq(units[pos], inst.ch, r.flags) {
					pc++
					pos++
				} else {
					ok = false
				}
			}
			.any {
				if pos < units.len
					&& (r.flags & re_dotall != 0 || (units[pos] != 0x0A && units[pos] != 0x0D)) {
					pc++
					pos++
				} else {
					ok = false
				}
			}
			.class_v {
				if pos < units.len && re_in_class(r.classes[inst.cls].ranges, r.classes[inst.cls].negated, units[pos], r.flags & re_case_insensitive != 0) {
					pc++
					pos++
				} else {
					ok = false
				}
			}
			.save {
				caps[inst.slot] = pos
				pc++
			}
			.jmp { pc = inst.x }
			.split {
				stack << ReThread{ pc: inst.y, pos: pos, caps: caps.clone() }
				pc = inst.x
			}
			.match_v { return ReMatch{ start: caps[0], end: pos, caps: caps } }
			.wb {
				before := pos > 0 && re_is_word(units[pos - 1])
				after := pos < units.len && re_is_word(units[pos])
				if before != after {
					pc++
				} else {
					ok = false
				}
			}
			.nwb {
				before := pos > 0 && re_is_word(units[pos - 1])
				after := pos < units.len && re_is_word(units[pos])
				if before == after {
					pc++
				} else {
					ok = false
				}
			}
			.bol {
				if pos == 0 || (r.flags & re_multiline != 0 && pos > 0
					&& (units[pos - 1] == 0x0A || units[pos - 1] == 0x0D)) {
					pc++
				} else {
					ok = false
				}
			}
			.eol {
				if pos == units.len || (r.flags & re_multiline != 0
					&& (units[pos] == 0x0A || units[pos] == 0x0D)) {
					pc++
				} else {
					ok = false
				}
			}
			.bos_a {
				if pos == 0 {
					pc++
				} else {
					ok = false
				}
			}
			.eos_z {
				if pos == units.len {
					pc++
				} else {
					ok = false
				}
			}
			.progress {
				if caps[inst.slot] == pos {
					ok = false
				} else {
					pc++
				}
			}
		}
		if !ok {
			if stack.len == 0 {
				return none
			}
			t := stack.pop()
			pc = t.pc
			pos = t.pos
			caps = t.caps
		}
	}
}

// regex_find scans for the leftmost match starting at or after `from`.
pub fn regex_find(r &Regex, units []u16, from int) ?ReMatch {
	mut start := from
	for start <= units.len {
		if m := regex_match_at(r, units, start) {
			return m
		}
		start++
	}
	return none
}

// re_group_text extracts capture i ('' for unset).
pub fn re_group_text(m &ReMatch, units []u16, i int) string {
	s := m.caps[2 * i]
	e := m.caps[2 * i + 1]
	if s < 0 || e < 0 || e <= s {
		return ''
	}
	return units_to_string(units[s..e])
}

// re_replace_all performs Java-style replaceAll/replaceFirst with $n group
// references in the replacement. maxn = 0 means replace all matches.
pub fn re_replace(r &Regex, units []u16, replacement string, maxn int) string {
	repl_units := string_to_units(replacement)
	mut out := []u16{}
	mut pos := 0
	mut done := 0
	for pos <= units.len && (maxn == 0 || done < maxn) {
		m := regex_find(r, units, pos) or { break }
		if m.start > pos {
			out << units[pos..m.start]
		}
		out << re_expand_replacement(repl_units, units, m)
		done++
		pos = m.end
		if m.end == m.start {
			// zero-width match: emit one unit and advance (Java semantics)
			if pos < units.len {
				out << units[pos]
			}
			pos++
		}
	}
	if pos < units.len {
		out << units[pos..]
	}
	return units_to_string(out)
}

// re_expand_replacement processes $n / \$ in a replacement string.
pub fn re_expand_replacement(repl []u16, units []u16, m &ReMatch) []u16 {
	mut out := []u16{}
	mut i := 0
	for i < repl.len {
		c := repl[i]
		if c == u16(`\\`) && i + 1 < repl.len {
			out << repl[i + 1]
			i += 2
			continue
		}
		if c == u16(`$`) && i + 1 < repl.len && repl[i + 1] >= u16(`0`) && repl[i + 1] <= u16(`9`) {
			mut g := 0
			i++
			for i < repl.len && repl[i] >= u16(`0`) && repl[i] <= u16(`9`) {
				g = g * 10 + int(repl[i] - u16(`0`))
				i++
			}
			// walk back while the group does not exist (Java behavior)
			for g > 0 && 2 * g + 1 >= m.caps.len {
				g /= 10
			}
			s := m.caps[2 * g]
			e := m.caps[2 * g + 1]
			if s >= 0 && e > s {
				out << units[s..e]
			}
			continue
		}
		out << c
		i++
	}
	return out
}
