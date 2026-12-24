# json-field.awk — extract/transform one JSON field from stdin.
# Requires jsonlib.awk as the first -f program.
#
#   -v KEY=name    field key
#   -v MODE=m      str (default) | num | bool | flag | sub | arr | has | esc | unesc
#   -v OUT=file    write result to file instead of stdout (no trailing newline)
#
# Input is read from stdin (or file args). For MODE=esc/unesc the whole input
# (minus one trailing newline) is escaped/unescaped — callers should feed it
# with printf '%s' (no extra trailing newline).
#
# NOTE: the record counter is a private __n, not NR — some awk builds (mawk
# 1.3.4) bump NR in the reader as well, so mutating NR inside the rule makes
# records double-count.

{ if (!_READFILE) { __n++; lines[__n] = $0 } }

BEGIN {
	if (INFILE != "") {
		while ((getline _l < INFILE) > 0) { __n++; lines[__n] = _l }
		close(INFILE)
		_READFILE = 1
	}
}

END {
	buf = ""
	for (i = 1; i <= __n; i++) buf = buf (i > 1 ? "\n" : "") lines[i]

	if (MODE == "esc") {
		val = jesc(buf)
	} else if (MODE == "unesc") {
		val = junescape(buf)
	} else if (MODE == "compact") {
		val = jcompact(buf)
	} else if (MODE == "num") {
		val = jgetnum(buf, KEY)
	} else if (MODE == "bool") {
		val = jgetbool(buf, KEY)
	} else if (MODE == "flag") {
		_fl = jgetbool(buf, KEY)
		if (_fl == 1) val = "1"
		else if (_fl == 0) val = "0"
		else if (jgetstrp(buf, KEY)) {
			_fls = tolower(G_VAL)
			val = (_fls == "1" || _fls == "true" || _fls == "yes" || _fls == "on") ? "1" : "0"
		} else val = "0"
	} else if (MODE == "sub") {
		val = jsubobj(buf, KEY)
	} else if (MODE == "arr") {
		val = jgetarr(buf, KEY)
	} else if (MODE == "has") {
		val = (index(buf, "\"" KEY "\"") > 0) ? "1" : "0"
	} else {
		if (jgetstrp(buf, KEY)) val = G_VAL
		else val = ""
	}

	if (OUT != "") { printf "%s", val > OUT; close(OUT) }
	else print val
}