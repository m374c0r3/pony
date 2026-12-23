# websearch-parse.awk — parse DuckDuckGo HTML/lite result pages.
#
#   -v MAX=N   maximum results (default 5)
#
# Reads HTML from stdin, writes readable results:
#   1. Title
#      URL
#      Snippet
# Supports result__a / result__snippet anchors (html.duckduckgo.com) and
# result-link / result-snippet classes (lite.duckduckgo.com).

function ws_hexval(h,   i, n, c, d, v) {
	v = 0
	n = length(h)
	for (i = 1; i <= n; i++) {
		c = substr(h, i, 1)
		d = index("0123456789", c)
		if (d > 0) { v = v * 16 + d - 1; continue }
		d = index("abcdef", tolower(c))
		if (d > 0) { v = v * 16 + d + 9; continue }
		return -1
	}
	return v
}

function urldecode(s,   out, i, n, c, h, v) {
	out = ""
	n = length(s)
	for (i = 1; i <= n; i++) {
		c = substr(s, i, 1)
		if (c == "+") { out = out " "; continue }
		if (c == "%" && i + 2 <= n) {
			h = substr(s, i + 1, 2)
			if (h ~ /^[0-9A-Fa-f][0-9A-Fa-f]$/) {
				v = ws_hexval(h)
				if (v >= 0) { out = out sprintf("%c", v); i += 2; continue }
			}
		}
		out = out c
	}
	return out
}

function unescape_html(s,   out) {
	out = s
	gsub(/&amp;/, "\\&", out)
	gsub(/&lt;/, "<", out)
	gsub(/&gt;/, ">", out)
	gsub(/&quot;/, "\"", out)
	gsub(/&#39;|&apos;/, "'", out)
	gsub(/&nbsp;/, " ", out)
	return out
}

function strip_tags(s,   out) {
	out = s
	gsub(/<[^>]*>/, "", out)
	out = unescape_html(out)
	gsub(/[ \t\r\n]+/, " ", out)
	gsub(/^ +| +$/, "", out)
	return out
}

function getattr(tag, name,   low, i, p, n, c, j, q, k, val) {
	low = tolower(tag)
	name = tolower(name)
	n = length(low)
	i = 1
	while (1) {
		p = index(substr(low, i), name)
		if (!p) return ""
		p = i + p - 1
		if (p > 1) {
			c = substr(low, p - 1, 1)
			if (c != " " && c != "\t" && c != "\n" && c != "(") { i = p + 1; continue }
		}
		j = p + length(name)
		while (j <= n && substr(low, j, 1) ~ /[ \t\r\n]/) j++
		if (substr(low, j, 1) != "=") { i = p + 1; continue }
		j++
		while (j <= n && substr(low, j, 1) ~ /[ \t\r\n]/) j++
		q = substr(low, j, 1)
		if (q == "\"" || q == "'") {
			j++
			k = index(substr(tag, j), q)
			if (!k) return ""
			return substr(tag, j, k - 1)
		}
		k = j
		while (k <= n && substr(low, k, 1) !~ /[ \t\r\n>]/) k++
		return substr(tag, j, k - j)
	}
}

function clean_url(href,   p, q, u) {
	if (href == "") return ""
	if (substr(href, 1, 2) == "//") href = "https:" href
	p = index(href, "uddg=")
	if (p) {
		q = index(substr(href, p + 5), "&")
		if (q) u = substr(href, p + 5, q - 1)
		else u = substr(href, p + 5)
		return unescape_html(urldecode(u))
	}
	return unescape_html(urldecode(href))
}

BEGIN {
	if (MAX == "") MAX = 5
	MAX += 0
	cur_type = ""
	cur_href = ""
	cur_title = ""
	cur_snip = ""
	nres = 0
	rc = 0
}

{
	if (NR > 1) html = html "\n"
	html = html $0
}

END {
	n = length(html)
	i = 1
	while (i <= n) {
		lt = index(substr(html, i), "<")
		if (!lt) {
			txt = substr(html, i)
			i = n + 1
		} else if (lt > 1) {
			txt = substr(html, i, lt - 1)
			i = i + lt - 1
		} else {
			txt = ""
		}
		if (txt != "" && cur_type != "") {
			if (cur_type == "title") cur_title = cur_title txt
			else if (cur_type == "snippet") cur_snip = cur_snip txt
		}
		if (i > n) break
		gt = index(substr(html, i), ">")
		if (!gt) break
		tag = substr(html, i, gt)
		low = tolower(tag)
		if (substr(low, 1, 2) == "<a" && (length(low) == 2 || substr(low, 3, 1) ~ /[ \t\r\n>]/)) {
			cl = tolower(getattr(tag, "class"))
			if (cl ~ /result__a/ || cl ~ /result-link/ || cl ~ /result__link/) {
				cur_type = "title"
				cur_href = getattr(tag, "href")
				cur_title = ""
			} else if (cl ~ /result__snippet/ || cl ~ /result-snippet/) {
				cur_type = "snippet"
				cur_snip = ""
			} else {
				cur_type = ""
			}
		} else if (substr(low, 1, 4) == "</a>") {
			if (cur_type == "title" && strip_tags(cur_title) != "") {
				nres++
				R_TITLE[nres] = strip_tags(cur_title)
				R_URL[nres] = clean_url(cur_href)
				R_SNIP[nres] = ""
				rc = nres
			} else if (cur_type == "snippet" && strip_tags(cur_snip) != "" && rc > 0) {
				if (R_SNIP[rc] == "") R_SNIP[rc] = strip_tags(cur_snip)
			}
			cur_type = ""
		}
		i = i + gt
	}
	if (nres == 0) {
		print "No search results found. Please try a different query."
		exit 0
	}
	shown = 0
	for (k = 1; k <= nres && shown < MAX; k++) {
		if (R_TITLE[k] == "" && R_URL[k] == "") continue
		shown++
		printf "%d. %s\n   %s\n", shown, R_TITLE[k], R_URL[k]
		if (R_SNIP[k] != "") printf "   %s\n", R_SNIP[k]
	}
	if (shown == 0) print "No search results found. Please try a different query."
}
