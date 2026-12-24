# jsonlib.awk — minimal JSON helpers for pony (POSIX awk, no extensions).
# Concatenate before other programs:  awk -f jsonlib.awk -f myprog.awk
#
# Functions:
#   jesc(s)               escape string body (no surrounding quotes)
#   junescape(s)          decode escaped string body (\uXXXX, surrogates, utf8 out)
#   jgetstr(s, key)       first "key":"value" string, decoded; "" if absent/not a string
#   jgetstrp(s, key)      like jgetstr but returns 1/0 (string present); value in G_VAL
#   jgetnum(s, key)       number value; -1 if absent
#   jsubobj(s, key)       raw {...} object text for key (incl. braces); "" if not object
#   jgetarr(s, key)       raw [...] array text (incl. brackets); "" if not array
#   jarr_objs(arr)        fill global JO[1..n] with top-level {...} objects; return n
#   jcompact(s)           remove whitespace outside JSON strings (one-line JSON)
#   jutf8_trunc(s, max)   truncate to max Unicode code points (UTF-8 safe,
#                         byte-oriented under LC_ALL=C)
#
# Note: key lookup finds the FIRST occurrence of "key" — fine for the flat /
# delta-shaped payloads the harness deals with (tool call fragments, usage, etc).

BEGIN {
	for (_i = 1; _i < 256; _i++) JORD[sprintf("%c", _i)] = _i
}

function jord(c) { return JORD[c] }

function jesc(s,   out, i, n, c) {
	out = ""
	n = length(s)
	for (i = 1; i <= n; i++) {
		c = substr(s, i, 1)
		if (c == "\\")		out = out "\\\\"
		else if (c == "\"")	out = out "\\\""
		else if (c == "\n")	out = out "\\n"
		else if (c == "\r")	out = out "\\r"
		else if (c == "\t")	out = out "\\t"
		else if (c == "\b")	out = out "\\b"
		else if (c == "\f")	out = out "\\f"
		else if (c < " ")	out = out sprintf("\\u%04x", jord(c))
		else			out = out c
	}
	return out
}

function hexval(h,   i, n, v, c, d, k) {
	v = 0
	n = length(h)
	for (i = 1; i <= n; i++) {
		c = substr(h, i, 1)
		k = index("0123456789", c)
		if (k > 0) {
			d = k - 1
		} else {
			k = index("abcdef", c)
			if (k == 0) k = index("ABCDEF", c)
			if (k == 0) return -1
			d = k + 9
		}
		v = v * 16 + d
	}
	return v
}

function utf8(cp,   o) {
	if (cp < 128)		o = sprintf("%c", cp)
	else if (cp < 2048)	o = sprintf("%c%c", 192 + int(cp / 64), 128 + cp % 64)
	else if (cp < 65536)	o = sprintf("%c%c%c", 224 + int(cp / 4096), 128 + int(cp / 64) % 64, 128 + cp % 64)
	else			o = sprintf("%c%c%c%c", 240 + int(cp / 262144), 128 + int(cp / 4096) % 64, 128 + int(cp / 64) % 64, 128 + cp % 64)
	return o
}

function junescape(s,   out, i, n, c, d, cp, hi) {
	out = ""
	i = 1
	n = length(s)
	while (i <= n) {
		c = substr(s, i, 1)
		if (c != "\\") { out = out c; i++; continue }
		d = substr(s, i + 1, 1)
		if (d == "u") {
			cp = hexval(substr(s, i + 2, 4))
			if (cp < 0) { out = out "u"; i += 2; continue }
			i += 6
			# surrogate pair (decimal constants: mawk has no 0x literals)
			if (cp >= 55296 && cp <= 56319 && substr(s, i, 2) == "\\u") {
				hi = hexval(substr(s, i + 2, 4))
				if (hi >= 56320 && hi <= 57343) {
					cp = 65536 + (cp - 55296) * 1024 + (hi - 56320)
					i += 6
				}
			}
			out = out utf8(cp)
		} else if (d == "n")	{ out = out "\n"; i += 2 }
		else if (d == "t")	{ out = out "\t"; i += 2 }
		else if (d == "r")	{ out = out "\r"; i += 2 }
		else if (d == "b")	{ out = out "\b"; i += 2 }
		else if (d == "f")	{ out = out "\f"; i += 2 }
		else			{ out = out d;  i += 2 }
	}
	return out
}

