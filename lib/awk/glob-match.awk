# glob-match.awk — match relative paths against a glob pattern.
#
#   -v PATTERN=glob    pattern ("**/*.ts", "src/**/*.tsx", "*.md", ...)
#   -v PREFIX=.        directory prefix for output paths
#   -v HIDDEN=0|1      include dotfiles/directories when 1
#   -v LIMIT=N         maximum number of matches (default 100)
#   -v SCANMAX=N       stop after scanning N entries (default 50000)
#
# Reads relative paths (one per line, no leading "./") from stdin. Outputs
# matching paths, one per line. Supports *, ?, [..], and ** path segments;
# ** matches zero or more directories. Matching is UTF-8 codepoint-aware
# (`?` matches one Unicode character, `[а-я]` ranges compare codepoints);
# paths are emitted as the original bytes, never re-encoded.

function glob2re(pat,   i, n, c, out, j, cls, k) {
	out = "^"
	n = length(pat)
	i = 1
	while (i <= n) {
		c = substr(pat, i, 1)
		if (c == "*") {
			if (substr(pat, i + 1, 1) == "*") {
				j = i + 2
				while (j <= n && substr(pat, j, 1) == "*") j++
				if (substr(pat, j, 1) == "/") {
					out = out "(.*/)?"
					i = j + 1
				} else {
					out = out ".*"
					i = j
				}
				continue
			}
			out = out "[^/]*"
			i++
			continue
		}
		if (c == "?") {
			out = out "[^/]"
			i++
			continue
		}
		if (c == "[") {
			j = i + 1
			cls = "["
			if (j <= n && (substr(pat, j, 1) == "!" || substr(pat, j, 1) == "^")) {
				cls = cls "^"
				j++
			}
			if (j <= n && substr(pat, j, 1) == "]") {
				cls = cls "\\]"
				j++
			}
			while (j <= n && substr(pat, j, 1) != "]") {
				cls = cls substr(pat, j, 1)
				j++
			}
			if (j <= n) {
				cls = cls "]"
				i = j + 1
			} else {
				cls = "\\["
				i++
			}
			out = out cls
			continue
		}
		if (index("\\^$.|+(){}", c) > 0) out = out "\\"
		out = out c
		i++
	}
	return out "$"
}

function iscont(b) { return (b >= 128 && b < 192) }

# u8_decode(str, arr) — decode UTF-8 to codepoints in arr[1..n]; returns n.
# Invalid bytes are kept as their byte value so output is never lost.
function u8_decode(str, arr,   i, n, b, b2, b3, b4, cp, m) {
	n = length(str); i = 1; m = 0
	while (i <= n) {
		b = ORD[substr(str, i, 1)]
		if (b < 128) {
			m++; arr[m] = b; i++; continue
		}
		if (b >= 194 && b <= 223 && i + 1 <= n) {
			b2 = ORD[substr(str, i + 1, 1)]
			if (iscont(b2)) {
				m++; arr[m] = (b - 192) * 64 + (b2 - 128); i += 2; continue
			}
		}
		if (b >= 224 && b <= 239 && i + 2 <= n) {
			b2 = ORD[substr(str, i + 1, 1)]; b3 = ORD[substr(str, i + 2, 1)]
			if (iscont(b2) && iscont(b3)) {
				cp = (b - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128)
				m++; arr[m] = cp; i += 3; continue
			}
		}
		if (b >= 240 && b <= 244 && i + 3 <= n) {
			b2 = ORD[substr(str, i + 1, 1)]; b3 = ORD[substr(str, i + 2, 1)]
			b4 = ORD[substr(str, i + 3, 1)]
			if (iscont(b2) && iscont(b3) && iscont(b4)) {
				cp = (b - 240) * 262144 + (b2 - 128) * 4096 + (b3 - 128) * 64 + (b4 - 128)
				m++; arr[m] = cp; i += 4; continue
			}
		}
		m++; arr[m] = b; i++
	}
	return m
}

