# json-bind.awk — extract several fields from one JSON value and emit shell
# assignments for `eval` in the current shell.
# Requires jsonlib.awk as the first -f program.
#
#   -v INFILE=file   read JSON from file (stdin when empty)
#   -v FIRST=1       with INFILE: read only the first line (session header)
#   -v FIELDS="var:key:mode ..."
#                    mode s = decoded string (empty if absent)
#                         n = number (-1 if absent)
#                         b = boolean (1/0/-1)
#                         f = boolean-ish flag (1/0, like json_flag)
#                         o = raw object
#                         a = raw array
#                         l = decoded string array elements, newline-separated
#                         h = key present (1/0)
#
# Output: one `var='shell-escaped value'` line per field. Callers pass fixed
# variable names, so emitted assignments are safe to eval.

function shq(s) {
	gsub(/'/, "'\\''", s)
	return "'" s "'"
}

function arrlist(arr,   i, n, c, start, out) {
	out = ""
	n = length(arr)
	i = 2
	while (i <= n) {
		c = substr(arr, i, 1)
		if (c == "\"") {
			start = i + 1
			i++
			while (i <= n) {
				c = substr(arr, i, 1)
				if (c == "\\") { i += 2; continue }
				if (c == "\"") break
				i++
			}
			if (i <= n) {
				out = out junescape(substr(arr, start, i - start)) "\n"
				i++
			}
		} else {
			i++
		}
	}
	return out
}

function value_for(buf, key, mode,   val, b, s) {
	val = ""
	if (mode == "s") {
		if (jgetstrp(buf, key)) val = G_VAL
	} else if (mode == "n") {
		val = jgetnum(buf, key)
	} else if (mode == "b") {
		val = jgetbool(buf, key)
	} else if (mode == "f") {
		b = jgetbool(buf, key)
		if (b == 1) val = "1"
		else if (b == 0) val = "0"
		else if (jgetstrp(buf, key)) {
			s = tolower(G_VAL)
			val = (s == "1" || s == "true" || s == "yes" || s == "on") ? "1" : "0"
		} else val = "0"
	} else if (mode == "o") {
		val = jsubobj(buf, key)
	} else if (mode == "a") {
		val = jgetarr(buf, key)
	} else if (mode == "l") {
		val = arrlist(jgetarr(buf, key))
	} else if (mode == "h") {
		val = (index(buf, "\"" key "\"") > 0) ? "1" : "0"
	}
	return val
}

function emit_all(buf,   nf, i, a, specs) {
	nf = split(FIELDS, specs, " ")
	for (i = 1; i <= nf; i++) {
		split(specs[i], a, ":")
		if (a[1] !~ /^[A-Za-z_][A-Za-z0-9_]*$/) continue
		printf "%s=%s\n", a[1], shq(value_for(buf, a[2], a[3]))
	}
}

BEGIN {
	buf = ""
	_stdin = 0
	if (INFILE != "") {
		if (FIRST + 0) {
			getline buf < INFILE
			close(INFILE)
		} else {
			while ((getline _l < INFILE) > 0)
				buf = buf (_n++ ? "\n" : "") _l
			close(INFILE)
		}
		emit_all(buf)
	} else {
		_stdin = 1
	}
}

{ if (_stdin) buf = buf (NR > 1 ? "\n" : "") $0 }

END {
	if (_stdin) emit_all(buf)
}
