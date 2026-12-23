# build-request.awk — build a chat/completions (or anthropic messages) request
# body from a JSONL messages file.
# Requires jsonlib.awk as the first -f program.
#
#   -v MODEL=name
#   -v FORMAT=openai|anthropic
#   -v MAX_TOKENS=n        max_tokens cap (0/empty = provider default)
#   -v FORCE_MAX=1         explicit output limit: MAX_TOKENS wins and model
#                          max_tokens/max_completion_tokens params are dropped
#   -v TOOLS_FILE=file     enabled tool schemas, one per line:
#                          {"name":..,"description":..,"parameters":{...}}
#   -v SYS_FILE=file       system prompt text file (read in BEGIN; no env
#                          size limit and no -v backslash mangling)
#   -v PARAMS_FILE=file    merged model/variant parameters object (optional)
#   argv[1]                messages JSONL file (OpenAI message shape)
#
# Output: request JSON on stdout.
#
# Anthropic conversion: assistant.tool_calls[] -> tool_use content blocks,
# role:tool messages -> merged user messages with tool_result blocks,
# system prompt -> top-level "system" param.

function out(o) { printf "%s%s", (EMITTED ? "," : ""), o; EMITTED = 1 }

function flushpend() {
	if (PEND != "") {
		out("{\"role\":\"user\",\"content\":[" PEND "]}")
		PEND = ""
	}
}

# openai path: stored tool_calls use shorthand {"id","name","arguments"};
# the wire format wants {"id","type":"function","function":{"name","arguments"}}.
function omsg(line,   role, content, ta, n, i, o, id, nm, args, tc) {
	role = jgetstr(line, "role")
	if (role != "assistant") { out(line); return }
	ta = jgetarr(line, "tool_calls")
	if (ta == "") { out(line); return }
	content = jgetstr(line, "content")
	n = jarr_objs(ta)
	tc = ""
	for (i = 1; i <= n; i++) {
		o = JO[i]
		id = jgetstr(o, "id")
		nm = jgetstr(o, "name")
		args = jgetstr(o, "arguments")
		if (args == "") args = "{}"
		if (tc != "") tc = tc ","
		tc = tc "{\"id\":\"" jesc(id) "\",\"type\":\"function\",\"function\":{\"name\":\"" jesc(nm) "\",\"arguments\":\"" jesc(args) "\"}}"
	}
	out("{\"role\":\"assistant\",\"content\":\"" jesc(content) "\",\"tool_calls\":[" tc "]}")
}

function amsg(line,   role, content, ta, n, i, o, blocks, id, nm, args, tr) {
	role = jgetstr(line, "role")

	if (role == "tool") {
		tr = "{\"type\":\"tool_result\",\"tool_use_id\":\"" jesc(jgetstr(line, "tool_call_id")) \
		     "\",\"content\":\"" jesc(jgetstr(line, "content")) "\"}"
		PEND = (PEND == "" ? tr : PEND "," tr)
		return
	}

	flushpend()

	if (role == "user") {
		content = jgetstr(line, "content")
		out("{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"" jesc(content) "\"}]}")
	} else if (role == "assistant") {
		content = jgetstr(line, "content")
		blocks = ""
		if (content != "") blocks = "{\"type\":\"text\",\"text\":\"" jesc(content) "\"}"
		ta = jgetarr(line, "tool_calls")
		if (ta != "") {
			n = jarr_objs(ta)
			for (i = 1; i <= n; i++) {
				o = JO[i]
				id = jgetstr(o, "id")
				nm = jgetstr(o, "name")
				args = jgetstr(o, "arguments")
				if (args == "") args = "{}"
				if (blocks != "") blocks = blocks ","
				blocks = blocks "{\"type\":\"tool_use\",\"id\":\"" jesc(id) "\",\"name\":\"" jesc(nm) "\",\"input\":" args "}"
			}
		}
		if (blocks == "") blocks = "{\"type\":\"text\",\"text\":\"\"}"
		out("{\"role\":\"assistant\",\"content\":[" blocks "]}")
	} else {
		out(line)
	}
}

