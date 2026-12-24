# json-field.awk — extract/transform one JSON field from stdin.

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