# internal: skip whitespace, expect ':', skip whitespace; sets _skipcolon_i
# past colon+ws, returns 1 when reached. Keeps searching past false matches
# where "key" appears as a VALUE (e.g. "type":"function") instead of a key.
function _skipcolon(s, key,   pat, n, p, i, c, off) {
	pat = "\"" key "\""
	n = length(s)
	off = 1
	while (off <= n) {
		p = index(substr(s, off), pat)
		if (!p) return 0
		i = off + p - 1 + length(pat)
		while (i <= n && (c = substr(s, i, 1)) ~ /[ \t\r\n]/) i++
		if (substr(s, i, 1) == ":") {
			i++
			while (i <= n && (c = substr(s, i, 1)) ~ /[ \t\r\n]/) i++
			_skipcolon_i = i
			return 1
		}
		off = off + p + 1
	}
	return 0
}

function jgetstrp(s, key,   i, n, c, out) {
	if (!_skipcolon(s, key)) return 0
	i = _skipcolon_i
	n = length(s)
	if (substr(s, i, 1) != "\"") return 0
	i++
	out = ""
	while (i <= n) {
		c = substr(s, i, 1)
		if (c == "\\")		{ out = out c substr(s, i + 1, 1); i += 2 }
		else if (c == "\"")	break
		else			{ out = out c; i++ }
	}
	G_VAL = junescape(out)
	return 1
}

function jgetstr(s, key) {
	if (jgetstrp(s, key)) return G_VAL
	return ""
}

# jgetbool(s, key) — boolean value: 1 for true/1, 0 for false/0, -1 if absent.
function jgetbool(s, key,   i, c) {
	if (!_skipcolon(s, key)) return -1
	i = _skipcolon_i
	c = substr(s, i, 1)
	if (c == "t" || c == "T") return 1
	if (c == "f" || c == "F") return 0
	if (c == "1") return 1
	if (c == "0") return 0
	return -1
}

function jgetnum(s, key,   i, n, c, num) {
	if (!_skipcolon(s, key)) return -1
	i = _skipcolon_i
	n = length(s)
	num = ""
	while (i <= n && (c = substr(s, i, 1)) ~ /[-+0-9.eE]/) { num = num c; i++ }
	if (num == "") return -1
	return num + 0
}

# balanced-bracket value extractor: opener/closer passed in
function _jbracket(s, key, op, cl,   i, n, c, depth, instr, esc, out) {
	if (!_skipcolon(s, key)) return ""
	i = _skipcolon_i
	n = length(s)
	if (substr(s, i, 1) != op) return ""
	out = ""
	depth = 0; instr = 0; esc = 0
	for (; i <= n; i++) {
		c = substr(s, i, 1)
		if (esc)		{ out = out c; esc = 0; continue }
		if (instr) {
			out = out c
			if (c == "\\")	esc = 1
			else if (c == "\"") instr = 0
			continue
		}
		if (c == "\"")	{ instr = 1; out = out c }
		else if (c == op)	{ depth++; out = out c }
		else if (c == cl)	{ depth--; out = out c; if (depth == 0) return out }
		else			out = out c
	}
	return ""
}

function jsubobj(s, key) { return _jbracket(s, key, "{", "}") }
function jgetarr(s, key) { return _jbracket(s, key, "[", "]") }

