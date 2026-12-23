# patch-apply.awk — apply an opencode/apply_patch-style multi-file patch.
#
#   -v PATCHFILE=file  patch text
#   -v OUTDIR=dir      directory for staged output files (created by caller)
#   -v MANIFEST=file   receives lines: W<TAB>path<TAB>tmpfile or D<TAB>path
#
# Supported operations:
#   *** Begin Patch / *** End Patch
#   *** Add File: PATH          (+ prefixed content lines)
#   *** Delete File: PATH
#   *** Update File: PATH       (optional *** Move to: NEWPATH, then hunks)
#       @@ [context]            hunk header (context text ignored)
#         context line         starts with a space
#       - removed line         starts with '-'
#       + added line           starts with '+'
#
# All operations are validated in memory before any staged output is written;
# a failed patch changes nothing. Requires no external patch utility.

function fail(msg) {
	printf "patch: %s\n", msg > "/dev/stderr"
	exit 1
}

function load_file(path,   r, line, n, sz) {
	if (path in LOADED) return
	LOADED[path] = 1
	FN[path] = 0
	r = (getline line < path)
	if (r < 0) {
		EX[path] = 0
		close(path)
		return
	}
	EX[path] = 1
	n = 0
	sz = 0
	if (r > 0) {
		n++
		FL[path, n] = line
		sz += length(line) + 1
		if (FILEMAX > 0 && sz > FILEMAX) fail("file too large for patch: " path)
		while ((getline line < path) > 0) {
			n++
			FL[path, n] = line
			sz += length(line) + 1
			if (FILEMAX > 0 && sz > FILEMAX) fail("file too large for patch: " path)
		}
	}
	close(path)
	FN[path] = n
}

function set_content(path,   i) {
	# content is currently in TMPL[1..TMPN]
	FN[path] = TMPN
	for (i = 1; i <= TMPN; i++) FL[path, i] = TMPL[i]
	EX[path] = 1
}

function touch(path) {
	if (!(path in SEEN)) {
		SEEN[path] = 1
		ORDER[++NORDER] = path
	}
}

function apply_hunk(path, oldn, newn,   n, i, j, p, k, found, a, b, T) {
	n = FN[path]
	if (oldn == 0) fail("empty hunk for " path)
	found = 0
	for (p = 1; p + oldn - 1 <= n; p++) {
		ok = 1
		for (j = 0; j < oldn; j++) {
			if (FL[path, p + j] != OLD[j + 1]) { ok = 0; break }
		}
		if (ok) { found = p; break }
	}
	if (!found) fail("hunk does not match " path)
	# copy prefix (1..found-1), new lines, suffix (found+oldn..n)
	TMPN = 0
	for (i = 1; i < found; i++) TMPL[++TMPN] = FL[path, i]
	for (i = 1; i <= newn; i++) TMPL[++TMPN] = NEW[i]
	for (i = found + oldn; i <= n; i++) TMPL[++TMPN] = FL[path, i]
	set_content(path)
}

BEGIN {
	if (FILEMAX == "") FILEMAX = 4194304
	FILEMAX += 0
	PN = 0
	while ((getline l < PATCHFILE) > 0) {
		sub(/\r$/, "", l)
		P[++PN] = l
	}
	close(PATCHFILE)
	if (PN < 2 || P[1] != "*** Begin Patch")
		fail("missing '*** Begin Patch' header")
	i = 2
	found_end = 0
	nops = 0
	while (i <= PN) {
		line = P[i]
		if (line == "*** End Patch") { found_end = 1; i++; break }
		if (line ~ /^\*\*\* Add File: /) {
			path = substr(line, 15)
			gsub(/^ +| +$/, "", path)
			if (path == "") fail("empty Add File path")
			i++
			TMPN = 0
			while (i <= PN && P[i] !~ /^\*\*\* /) {
				pl = P[i]
				if (substr(pl, 1, 1) != "+") fail("Add File " path ": line without '+' prefix")
				TMPL[++TMPN] = substr(pl, 2)
				i++
			}
			load_file(path)
			set_content(path)
			touch(path)
			OPS[++nops] = "Added: " path
			continue
		}
		if (line ~ /^\*\*\* Delete File: /) {
			path = substr(line, 18)
			gsub(/^ +| +$/, "", path)
			if (path == "") fail("empty Delete File path")
			i++
			load_file(path)
			if (!EX[path]) fail("file does not exist: " path)
			TMPN = 0
			set_content(path)
			EX[path] = 0
			touch(path)
			OPS[++nops] = "Deleted: " path
			continue
		}
		if (line ~ /^\*\*\* Update File: /) {
			path = substr(line, 18)
			gsub(/^ +| +$/, "", path)
			if (path == "") fail("empty Update File path")
			i++
			move = ""
			if (i <= PN && P[i] ~ /^\*\*\* Move to: /) {
				move = substr(P[i], 14)
				gsub(/^ +| +$/, "", move)
				i++
			}
			load_file(path)
			if (!EX[path]) fail("file does not exist: " path)
			while (i <= PN && P[i] !~ /^\*\*\* /) {
				if (P[i] ~ /^@@/) {
					i++
					oldn = 0; newn = 0
					while (i <= PN && P[i] !~ /^@@/ && P[i] !~ /^\*\*\* /) {
						hl = P[i]
						if (hl == "") { i++; continue }
						c = substr(hl, 1, 1)
						if (c == " ") {
							OLD[++oldn] = substr(hl, 2)
							NEW[++newn] = substr(hl, 2)
						} else if (c == "-") {
							OLD[++oldn] = substr(hl, 2)
						} else if (c == "+") {
							NEW[++newn] = substr(hl, 2)
						} else if (c == "\\") {
							# "\ No newline at end of file" marker
						} else {
							fail("invalid hunk line in " path ": " hl)
						}
						i++
					}
					apply_hunk(path, oldn, newn)
				} else {
					fail("unexpected line in Update File " path ": " P[i])
				}
			}
			if (move != "" && move != path) {
				load_file(move)
				# copy final content of path to move
				TMPN = FN[path]
				for (k = 1; k <= TMPN; k++) TMPL[k] = FL[path, k]
				set_content(move)
				TMPN = 0
				set_content(path)
				EX[path] = 0
				touch(path)
				touch(move)
				OPS[++nops] = "Moved: " path " -> " move
			} else {
				touch(path)
				OPS[++nops] = "Updated: " path
			}
			continue
		}
		fail("unknown patch directive: " line)
	}
	if (!found_end) fail("missing '*** End Patch'")
	if (nops == 0) fail("empty patch")

	# summary to stdout
	for (o = 1; o <= nops; o++) print OPS[o]
	printf "" > MANIFEST
	close(MANIFEST)
	outn = 0
	# emit unique final state for each touched path, in first-touch order
	for (o = 1; o <= NORDER; o++) {
		path = ORDER[o]
		if (!(path in SEEN)) continue
		if (EX[path]) {
			outn++
			tmp = OUTDIR "/out_" outn
			printf "" > tmp
			for (j = 1; j <= FN[path]; j++) {
				printf "%s\n", FL[path, j] > tmp
			}
			close(tmp)
			printf "W\t%s\t%s\n", path, tmp >> MANIFEST
		} else {
			printf "D\t%s\n", path >> MANIFEST
		}
	}
	close(MANIFEST)
	exit 0
}
