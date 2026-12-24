# session-meta.awk — rewrite fields of a session meta header.

function readfile(path,   line, out, first) {
	out = ""
	first = 1
	while ((getline line < path) > 0) {
		if (!first) out = out "\n"
		out = out line
		first = 0
	}
	close(path)
	return out
}

function meta_set(line, key, val,   raw) {
	if (key == "goal_rounds") {
		if (val !~ /^[0-9]+$/) val = "0"
		raw = val + 0
	} else {
		raw = "\"" jesc(val) "\""
	}
	return jsetraw(line, key, raw)
}

BEGIN {
	nk = 0
	if (MANIFEST != "") {
		while ((getline ml < MANIFEST) > 0) {
			split(ml, a, "\t")
			if (a[1] != "" && a[2] != "") {
				nk++
				mkey[nk] = a[1]
				mpath[nk] = a[2]
			}
		}
		close(MANIFEST)
	}
}

{
	if (NR == 1) {
		line = $0
		if (MANIFEST != "") {
			for (i = 1; i <= nk; i++)
				line = meta_set(line, mkey[i], readfile(mpath[i]))
		} else {
			line = meta_set(line, KEY, readfile(VALFILE))
		}
		print line
	} else {
		print
	}
}
