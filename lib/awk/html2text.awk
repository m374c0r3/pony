# html2text.awk — small HTML-to-text/markdown-ish converter (KISS).
# Strips scripts/styles, converts links, block tags and common entities.
# Reads HTML from stdin and prints readable text.

function utf8_enc(cp) {
	if (cp < 128) return sprintf("%c", cp)
	if (cp < 2048) return sprintf("%c%c", 192 + int(cp / 64), 128 + cp % 64)
	if (cp < 65536) return sprintf("%c%c%c", 224 + int(cp / 4096), 128 + int(cp / 64) % 64, 128 + cp % 64)
	return sprintf("%c%c%c%c", 240 + int(cp / 262144), 128 + int(cp / 4096) % 64, 128 + int(cp / 64) % 64, 128 + cp % 64)
}

function decode_entities(s,   out, i, n, c, k, ent, cp, q, ch, h) {
	out = ""
	n = length(s)
	i = 1
	while (i <= n) {
		c = substr(s, i, 1)
		if (c != "&") { out = out c; i++; continue }
		ent = ""
		k = i + 1
		found = 0
		while (k <= n && k <= i + 12) {
			ch = substr(s, k, 1)
			if (ch == ";") { found = 1; break }
			if (ch == "&" || ch == " " || ch == "\n") break
			ent = ent ch
			k++
		}
		if (found) {
			if (ent == "amp") { out = out "&"; i = k + 1; continue }
			if (ent == "lt") { out = out "<"; i = k + 1; continue }
			if (ent == "gt") { out = out ">"; i = k + 1; continue }
			if (ent == "quot") { out = out "\""; i = k + 1; continue }
			if (ent == "apos" || ent == "#39") { out = out "'"; i = k + 1; continue }
			if (ent == "nbsp") { out = out " "; i = k + 1; continue }
			if (ent ~ /^#[0-9]+$/) {
				cp = substr(ent, 2) + 0
				if (cp > 0 && cp <= 1114111) out = out utf8_enc(cp)
				i = k + 1
				continue
			}
			if (ent ~ /^#x[0-9A-Fa-f]+$/) {
				h = tolower(substr(ent, 3))
				cp = 0
				for (q = 1; q <= length(h); q++) {
					ch = substr(h, q, 1)
					cp = cp * 16 + index("0123456789abcdef", ch) - 1
				}
				if (cp > 0 && cp <= 1114111) out = out utf8_enc(cp)
				i = k + 1
				continue
			}
		}
		out = out c
		i++
	}
	return out
}

function strip_tag_block(s, tag,   low, start, endp, clpos, i, k, out) {
	out = s
	while (1) {
		low = tolower(out)
		start = index(low, "<" tag)
		if (!start) break
		endp = index(substr(out, start), ">")
		if (!endp) break
		endp = start + endp - 1
		clpos = index(substr(low, endp), "</" tag)
		if (!clpos) break
		clpos = endp + clpos - 1
		k = index(substr(out, clpos), ">")
		if (!k) break
		k = clpos + k
		out = substr(out, 1, start - 1) substr(out, k)
	}
	return out
}

function convert_links(s,   out, i, p, tagend, tag, href, a, b, clpos, inner, url, q, low) {
	out = ""
	i = 1
	while (1) {
		p = index(substr(s, i), "<a ")
		if (!p) { out = out substr(s, i); break }
		p = i + p - 1
		out = out substr(s, i, p - i)
		tagend = index(substr(s, p), ">")
		if (!tagend) { out = out substr(s, p); break }
		tagend = p + tagend - 1
		tag = substr(s, p, tagend - p + 1)
		href = ""
		low = tolower(tag)
		a = index(low, " href=")
		if (a) {
			a += 6
			while (a <= length(tag) && substr(tag, a, 1) ~ /[ \t]/) a++
			q = substr(tag, a, 1)
			if (q == "\"" || q == "'") {
				b = index(substr(tag, a + 1), q)
				if (b) href = substr(tag, a + 1, b - 1)
			} else {
				b = index(substr(tag, a), " ")
				if (b) href = substr(tag, a, b - 1)
				else href = substr(tag, a)
			}
		}
		clpos = index(tolower(substr(s, tagend + 1)), "</a>")
		if (!clpos) { out = out substr(s, tagend + 1); break }
		clpos = tagend + clpos
		inner = substr(s, tagend + 1, clpos - tagend - 1)
		gsub(/<[^>]*>/, "", inner)
		inner = decode_entities(inner)
		gsub(/^[ \t]+|[ \t]+$/, "", inner)
		url = decode_entities(href)
		if (inner != "" && url != "" && inner != url)
			out = out "[" inner "](" url ")"
		else if (inner != "")
			out = out inner
		else if (url != "")
			out = out url
		b = index(substr(s, clpos), ">")
		if (!b) { i = length(s) + 1; break }
		i = clpos + b
	}
	return out
}

{
	if (NR > 1) s = s "\n"
	s = s $0
}

END {
	s = strip_tag_block(s, "script")
	s = strip_tag_block(s, "style")
	s = strip_tag_block(s, "noscript")
	s = convert_links(s)
	gsub(/<br[ \t]*\/?>/, "\n", s)
	gsub(/<\/(p|div|li|tr|h[1-6]|section|article|header|footer|table|ul|ol|pre|blockquote)>/, "\n", s)
	gsub(/<li[^>]*>/, "\n- ", s)
	gsub(/<h1[^>]*>/, "\n# ", s)
	gsub(/<h2[^>]*>/, "\n## ", s)
	gsub(/<h3[^>]*>/, "\n### ", s)
	gsub(/<h4[^>]*>/, "\n#### ", s)
	gsub(/<h5[^>]*>/, "\n##### ", s)
	gsub(/<h6[^>]*>/, "\n###### ", s)
	gsub(/<[^>]*>/, "", s)
	s = decode_entities(s)
	gsub(/\r/, "", s)
	n = split(s, lines, "\n")
	out = ""
	blank = 0
	for (i = 1; i <= n; i++) {
		l = lines[i]
		gsub(/[ \t]+/, " ", l)
		gsub(/^ +| +$/, "", l)
		if (l == "") {
			if (out != "" && !blank) { out = out "\n"; blank = 1 }
			continue
		}
		blank = 0
		out = out l "\n"
	}
	printf "%s", out
}
