module core

// Minimal well-formedness XML parser for plugin-descriptor shaped documents
// (plugin.xml and friends). Pure V, no dependencies. Namespaces are not
// processed: prefixed names are kept verbatim. DTDs are skipped, not
// interpreted.

pub struct XmlNode {
pub mut:
	name     string
	attrs    map[string]string
	children []&XmlNode
	text     string
}

// find returns the first direct child with the given name.
pub fn (n &XmlNode) find(name string) ?&XmlNode {
	for c in n.children {
		if c.name == name {
			return c
		}
	}
	return none
}

// find_all returns every direct child with the given name, in order.
pub fn (n &XmlNode) find_all(name string) []&XmlNode {
	mut out := []&XmlNode{}
	for c in n.children {
		if c.name == name {
			out << c
		}
	}
	return out
}

// attr returns an attribute value, or none when absent.
pub fn (n &XmlNode) attr(name string) ?string {
	return n.attrs[name] or { return none }
}

// text returns the element's accumulated character data plus all
// descendants' data, whitespace-trimmed.
pub fn (n &XmlNode) text() string {
	mut out := n.text
	for c in n.children {
		out += c.text()
	}
	return out.trim_space()
}

// walk visits the node and all descendants depth-first.
pub fn (n &XmlNode) walk(f fn (&XmlNode)) {
	f(n)
	for c in n.children {
		c.walk(f)
	}
}

// --------------------------------------------------------------------------
// parser
// --------------------------------------------------------------------------

struct XmlParser {
	src string
mut:
	pos int
}

pub fn parse_xml(src string) !&XmlNode {
	mut p := &XmlParser{ src: src }
	p.skip_misc()
	root := p.parse_element()!
	p.skip_misc()
	if p.pos < p.src.len {
		return xml_err(p, 'content after the root element')
	}
	return root
}

fn xml_err(p &XmlParser, msg string) VmError {
	return VmError{ kind: .format, message: 'xml at ${p.pos}: ${msg}', offset: -1 }
}

// skip_misc skips whitespace, processing instructions, comments and DOCTYPEs
// between elements.
fn (mut p XmlParser) skip_misc() {
	for p.pos < p.src.len {
		p.skip_ws()
		if p.pos + 3 < p.src.len && p.src[p.pos..p.pos + 4] == '<!--' {
			end := p.src.index_after('-->', p.pos + 4) or {
				p.pos = p.src.len
				return
			}
			p.pos = end + 3
			continue
		}
		if p.pos + 1 < p.src.len && p.src[p.pos] == `<` && p.src[p.pos + 1] == `?` {
			end := p.src.index_after('?>', p.pos + 2) or {
				p.pos = p.src.len
				return
			}
			p.pos = end + 2
			continue
		}
		if p.pos + 8 < p.src.len && p.src[p.pos..p.pos + 9] == '<!DOCTYPE' {
			end := p.src.index_after('>', p.pos + 9) or {
				p.pos = p.src.len
				return
			}
			p.pos = end + 1
			continue
		}
		break
	}
}

fn (mut p XmlParser) skip_ws() {
	for p.pos < p.src.len && p.src[p.pos] in [` `, `\t`, `\n`, `\r`] {
		p.pos++
	}
}

// parse_element parses `<name attrs>children</name>` or `<name attrs/>`.
fn (mut p XmlParser) parse_element() !&XmlNode {
	p.skip_ws()
	if p.pos >= p.src.len || p.src[p.pos] != `<` {
		return xml_err(p, 'expected element start `<`')
	}
	p.pos++
	mut n := &XmlNode{}
	n.name = p.parse_name() or { return err }
	for {
		p.skip_ws()
		if p.pos >= p.src.len {
			return xml_err(p, 'unexpected EOF in <${n.name}>')
		}
		c := p.src[p.pos]
		if c == `>` {
			p.pos++
			break
		}
		if c == `/` {
			if p.pos + 1 >= p.src.len || p.src[p.pos + 1] != `>` {
				return xml_err(p, 'malformed self-closing tag in <${n.name}>')
			}
			p.pos += 2
			return n
		}
		aname := p.parse_name() or { return err }
		p.skip_ws()
		if p.pos >= p.src.len || p.src[p.pos] != `=` {
			return xml_err(p, 'expected `=` after attribute ${aname}')
		}
		p.pos++
		p.skip_ws()
		aval := p.parse_attr_value() or { return err }
		n.attrs[aname] = aval
	}
	// children
	for {
		p.skip_misc()
		if p.pos >= p.src.len {
			return xml_err(p, 'unclosed element <${n.name}>')
		}
		if p.src[p.pos] != `<` {
			txt := p.parse_text()!
			n.text += txt
			continue
		}
		if p.pos + 1 < p.src.len && p.src[p.pos + 1] == `/` {
			// closing tag
			p.pos += 2
			cname := p.parse_name() or { return err }
			p.skip_ws()
			if p.pos >= p.src.len || p.src[p.pos] != `>` {
				return xml_err(p, 'malformed closing tag </${cname}>')
			}
			p.pos++
			if cname != n.name {
				return xml_err(p, 'mismatched close: <${n.name}> closed by </${cname}>')
			}
			return n
		}
		if p.pos + 3 < p.src.len && p.src[p.pos..p.pos + 4] == '<!--' {
			p.skip_misc()
			continue
		}
		child := p.parse_element()!
		n.children << child
	}
}

