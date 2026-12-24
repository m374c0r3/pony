# session-search.awk — search a list of session files for query words.
# Requires jsonlib.awk as the first -f program.
#
#   -v QUERY=words     space-separated words (any word matches)
#   -v LISTFILE=file   file with one session path per line
#   -v SCOPE=project|all
#   -v CWD=dir         current project directory (for project scope)
#   -v DIR=dir         optional directory prefix filter
#   -v SID=prefix      optional session id prefix filter
#   -v MAXBYTES=n      skip larger session files
#   -v MAXMSG=n        maximum messages scanned per file
#
# Output: one line per matching message:
#   SID<TAB>index<TAB>hits<TAB>title<TAB>snippet
# index is the 1-based message number (session line minus header).

function clean(s, max,   t) {
	t = s
	gsub(/[\t\r\n]+/, " ", t)
	gsub(/  +/, " ", t)
	return jutf8_trunc(t, max)
}

function iscont(c,   b) {
	b = JORD[c]
	return (b >= 128 && b < 192)
}

function u8_start(s, i) {
	while (i > 1 && iscont(substr(s, i, 1))) i--
	return i
}

function basename(p,   b) {
	b = p
	sub(/.*\//, "", b)
	sub(/\.output\.jsonl$/, "", b)
	return b
}

function process_file(path,   line, size, n, role, content, low, hits, firstpos, p, start, snip, id, cwd, title, skip, nt, i, tlow, th, tf, tstart, tsnip) {
	id = basename(path)
	if (SID != "" && substr(id, 1, length(SID)) != SID) return
	skip = 0
	cwd = ""
	title = ""
	size = 0
	n = 0
	while ((getline line < path) > 0) {
		size += length(line) + 1
		if (MAXBYTES > 0 && size > MAXBYTES) { close(path); return }
		if (n == 0) {
			cwd = jgetstr(line, "cwd")
			title = jgetstr(line, "title")
			if (SCOPE == "project" && cwd != CWD) { close(path); return }
			if (DIR != "") {
				if (cwd != DIR && substr(cwd, 1, length(DIR) + 1) != DIR "/") { close(path); return }
			}
			# title hits are reported with index 0 (beyond message numbers)
			if (title != "") {
				tlow = jutf8_lower(title)
				th = 0
				tf = 0
				for (i = 1; i <= NT; i++) {
					p = index(tlow, T[i])
					if (p > 0) {
						th++
						if (tf == 0 || p < tf) tf = p
					}
				}
				if (th > 0) {
					tstart = tf - 60
					if (tstart < 1) tstart = 1
					else tstart = u8_start(title, tstart)
					tsnip = jutf8_trunc(substr(title, tstart), 180)
					if (tstart > 1) tsnip = "..." tsnip
					printf "%s\t%d\t%d\t%s\t%s\n", id, 0, th, clean(title, 60), clean(tsnip, 160)
				}
			}
			n++
			continue
		}
		n++
		if (MAXMSG > 0 && n - 1 > MAXMSG) break
		role = jgetstr(line, "role")
		if (role != "user" && role != "assistant") continue
		content = jgetstr(line, "content")
		if (content == "") continue
		low = jutf8_lower(content)
		hits = 0
		firstpos = 0
		for (i = 1; i <= NT; i++) {
			p = index(low, T[i])
			if (p > 0) {
				hits++
				if (firstpos == 0 || p < firstpos) firstpos = p
			}
		}
		if (hits == 0) continue
		if (firstpos < 1) firstpos = 1
		start = firstpos - 60
		if (start < 1) start = 1
		else start = u8_start(content, start)
		rest = substr(content, start)
		snip = jutf8_trunc(rest, 180)
		if (start > 1) snip = "..." snip
		if (snip != rest && length(rest) > 0) snip = snip "..."
		printf "%s\t%d\t%d\t%s\t%s\n", id, n - 1, hits, clean(title, 60), clean(snip, 160)
	}
	close(path)
}

BEGIN {
	if (MAXMSG == "") MAXMSG = 5000
	MAXMSG += 0
	if (MAXBYTES == "") MAXBYTES = 4194304
	MAXBYTES += 0
	if (SCOPE == "") SCOPE = "project"
	nt = split(jutf8_lower(QUERY), TOK, /[ \t]+/)
	NT = 0
	for (i = 1; i <= nt; i++) {
		if (TOK[i] != "") { NT++; T[NT] = TOK[i] }
	}
	if (NT == 0) exit 0
	nf = 0
	if (LISTFILE != "") {
		while ((getline line < LISTFILE) > 0) {
			if (line != "") FILES[++nf] = line
		}
		close(LISTFILE)
	}
	for (i = 1; i <= nf; i++) process_file(FILES[i])
}