# jutf8_trunc(s, max) — keep at most max code points (not bytes) of s.
# Falls back to counting bytes when JORD has no entry (invalid input).
function jutf8_trunc(s, max,   out, i, n, c, cnt, b) {
	if (max <= 0) return ""
	out = ""
	cnt = 0
	n = length(s)
	for (i = 1; i <= n; i++) {
		c = substr(s, i, 1)
		b = JORD[c]
		if (b == 0 || b < 128 || b >= 192) {
			if (cnt >= max) break
			cnt++
		}
		out = out c
	}
	return out
}

# jutf8_lower(s) — lowercase common Unicode letters (ASCII, Latin-1,
# Cyrillic, Greek basic) while preserving raw UTF-8 bytes of everything else.
# Used for case-insensitive session search under LC_ALL=C.
function jutf8_lower(s,   out, i, n, c, b, b2, cp) {
	out = ""
	n = length(s)
	i = 1
	while (i <= n) {
		c = substr(s, i, 1)
		b = JORD[c]
		if (b == 0 || b < 128) {
			if (b >= 65 && b <= 90) out = out sprintf("%c", b + 32)
			else out = out c
			i++
			continue
		}
		if (b >= 194 && b <= 223 && i + 1 <= n) {
			b2 = JORD[substr(s, i + 1, 1)]
			if (b2 >= 128 && b2 < 192) {
				cp = (b - 192) * 64 + (b2 - 128)
				if (cp >= 1040 && cp <= 1071) cp += 32          # А-Я -> а-я
				else if (cp == 1025) cp = 1105                  # Ё -> ё
				else if (cp >= 913 && cp <= 937) cp += 32       # Α-Ω -> α-ω
				else if (cp >= 192 && cp <= 214) cp += 32       # À-Ö
				else if (cp >= 216 && cp <= 222) cp += 32       # Ø-Þ
				if (cp < 2048) out = out sprintf("%c%c", 192 + int(cp / 64), 128 + cp % 64)
				else out = out utf8(cp)
				i += 2
				continue
			}
		}
		out = out c
		i++
	}
	return out
}

# jsetraw(s, key, raw) — replace the value of top-level "key" with the raw
# JSON value raws (e.g. "\"escaped\"" for a string or 42 for a number), or
# append `"key":raw` before the closing brace when the key is absent.
function jsetraw(s, key, raw,   i, n, c, ve, depth, instr, esc, b, j, inside, seq) {
	if (_skipcolon(s, key)) {
		i = _skipcolon_i
		n = length(s)
		c = substr(s, i, 1)
		ve = 0
		if (c == "\"") {
			i++
			while (i <= n) {
				c = substr(s, i, 1)
				if (c == "\\") { i += 2; continue }
				if (c == "\"") { ve = i; break }
				i++
			}
			if (!ve) return s
		} else if (c == "{" || c == "[") {
			c = substr(s, i, 1)
			depth = 0; instr = 0; esc = 0
			while (i <= n) {
				c = substr(s, i, 1)
				if (esc) { esc = 0; i++; continue }
				if (instr) {
					if (c == "\\") esc = 1
					else if (c == "\"") instr = 0
					i++; continue
				}
				if (c == "\"") { instr = 1; i++; continue }
				if (c == "{" || c == "[") depth++
				else if (c == "}" || c == "]") {
					depth--
					if (depth == 0) { ve = i; break }
				}
				i++
			}
			if (!ve) return s
		} else {
			ve = i
			while (ve < n) {
				c = substr(s, ve + 1, 1)
				if (c == "," || c == "}" || c == "]" || c ~ /[ \t\r\n]/) break
				ve++
			}
		}
		return substr(s, 1, _skipcolon_i - 1) raw substr(s, ve + 1)
	}
	n = length(s)
	b = 0
	for (i = n; i > 0; i--)
		if (substr(s, i, 1) == "}") { b = i; break }
	if (!b) return s ", \"" key "\":" raw
	j = 1
	while (j < b && substr(s, j, 1) ~ /[ \t\r\n]/) j++
	inside = substr(s, j + 1, b - j - 1)
	gsub(/[ \t\r\n]/, "", inside)
	seq = (inside == "" ? "" : ",")
	return substr(s, 1, b - 1) seq "\"" key "\":" raw substr(s, b)
}

