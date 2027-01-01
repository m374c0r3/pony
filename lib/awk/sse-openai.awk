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

NBUF != "" {
	if (OUT_RAW != "") print $0 >> OUT_RAW
	NBUF = NBUF "\n" $0
	nb_scan($0)
	if (NB_DEPTH <= 0) {
		parse_completion(NBUF)
		NBUF = ""
	}
	next
}

/^data:/ {
	line = $0
	sub(/\r$/, "", line)
	sub(/^data:[ ]?/, "", line)
	if (line == "[DONE]") {
		if (FINISH == "") FINISH = "stop"
		flush()
		exit 0
	}
	if (line == "") next
	emit(line)
	next
}

$0 != "" { if (OUT_RAW != "") print $0 >> OUT_RAW }

# non-stream fallback: some gateways ignore "stream":true and return one
# chat.completion JSON object {"choices":[{"message":{...},"finish_reason":"stop"}]}
/^[ \t]*\{/ {
	NBUF = $0
	NB_DEPTH = 0
	NB_QUOTE = 0
	NB_ESC = 0
	nb_scan($0)
	if (NB_DEPTH <= 0) {
		parse_completion(NBUF)
		NBUF = ""
	}
	next
}

END {
	if (NBUF != "") {
		parse_completion(NBUF)
		NBUF = ""
	}
	flush()
}

function nb_scan(s,    i, ch, esc, q) {
	q = NB_QUOTE
	esc = NB_ESC
	for (i = 1; i <= length(s); i++) {
		ch = substr(s, i, 1)
		if (q) {
			if (esc) esc = 0
			else if (ch == "\\") esc = 1
			else if (ch == "\"") q = 0
		} else {
			if (ch == "\"") q = 1
			else if (ch == "{") NB_DEPTH++
			else if (ch == "}") NB_DEPTH--
		}
	}
	NB_QUOTE = q
	NB_ESC = esc
}

function parse_completion(s,    u, ca, n, i, o, fr, m, c, ta, tn, j, to, idx, id, fn, nm, ar) {
	if (index(s, "\"choices\"") == 0 || index(s, "\"message\"") == 0) return
	u = jsubobj(s, "usage")
	if (u != "") USAGE = u
	ca = jgetarr(s, "choices")
	if (ca == "") return
	n = jarr_objs(ca)
	for (i = 1; i <= n; i++) {
		o = JO[i]
		fr = jgetstr(o, "finish_reason")
		if (fr != "") FINISH = fr
		m = jsubobj(o, "message")
		if (m == "") continue
		if (jgetstrp(m, "reasoning_content")) thinking_delta(G_VAL)
		else if (jgetstrp(m, "reasoning")) thinking_delta(G_VAL)
		else if (jgetstrp(m, "thinking")) thinking_delta(G_VAL)
		if (jgetstrp(m, "content")) {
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
		ta = jgetarr(m, "tool_calls")
		if (ta != "") {
			tn = jarr_objs(ta)
			for (j = 1; j <= tn; j++) {
				to = JO[j]
				idx = TC_N + 1
				TC_SEEN[idx] = 1; TC_ORDER[++TC_N] = idx
				id = jgetstr(to, "id")
				if (id != "") TC_ID[idx] = id
				fn = jsubobj(to, "function")
				if (fn == "") continue
				nm = jgetstr(fn, "name"); if (nm != "") TC_NAME[idx] = nm
				ar = jgetstr(fn, "arguments"); if (ar != "") TC_ARGS[idx] = ar
			}
		}
	}
}
