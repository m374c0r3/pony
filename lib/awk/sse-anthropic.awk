# sse-anthropic.awk — parse an Anthropic Messages API SSE stream.
# Requires jsonlib.awk as the first -f program.
#
# Same -v knobs and outputs as sse-openai.awk (including LIVE/RAWOUT).
#
# Handled events: message_start (usage.in), content_block_start (text|tool_use),
# content_block_delta (text_delta | input_json_delta), message_delta (stop_reason,
# usage.out), message_stop, error, ping.

function live_text(c) {
	if (c == "") return
	end_thinking()
	printf "%s", c >> OUT_CONTENT
	if (LIVE != 0) {
		if (!CT_ACTIVE) { printf "[content] "; CT_ACTIVE = 1 }
		printf "%s", c
		if (FLUSH != 0) fflush()
	}
}

function thinking_delta(c) {
	if (c == "") return
	if (OUT_THINK != "") printf "%s", c >> OUT_THINK
	if (LIVE != 0) {
		if (!TH_ACTIVE) {
			if (THINK_OPEN != "") printf "%s", THINK_OPEN
			printf "[reasoning] "
			TH_ACTIVE = 1
		}
		printf "%s", c
		if (FLUSH != 0) fflush()
	}
}

function end_thinking() {
	if (TH_ACTIVE) {
		if (LIVE != 0) {
			if (THINK_CLOSE != "") printf "%s", THINK_CLOSE
			printf "\n"
			if (FLUSH != 0) fflush()
		}
		TH_ACTIVE = 0
	}
}

function handle(s) {
	if (OUT_RAW != "") print s >> OUT_RAW

	t = jgetstr(s, "type")
	if (t == "") t = EV

	if (t == "content_block_start") {
		idx = jgetnum(s, "index")
		b = jsubobj(s, "content_block")
		bt = jgetstr(b, "type")
		BTYPE[idx] = bt
		if (bt == "tool_use") {
			TC_ID[idx] = jgetstr(b, "id")
			TC_NAME[idx] = jgetstr(b, "name")
			if (!(idx in SEEN)) { SEEN[idx] = 1; TC_ORDER[++TC_N] = idx }
		}
	} else if (t == "content_block_delta") {
		idx = jgetnum(s, "index")
		d = jsubobj(s, "delta")
		dt = jgetstr(d, "type")
		if (dt == "text_delta") {
			live_text(jgetstr(d, "text"))
		} else if (dt == "thinking_delta") {
			thinking_delta(jgetstr(d, "thinking"))
		} else if (dt == "input_json_delta") {
			TC_ARGS[idx] = TC_ARGS[idx] jgetstr(d, "partial_json")
		}
	} else if (t == "message_delta") {
		d = jsubobj(s, "delta")
		sr = jgetstr(d, "stop_reason")
		if (sr != "" && sr != "null") FINISH = sr
		u = jsubobj(s, "usage")
		if ((_un = jgetnum(u, "output_tokens")) >= 0) U_OUT = _un
	} else if (t == "message_start") {
		m = jsubobj(s, "message")
		u = jsubobj(m, "usage")
		if ((_un = jgetnum(u, "input_tokens")) >= 0) U_IN = _un
		if ((_un = jgetnum(u, "cache_creation_input_tokens")) >= 0) U_CC = _un
		if ((_un = jgetnum(u, "cache_read_input_tokens")) >= 0) U_CR = _un
	} else if (t == "message_stop") {
		if (FINISH == "") FINISH = "end_turn"
		flush()
		exit 0
	} else if (t == "error") {
		e = jsubobj(s, "error")
		printf "pony: api error: %s\n", e > "/dev/stderr"
	}
}

function flush() {
	if (FLUSHED) return
	FLUSHED = 1
	end_thinking()
	if (FINISH != "" && OUT_FINISH != "") { print FINISH >> OUT_FINISH; close(OUT_FINISH) }
	if (OUT_USAGE != "") {
		_total_in = (U_IN == "" ? 0 : U_IN + 0) + (U_CC == "" ? 0 : U_CC + 0) + (U_CR == "" ? 0 : U_CR + 0)
		printf "{\"prompt_tokens\":%d,\"completion_tokens\":%s}", \
			_total_in, (U_OUT == "" ? 0 : U_OUT) >> OUT_USAGE
		close(OUT_USAGE)
	}
	if (OUT_TOOLS != "") {
		for (k = 1; k <= TC_N; k++) {
			idx = TC_ORDER[k]
			printf "{\"id\":\"%s\",\"name\":\"%s\",\"arguments\":\"%s\"}\n", \
				jesc(TC_ID[idx]), jesc(TC_NAME[idx]), jesc(TC_ARGS[idx]) >> OUT_TOOLS
		}
		close(OUT_TOOLS)
	}
	if (OUT_CONTENT != "") close(OUT_CONTENT)
	if (OUT_THINK != "") close(OUT_THINK)
	if (OUT_RAW != "") close(OUT_RAW)
	if (LIVE != 0 && FLUSH != 0) fflush()

	if (OUT_DONE != "") {
		if (OUT_RC != "") { print "0" > OUT_RC; close(OUT_RC) }
		print "" > OUT_DONE
		close(OUT_DONE)
		_skip_sig = 0
		if (SPIN_MARKER != "") {
			if ((getline _sm < SPIN_MARKER) >= 0) { close(SPIN_MARKER); _skip_sig = 1 }
		}
		if (!_skip_sig && SIGNAL_PID != "" && SIGNAL_PID != "0")
			system("kill -USR2 " SIGNAL_PID " 2>/dev/null")
	}
}

# raw mode: echo the untouched input line immediately
{
	if (RAWOUT != 0) {
		print
		if (FLUSH != 0) fflush()
	}
}

# event:/data: line dispatch
$0 ~ /^(event|data):/ {
	line = $0
	sub(/\r$/, "", line)
	if (line ~ /^event:/) {
		sub(/^event:[ ]*/, "", line)
		EV = line
		next
	}
	sub(/^data:[ ]?/, "", line)
	if (line == "" || line == "[DONE]") next
	handle(line)
	next
}

# keep non-SSE lines (e.g. an HTTP error JSON body) for diagnostics
$0 != "" { if (OUT_RAW != "") print $0 >> OUT_RAW }

END { flush() }