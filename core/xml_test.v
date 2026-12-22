module core

// mutable-through-pointer accumulator: V closures cannot capture mutables,
// so the walk test collects names via a heap struct.
@[heap]
struct NameAcc {
	mut:
		names []string
}

const plugin_xml = '<?xml version="1.0" encoding="UTF-8"?>
<!-- plugin descriptor sample -->
<idea-plugin>
	<id>com.example.tool</id>
	<name>Tool &amp; Support</name>
	<vendor email="dev@example.com" url="https://example.com">Example Co</vendor>
	<depends>com.intellij.modules.platform</depends>
	<extensions defaultExtensionNs="com.intellij">
		<toolWindow id="Tool" anchor="bottom" factoryClass="com.example.ToolFactory"/>
		<configuration processor="com.example.Cfg&#32;Proc"/>
	</extensions>
	<actions>
		<action id="Run.All" text="Run &#x41;ll">
			<add-to-group group-id="ToolsMenu" anchor="last"/>
		</action>
	</actions>
</idea-plugin>'

fn test_parse_plugin_descriptor() {
	mut root := parse_xml(plugin_xml) or {
		assert false, 'parse failed: ${err}'
		return
	}
	assert root.name == 'idea-plugin'
	id := root.find('id') or {
		assert false, 'missing <id>'
		return
	}
	assert id.text() == 'com.example.tool'
	name := root.find('name') or {
		assert false, 'missing <name>'
		return
	}
	assert name.text() == 'Tool & Support'
	vendor := root.find('vendor') or {
		assert false, 'missing <vendor>'
		return
	}
	assert vendor.attr('email') or { '' } == 'dev@example.com'
	assert vendor.attr('url') or { '' } == 'https://example.com'
	miss := vendor.attr('missing') or { 'SENTINEL' }
	assert miss == 'SENTINEL'
	assert vendor.text() == 'Example Co'

	exts := root.find('extensions') or {
		assert false, 'missing <extensions>'
		return
	}
	assert exts.attr('defaultExtensionNs') or { '' } == 'com.intellij'
	tws := exts.find_all('toolWindow')
	assert tws.len == 1
	assert tws[0].attr('anchor') or { '' } == 'bottom'
	assert tws[0].children.len == 0
	proc := exts.find('configuration') or {
		assert false, 'missing <configuration>'
		return
	}
	assert proc.attr('processor') or { '' } == 'com.example.Cfg Proc'

	actions := root.find('actions') or {
		assert false, 'missing <actions>'
		return
	}
	action := actions.find('action') or {
		assert false, 'missing <action>'
		return
	}
	assert action.attr('text') or { '' } == 'Run All'
	group := action.find('add-to-group') or {
		assert false, 'missing <add-to-group>'
		return
	}
	assert group.attr('group-id') or { '' } == 'ToolsMenu'
}

fn test_mismatched_close_rejected() {
	mut closed_bad := false
	if _v := parse_xml('<a><b></a></b>') {
		_ = _v
		closed_bad = true
	}
	assert !closed_bad, 'mismatched close must be rejected'
}

fn test_unclosed_rejected() {
	mut unclosed := false
	if _v := parse_xml('<a><b>') {
		_ = _v
		unclosed = true
	}
	assert !unclosed, 'unclosed element must be rejected'
}

fn test_unknown_entity_rejected() {
	mut badent := false
	if _v := parse_xml('<a>&nope;</a>') {
		_ = _v
		badent = true
	}
	assert !badent, 'unknown entity must be rejected'
}

fn test_numeric_references() {
	root := parse_xml('<t>&#65;&#x42;&#x43;</t>') or {
		assert false, 'numeric refs failed: ${err}'
		return
	}
	assert root.text() == 'ABC'
}

fn test_self_closing_and_nested() {
	root := parse_xml('<root a="1"><mid b="2"><leaf c="3"/><leaf c="4"/></mid></root>') or {
		assert false, 'nested parse failed: ${err}'
		return
	}
	mid := root.find('mid') or {
		assert false, 'missing mid'
		return
	}
	assert mid.attr('b') or { '' } == '2'
	assert mid.find_all('leaf').len == 2
	assert mid.find_all('leaf')[1].attr('c') or { '' } == '4'
}

fn test_single_quoted_attrs_and_trailing_content() {
	root := parse_xml("<a x='y'/>") or {
		assert false, 'single-quote parse failed: ${err}'
		return
	}
	assert root.attr('x') or { '' } == 'y'
	mut trailing := false
	if _v := parse_xml('<a/>trailing') {
		_ = _v
		trailing = true
	}
	assert !trailing, 'content after root must be rejected'
}

fn test_walk_visits_all() {
	root := parse_xml('<r><x/><y><z/></y></r>') or {
		assert false, 'walk fixture failed'
		return
	}
	mut acc := &NameAcc{ names: []string{} }
	root.walk(fn [mut acc] (n &XmlNode) {
		acc.names << n.name
	})
	assert acc.names.len == 4
}
