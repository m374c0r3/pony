# session-import.awk — normalize an exported/JSONL session into JSONL.

function fail(msg) {
	printf "pony: import: %s\n", msg > "/dev/stderr"
	exit 1
}

function valid_role(r) {
	return (r == "user" || r == "assistant" || r == "tool" || r == "system")
}

BEGIN {
	nlines = 0
	while ((getline line < INFILE) > 0) {
		nlines++
		lines[nlines] = line
	}
	close(INFILE)
	if (nlines == 0) fail("empty file")
	s = ""
	for (i = 1; i <= nlines; i++) s = s (i > 1 ? "\n" : "") lines[i]
	if (s ~ /^[ \t\r\n]*$/) fail("empty file")

	if (jgetstr(s, "type") ~ /-session$/ && index(s, "\"meta\"") > 0 && index(s, "\"messages\"") > 0) {
		meta = jsubobj(s, "meta")
		arr = jgetarr(s, "messages")
		if (meta == "" || arr == "") fail("missing meta or messages")
		if (NEWCWD != "") meta = jsetraw(meta, "cwd", "\"" jesc(NEWCWD) "\"")
		if (OUT_STATE != "" && index(s, "\"state\"") > 0 && jgetstrp(s, "state")) {
			st_val = G_VAL
			if (st_val == "") {
				printf "" > OUT_STATE
			} else {
				nst = split(st_val, sl, "\n")
				if (nst > 0 && sl[nst] == "" && substr(st_val, length(st_val), 1) == "\n") nst--
				for (k = 1; k <= nst; k++) {
					ln = sl[k]
					if (NEWNAME != "") {
						if (ln ~ /^PN_SESSION_NAME=/) ln = "PN_SESSION_NAME='" NEWNAME "'"
						else if (ln ~ /^export PONY_SESSION=/) ln = "export PONY_SESSION='" NEWNAME "'"
					}
					if (ln ~ /^PN_SESSION_PID=/) ln = "PN_SESSION_PID=''"
					printf "%s\n", ln > OUT_STATE
				}
			}
			close(OUT_STATE)
		}
		print jcompact(meta)
		n = jarr_objs(arr)
		for (i = 1; i <= n; i++) {
			if (!valid_role(jgetstr(JO[i], "role")))
				fail("message " i ": invalid role")
			print jcompact(JO[i])
		}
		exit 0
	}

	# JSONL session: header + messages
	gotmeta = 0
	n = 0
	for (i = 1; i <= nlines; i++) {
		l = lines[i]
		sub(/^[ \t]+/, "", l)
		sub(/[ \t\r]+$/, "", l)
		if (l == "") continue
		if (substr(l, 1, 1) != "{" || substr(l, length(l), 1) != "}")
			fail("line " i ": not a JSON object")
		if (!gotmeta) {
			if (jgetstr(l, "type") != "meta") fail("first line is not a meta header")
			if (NEWCWD != "") l = jsetraw(l, "cwd", "\"" jesc(NEWCWD) "\"")
			gotmeta = 1
		} else {
			role = jgetstr(l, "role")
			if (role == "") fail("line " i ": missing role")
			if (!valid_role(role)) fail("line " i ": invalid role: " role)
		}
		n++
		out[n] = l
	}
	if (!gotmeta) fail("missing meta header")
	for (i = 1; i <= n; i++) print out[i]
}