# jtop_pairs(s) — split a top-level JSON object into JTOP_K[1..n] (raw escaped
# key bodies) and JTOP_V[1..n] (raw JSON values), preserving order. Returns n.
function jtop_pairs(s,   i, n, c, nd, ks, key, val, start, depth, instr, esc, op, cl) {
	delete JTOP_K
	delete JTOP_V
	nd = 0
	n = length(s)
	i = 1
	while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
	if (substr(s, i, 1) != "{") return 0
	i++
	while (i <= n) {
		while (i <= n && substr(s, i, 1) ~ /[ \t\r\n,]/) i++
		if (i > n) break
		c = substr(s, i, 1)
		if (c == "}") break
		if (c != "\"") return nd
		ks = i + 1
		i++
		while (i <= n) {
			c = substr(s, i, 1)
			if (c == "\\") { i += 2; continue }
			if (c == "\"") break
			i++
		}
		if (i > n) return nd
		key = substr(s, ks, i - ks)
		i++
		while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
		if (substr(s, i, 1) != ":") return nd
		i++
		while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
		start = i
		c = substr(s, i, 1)
		if (c == "\"") {
			i++
			while (i <= n) {
				c = substr(s, i, 1)
				if (c == "\\") { i += 2; continue }
				if (c == "\"") { i++; break }
				i++
			}
		} else if (c == "{" || c == "[") {
			op = c
			cl = (c == "{" ? "}" : "]")
			depth = 0; instr = 0; esc = 0
			while (i <= n) {
				c = substr(s, i, 1)
				if (instr) {
					if (esc) esc = 0
					else if (c == "\\") esc = 1
					else if (c == "\"") instr = 0
					i++; continue
				}
				if (c == "\"") { instr = 1; i++; continue }
				if (c == op) depth++
				else if (c == cl) {
					depth--
					if (depth == 0) { i++; break }
				}
				i++
			}
		} else {
			while (i <= n) {
				c = substr(s, i, 1)
				if (c == "," || c == "}" || c ~ /[ \t\r\n]/) break
				i++
			}
		}
		val = substr(s, start, i - start)
		if (key != "" && val != "") {
			nd++
			JTOP_K[nd] = key
			JTOP_V[nd] = val
		}
	}
	return nd
}

# jcompact(s) — strip whitespace outside string literals.
function jcompact(s,   out, i, n, c, instr, esc) {
	out = ""
	instr = 0
	esc = 0
	n = length(s)
	for (i = 1; i <= n; i++) {
		c = substr(s, i, 1)
		if (instr) {
			out = out c
			if (esc) esc = 0
			else if (c == "\\") esc = 1
			else if (c == "\"") instr = 0
		} else if (c == "\"") {
			instr = 1
			out = out c
		} else if (c == " " || c == "\t" || c == "\n" || c == "\r") {
			continue
		} else {
			out = out c
		}
	}
	return out
}

# split a JSON array's text into top-level {...} objects -> JO[1..n], return n
function jarr_objs(arr,   i, n, c, depth, instr, esc, start, cnt) {
	cnt = 0
	n = length(arr)
	delete JO
	i = 1
	while (i <= n) {
		c = substr(arr, i, 1)
		if (esc)		{ esc = 0; i++; continue }
		if (instr) {
			if (c == "\\")	esc = 1
			else if (c == "\"") instr = 0
			i++; continue
		}
		if (c == "\"")	{ instr = 1; i++; continue }
		if (c == "{") {
			if (depth == 0) start = i
			depth++
			i++
			continue
		}
		if (c == "}") {
			depth--
			if (depth == 0) { JO[++cnt] = substr(arr, start, i - start + 1) }
			i++
			continue
		}
		i++
	}
	return cnt
}