fn (mut p XmlParser) parse_name() !string {
	start := p.pos
	for p.pos < p.src.len {
		c := p.src[p.pos]
		if c in [` `, `\t`, `\n`, `\r`, `=`, `>`, `/`, `<`] || (c == `:` && false) {
			break
		}
		p.pos++
	}
	if p.pos == start {
		return xml_err(p, 'expected a name')
	}
	return p.src[start..p.pos]
}

fn (mut p XmlParser) parse_attr_value() !string {
	if p.pos >= p.src.len || (p.src[p.pos] != `"` && p.src[p.pos] != `'`) {
		return xml_err(p, 'attribute value must be quoted')
	}
	quote := p.src[p.pos]
	p.pos++
	mut out := ''
	for p.pos < p.src.len {
		c := p.src[p.pos]
		if c == quote {
			p.pos++
			return out
		}
		if c == `&` {
			out += p.parse_entity() or { return err }
			continue
		}
		if c == `<` {
			return xml_err(p, '`<` inside attribute value')
		}
		out += c.ascii_str()
		p.pos++
	}
	return xml_err(p, 'unterminated attribute value')
}

// parse_text reads character data up to the next `<`, decoding entities.
fn (mut p XmlParser) parse_text() !string {
	mut out := ''
	for p.pos < p.src.len && p.src[p.pos] != `<` {
		c := p.src[p.pos]
		if c == `&` {
			out += p.parse_entity() or { return err }
			continue
		}
		if c == `>` && p.pos > 0 && p.src[p.pos - 1] == `]` {
			// ']]>' is forbidden in character data; accept it anyway (lenient)
		}
		out += c.ascii_str()
		p.pos++
	}
	return out
}

// parse_entity decodes `&name;`, `&#dec;` and `&#xhex;`.
fn (mut p XmlParser) parse_entity() !string {
	if p.pos >= p.src.len || p.src[p.pos] != `&` {
		return xml_err(p, 'expected entity')
	}
	end := p.src.index_after(';', p.pos + 1) or {
		return xml_err(p, 'unterminated entity reference')
	}
	body := p.src[p.pos + 1..end]
	p.pos = end + 1
	if body.len == 0 {
		return xml_err(p, 'empty entity reference')
	}
	if body[0] == `#` {
		mut code := 0
		if body.len > 1 && (body[1] == `x` || body[1] == `X`) {
			hex := body[2..]
			if hex.len == 0 {
				return xml_err(p, 'empty hex character reference')
			}
			for c in hex {
				d := hex_digit(c) or {
					return xml_err(p, 'bad hex character reference &${body};')
				}
				code = code * 16 + d
			}
		} else {
			dec := body[1..]
			if dec.len == 0 {
				return xml_err(p, 'empty numeric character reference')
			}
			for c in dec {
				if c < `0` || c > `9` {
					return xml_err(p, 'bad numeric character reference &${body};')
				}
				code = code * 10 + int(c - `0`)
			}
		}
		if code <= 0 || code > 0x10FFFF {
			return xml_err(p, 'character reference out of range &${body};')
		}
		return units_to_string([u16(code)])
	}
	return match body {
		'amp' { '&' }
		'lt' { '<' }
		'gt' { '>' }
		'quot' { '"' }
		'apos' { '\'' }
		else { return xml_err(p, 'unknown entity &${body};') }
	}
}

fn hex_digit(c u8) ?int {
	if c >= `0` && c <= `9` {
		return int(c - `0`)
	}
	if c >= `a` && c <= `f` {
		return int(c - `a`) + 10
	}
	if c >= `A` && c <= `F` {
		return int(c - `A`) + 10
	}
	return none
}