BEGIN {
	nt = 0
	if (TOOLS_FILE != "") {
		while ((getline tl < TOOLS_FILE) > 0)
			if (tl ~ /[^ \t]/) TOOL[++nt] = tl
		close(TOOLS_FILE)
	}
	SYS = ""
	if (SYS_FILE != "") {
		_first = 1
		while ((getline sl < SYS_FILE) > 0) {
			if (!_first) SYS = SYS "\n"
			SYS = SYS sl
			_first = 0
		}
		close(SYS_FILE)
	}
	EMITTED = 0
	PEND = ""

	# model/variant parameters (already merged + mapped by model-params.awk)
	PN = 0
	HAS_MAX = 0
	PARAMS = ""
	if (PARAMS_FILE != "") {
		while ((getline pl < PARAMS_FILE) > 0) PARAMS = PARAMS pl
		close(PARAMS_FILE)
	}
	if (PARAMS != "") {
		_pn = jtop_pairs(PARAMS)
		for (_i = 1; _i <= _pn; _i++) {
			_k = junescape(JTOP_K[_i])
			if (_k == "model" || _k == "messages" || _k == "stream" || _k == "tools" || _k == "system") continue
			if (FORCE_MAX + 0 && (_k == "max_tokens" || _k == "max_completion_tokens")) continue
			if (_k == "max_tokens") HAS_MAX = 1
			if (_k == "max_completion_tokens") HAS_MAX_COMPLETION = 1
			if (_k == "stream_options") HAS_STREAM_OPTIONS = 1
			PN++
			PK[PN] = _k
			PR[PN] = JTOP_V[_i]
		}
	}

	printf "{\"model\":\"%s\"", jesc(MODEL)
	if (FORMAT == "anthropic") {
		if ((FORCE_MAX + 0) || !HAS_MAX) {
			if ((MAX_TOKENS + 0) > 0) printf ",\"max_tokens\":%d", MAX_TOKENS + 0
		}
		printf ",\"stream\":true"
		if (SYS != "") printf ",\"system\":\"%s\"", jesc(SYS)
	} else {
		if ((MAX_TOKENS + 0) > 0 && (FORCE_MAX + 0 || (!HAS_MAX && !HAS_MAX_COMPLETION)))
			printf ",\"max_tokens\":%d", MAX_TOKENS + 0
		printf ",\"stream\":true"
		# OpenAI-compatible streams omit usage unless requested; keep it
		# overridable through model settings/body via stream_options.
		if (!HAS_STREAM_OPTIONS)
			printf ",\"stream_options\":{\"include_usage\":true}"
	}
	for (_i = 1; _i <= PN; _i++)
		printf ",\"%s\":%s", jesc(PK[_i]), PR[_i]
	printf ",\"messages\":["
	if (FORMAT != "anthropic" && SYS != "")
		out("{\"role\":\"system\",\"content\":\"" jesc(SYS) "\"}")
}

{
	if (FORMAT == "anthropic") amsg($0)
	else omsg($0)
}

END {
	if (FORMAT == "anthropic") flushpend()
	printf "]"
	if (nt > 0) {
		printf ",\"tools\":["
		for (i = 1; i <= nt; i++) {
			tl = TOOL[i]
			nm = jgetstr(tl, "name")
			dsc = jgetstr(tl, "description")
			params = jsubobj(tl, "parameters")
			if (params == "") params = "{}"
			if (i > 1) printf ","
			if (FORMAT == "anthropic")
				printf "{\"name\":\"%s\",\"description\":\"%s\",\"input_schema\":%s}", jesc(nm), jesc(dsc), params
			else
				printf "{\"type\":\"function\",\"function\":{\"name\":\"%s\",\"description\":\"%s\",\"parameters\":%s}}", jesc(nm), jesc(dsc), params
		}
		printf "]"
	}
	printf "}"
}