function compile_pat(pat,   P, np, i, c, j, nc, neg, first, closed, lo, hi, t) {
	np = u8_decode(pat, P)
	NG = 0
	PAT_ASCII = 1
	for (i = 1; i <= np; i++) if (P[i] >= 128) PAT_ASCII = 0
	i = 1
	while (i <= np) {
		c = P[i]
		if (c == 42) { # *
			if (i < np && P[i + 1] == 42) {
				j = i
				while (j <= np && P[j] == 42) j++
				if (j <= np && P[j] == 47) { # **/
					NG++; TT[NG] = "DSLASH"; i = j + 1
				} else {
					NG++; TT[NG] = "DSTAR"; i = j
				}
				continue
			}
			NG++; TT[NG] = "STAR"; i++; continue
		}
		if (c == 63) { NG++; TT[NG] = "QM"; i++; continue }
		if (c == 91) { # [
			j = i + 1; neg = 0
			if (j <= np && (P[j] == 33 || P[j] == 94)) { neg = 1; j++ }
			nc = 0; first = 1; closed = 0
			while (j <= np) {
				if (P[j] == 93 && !first) { closed = 1; j++; break }
				first = 0
				if (j + 2 <= np && P[j + 1] == 45 && P[j + 2] != 93) {
					lo = P[j]; hi = P[j + 2]
					if (lo > hi) { t = lo; lo = hi; hi = t }
					nc++; CRLO[nc] = lo; CRHI[nc] = hi; j += 3
				} else {
					nc++; CRLO[nc] = P[j]; CRHI[nc] = P[j]; j++
				}
			}
			if (closed) {
				NG++; TT[NG] = "CLASS"; CNEG[NG] = neg; CCNT[NG] = nc
				for (t = 1; t <= nc; t++) {
					CR_LO[NG, t] = CRLO[t]
					CR_HI[NG, t] = CRHI[t]
				}
				i = j
			} else {
				NG++; TT[NG] = "LIT"; TV[NG] = 91; i++
			}
			continue
		}
		NG++; TT[NG] = "LIT"; TV[NG] = c; i++
	}
}

function match_glob(pi, si,   key, t, res, j, k, ok, pr, neg) {
	if (pi > NG) return (si > NS)
	key = pi SUBSEP si
	if (key in MEMO) return MEMO[key]
	t = TT[pi]
	res = 0
	if (t == "LIT") {
		res = (si <= NS && PD[si] == TV[pi] && match_glob(pi + 1, si + 1))
	} else if (t == "QM") {
		res = (si <= NS && PD[si] != 47 && match_glob(pi + 1, si + 1))
	} else if (t == "CLASS") {
		if (si <= NS) {
			ok = 0
			for (k = 1; k <= CCNT[pi]; k++) {
				if (PD[si] >= CR_LO[pi, k] && PD[si] <= CR_HI[pi, k]) { ok = 1; break }
			}
			if (CNEG[pi]) ok = !ok
			if (ok) res = match_glob(pi + 1, si + 1)
		}
	} else if (t == "STAR") {
		j = si
		while (1) {
			if (match_glob(pi + 1, j)) { res = 1; break }
			if (j >= NS || PD[j + 1] == 47) break
			j++
		}
	} else if (t == "DSTAR") {
		for (j = si; j <= NS + 1; j++) {
			if (match_glob(pi + 1, j)) { res = 1; break }
		}
	} else if (t == "DSLASH") {
		if (match_glob(pi + 1, si)) {
			res = 1
		} else {
			for (j = si; j <= NS; j++) {
				if (PD[j] == 47 && match_glob(pi + 1, j + 1)) { res = 1; break }
			}
		}
	}
	MEMO[key] = res
	return res
}

BEGIN {
	for (i = 0; i < 256; i++) ORD[sprintf("%c", i)] = i
	RE = glob2re(PATTERN)
	compile_pat(PATTERN)
	if (LIMIT == "") LIMIT = 100
	if (SCANMAX == "") SCANMAX = 50000
	LIMIT += 0
	SCANMAX += 0
	HIDDEN += 0
	if (PREFIX == "") PREFIX = "."
	SCANNED = 0
	COUNT = 0
	TRUNC = 0
}

{
	SCANNED++
	if (SCANMAX > 0 && SCANNED > SCANMAX) {
		TRUNC = 1
		exit 0
	}
	rel = $0
	sub(/^\.\//, "", rel)
	if (rel == "") next
	if (!HIDDEN && PATTERN !~ /(^|\/)\./) {
		n = split(rel, seg, "/")
		hid = 0
		for (i = 1; i <= n; i++)
			if (substr(seg[i], 1, 1) == ".") { hid = 1; break }
		if (hid) next
	}
	if (PAT_ASCII && rel ~ /^[\001-\177]*$/) {
		if (rel !~ RE) next
	} else {
		NS = u8_decode(rel, PD)
		delete MEMO
		if (!match_glob(1, 1)) next
	}
	if (COUNT >= LIMIT) {
		TRUNC = 1
		next
	}
	COUNT++
	if (PREFIX == "." || PREFIX == "./") print rel
	else {
		p = PREFIX
		sub(/\/+$/, "", p)
		if (p == "") print rel
		else print p "/" rel
	}
}

END {
	if (TRUNC && COUNT > 0)
		print "(Results are truncated: showing first " COUNT " results. Consider using a more specific path or pattern.)"
}
