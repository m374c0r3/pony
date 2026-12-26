# sse-openai.awk — parse an OpenAI-compatible SSE stream (chat/completions).

function mark_phase(p) {
	if (PHASE_SEEN[p]++) return
	if (OUT_PHASE != "") {
		print p >> OUT_PHASE
		close(OUT_PHASE)
	}
	if (SIGNAL_PID != "" && SIGNAL_PID != "0")
		system("kill -USR2 " SIGNAL_PID " 2>/dev/null")
}

function thinking_delta(c) {
	if (c == "") return
	mark_phase("reasoning")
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

function emit(s) {
	if (OUT_RAW != "") print s >> OUT_RAW

	fr = jgetstr(s, "finish_reason")
	if (fr != "") FINISH = fr

	if (index(s, "\"usage\"") > 0) {
		u = jsubobj(s, "usage")
		if (u != "") USAGE = u
	}

	d = jsubobj(s, "delta")
	if (d == "") return

	if (jgetstrp(d, "reasoning_content")) thinking_delta(G_VAL)
	else if (jgetstrp(d, "reasoning")) thinking_delta(G_VAL)
	else if (jgetstrp(d, "thinking")) thinking_delta(G_VAL)

	if (jgetstrp(d, "content")) {
		c = G_VAL
		if (c != "") {
			mark_phase("content")
			end_thinking()
			printf "%s", c >> OUT_CONTENT
			if (LIVE != 0) {
				if (!CT_ACTIVE) { printf "[content] "; CT_ACTIVE = 1 }
				printf "%s", c
				if (FLUSH != 0) fflush()
			}
		}
	}

	ta = jgetarr(d, "tool_calls")
	if (ta == "") return
	n = jarr_objs(ta)
	for (i = 1; i <= n; i++) {
		o = JO[i]
		idx = jgetnum(o, "index")
		if (idx < 0) idx = TC_N + 1
		if (!(idx in TC_SEEN)) { TC_SEEN[idx] = 1; TC_ORDER[++TC_N] = idx }
		id = jgetstr(o, "id")
		if (id != "") TC_ID[idx] = id
		fn = jsubobj(o, "function")
		if (fn == "") continue
		nm = jgetstr(fn, "name")
		if (nm != "") TC_NAME[idx] = nm
		ar = jgetstr(fn, "arguments")
		if (ar != "") TC_ARGS[idx] = TC_ARGS[idx] ar
	}
}

function flush() {
	if (FLUSHED) return
	FLUSHED = 1
	end_thinking()
	if (FINISH != "" && OUT_FINISH != "") { print FINISH >> OUT_FINISH; close(OUT_FINISH) }
	if (USAGE != "" && OUT_USAGE != "")  { print USAGE >> OUT_USAGE;  close(OUT_USAGE) }
	if (OUT_TOOLS != "") {
		for (i = 1; i <= TC_N; i++)
			for (j = i + 1; j <= TC_N; j++)
				if (TC_ORDER[j] + 0 < TC_ORDER[i] + 0) {
					t = TC_ORDER[i]; TC_ORDER[i] = TC_ORDER[j]; TC_ORDER[j] = t
				}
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

{
	if (RAWOUT != 0) {
		print
		if (FLUSH != 0) fflush()
	}
}

/^data:/ {
	line = $0
	sub(/\r$/, "", line)
	sub(/^data:[ ]?/, "", line)
	if (line == "[DONE]") {
		# some servers omit finish_reason on the last chunk; [DONE] is a
		# complete stream marker, so treat it as a normal stop and stop
		# reading immediately (servers may keep the HTTP connection open).
		if (FINISH == "") FINISH = "stop"
		flush()
		exit 0
	}
	if (line == "") next
	emit(line)
	next
}

# keep non-SSE lines (e.g. an HTTP error JSON body) for diagnostics
$0 != "" { if (OUT_RAW != "") print $0 >> OUT_RAW }

END { flush() }
