# build-request.awk — build a chat/completions (or anthropic messages) request
# body from a JSONL messages file.
# Requires jsonlib.awk as the first -f program.
#
#   -v MODEL=name
#   -v FORMAT=openai|anthropic
#   -v MAX_TOKENS=n        max_tokens cap (0/empty = provider default)
#   -v FORCE_MAX=1         explicit output limit: MAX_TOKENS wins and model
#                          max_tokens/max_completion_tokens params are dropped
#   -v TOOLS_FILE=file     enabled tool schemas, one per line:
#                          {"name":..,"description":..,"parameters":{...}}
#   -v SYS_FILE=file       system prompt text file (read in BEGIN; no env
#                          size limit and no -v backslash mangling)
#   -v PARAMS_FILE=file    merged model/variant parameters object (optional)
#   argv[1]                messages JSONL file (OpenAI message shape)
#
# Output: request JSON on stdout.
#
# Anthropic conversion: assistant.tool_calls[] -> tool_use content blocks,
# role:tool messages -> merged user messages with tool_result blocks,
# system prompt -> top-level "system" param.

function out(o) { printf "%s%s", (EMITTED ? "," : ""), o; EMITTED = 1 }

function flushpend() {
	if (PEND != "") {
		out("{\"role\":\"user\",\"content\":[" PEND "]}")
		PEND = ""
	}
}

# --- multimodal attachment helpers -----------------------------------------
# Media objects in stored messages:
#   {"type":"image","mime":"image/png","path":"/abs/file","name":"x.png"}
# Inline data/url fields are also accepted. For path attachments the shell
# pre-encodes files and writes path<TAB>status<TAB>datafile rows to MEDIA_MAP.

function mread_all(path,   line, s) {
	s = ""
	while ((getline line < path) > 0) s = s line
	close(path)
	return s
}

function mread_text(path,   line, s, first) {
	s = ""
	first = 1
	while ((getline line < path) > 0) {
		if (!first) s = s "\n"
		s = s line
		first = 0
	}
	close(path)
	return s
}

function shdq(s,   r) {
	r = s
	gsub(/\\/, "\\\\", r)
	gsub(/"/, "\\\"", r)
	gsub(/\$/, "\\$", r)
	gsub(/`/, "\\`", r)
	return "\"" r "\""
}

function mdata_path(path,   cmd, line, s) {
	s = ""
	cmd = "base64 < " shdq(path) " 2>/dev/null | tr -d '\\r\\n'"
	while ((cmd | getline line) > 0) s = s line
	close(cmd)
	return s
}

function audio_format(mime) {
	mime = tolower(mime)
	if (mime ~ /mpeg|mp3/) return "mp3"
	if (mime ~ /wav|wave/) return "wav"
	if (mime ~ /ogg/) return "ogg"
	if (mime ~ /flac/) return "flac"
	if (mime ~ /mp4|m4a/) return "m4a"
	sub(/.*\//, "", mime)
	return mime
}

function media_guess_type(mime, typ) {
	if (typ != "") return typ
	mime = tolower(mime)
	if (mime ~ /^image\//) return "image"
	if (mime ~ /^audio\//) return "audio"
	if (mime ~ /^video\//) return "video"
	if (mime == "application/pdf") return "pdf"
	if (mime ~ /^text\//) return "text"
	return "binary"
}

# media_state(o) — resolve one media object; fills M_TYPE/M_MIME/M_NAME/
# M_DATA/M_URL/M_REASON/ST_TEXT. Returns 1 when data/url is available.
function media_state(o,   typ, mime, path, name, data, url, st) {
	typ = tolower(jgetstr(o, "type"))
	mime = tolower(jgetstr(o, "mime"))
	path = jgetstr(o, "path")
	if (path == "") {
		path = jgetstr(o, "uri")
		if (substr(path, 1, 7) == "file://") path = substr(path, 8)
	}
	name = jgetstr(o, "name")
	if (name == "") {
		name = path
		sub(/.*\//, "", name)
	}
	typ = media_guess_type(mime, typ)
	data = jgetstr(o, "data")
	url = jgetstr(o, "url")
	M_TYPE = typ; M_MIME = mime; M_NAME = name
	M_DATA = ""; M_URL = ""; M_REASON = ""; M_TEXTFILE = 0
	ST_TEXT = 0
	if (typ == "text" || mime ~ /^text\//) M_TEXTFILE = 1
	if (data == "") {
		if (path != "") {
			if (path in MSTAT) {
				st = MSTAT[path]
				if (st == "ok") {
					data = mread_all(MDATA[path])
				} else if (st == "text") {
					ST_TEXT = 1
					data = mread_text(MDATA[path])
				} else {
					M_REASON = st
				}
			} else {
				if (M_TEXTFILE) {
					ST_TEXT = 1
					data = mread_text(path)
				} else {
					data = mdata_path(path)
				}
				if (data == "" && !M_TEXTFILE) M_REASON = "missing"
			}
		}
	}
	if (url != "") {
		if (url ~ /^data:/) {
			p = index(url, ",")
			if (p > 0) data = substr(url, p + 1)
			M_URL = ""
		} else {
			M_URL = url
		}
	}
	if (data == "" && M_URL == "" && M_REASON == "" && !ST_TEXT) M_REASON = "missing"
	if (M_REASON != "" && data == "" && M_URL == "") return 0
	M_DATA = data
	M_REASON = ""
	return 1
}

function media_note() {
	return "{\"type\":\"text\",\"text\":\"[media omitted (" jesc(M_REASON) "): " jesc(M_NAME) " (" jesc(M_TYPE) "/" jesc(M_MIME) ")]\"}"
}

function omedia_part(o,   p, data, typ, mime, name) {
	if (!media_state(o)) return media_note()
	typ = M_TYPE; mime = M_MIME; name = M_NAME; data = M_DATA
	if (ST_TEXT || typ == "text" || mime ~ /^text\//) {
		return "{\"type\":\"text\",\"text\":\"File: " jesc(name) "\\n" jesc(data) "\"}"
	}
	if (typ == "image") {
		if (M_URL != "") return "{\"type\":\"image_url\",\"image_url\":{\"url\":\"" jesc(M_URL) "\"}}"
		return "{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:" jesc(mime) ";base64," data "\"}}"
	}
	if (typ == "audio") {
		if (M_URL != "") return "{\"type\":\"audio_url\",\"audio_url\":{\"url\":\"" jesc(M_URL) "\"}}"
		return "{\"type\":\"input_audio\",\"input_audio\":{\"data\":\"" data "\",\"format\":\"" jesc(audio_format(mime)) "\"}}"
	}
	if (typ == "video") {
		if (M_URL != "") return "{\"type\":\"video_url\",\"video_url\":{\"url\":\"" jesc(M_URL) "\"}}"
		return "{\"type\":\"video_url\",\"video_url\":{\"url\":\"data:" jesc(mime) ";base64," data "\"}}"
	}
	if (typ == "pdf") {
		if (M_URL != "") return "{\"type\":\"file\",\"file\":{\"filename\":\"" jesc(name) "\",\"file_data\":\"" jesc(M_URL) "\"}}"
		return "{\"type\":\"file\",\"file\":{\"filename\":\"" jesc(name) "\",\"file_data\":\"data:application/pdf;base64," data "\"}}"
	}
	M_REASON = "unsupported"
	return media_note()
}

function amedia_part(o,   typ, mime, name, data) {
	if (!media_state(o)) return media_note()
	typ = M_TYPE; mime = M_MIME; name = M_NAME; data = M_DATA
	if (ST_TEXT || typ == "text" || mime ~ /^text\//) {
		return "{\"type\":\"text\",\"text\":\"File: " jesc(name) "\\n" jesc(data) "\"}"
	}
	if (typ == "image" && M_URL != "")
		return "{\"type\":\"image\",\"source\":{\"type\":\"url\",\"url\":\"" jesc(M_URL) "\"}}"
	if (typ == "pdf" && M_URL != "")
		return "{\"type\":\"document\",\"source\":{\"type\":\"url\",\"url\":\"" jesc(M_URL) "\"}}"
	if (typ == "image")
		return "{\"type\":\"image\",\"source\":{\"type\":\"base64\",\"media_type\":\"" jesc(mime) "\",\"data\":\"" data "\"}}"
	if (typ == "pdf")
		return "{\"type\":\"document\",\"source\":{\"type\":\"base64\",\"media_type\":\"application/pdf\",\"data\":\"" data "\"}}"
	if (typ == "audio" || typ == "video")
		return "{\"type\":\"" typ "\",\"source\":{\"type\":\"base64\",\"media_type\":\"" jesc(mime) "\",\"data\":\"" data "\"}}"
	M_REASON = "unsupported"
	return media_note()
}

function omedia_array(line,   content, arr, n, i, parts, p) {
	content = jgetstr(line, "content")
	arr = jgetarr(line, "media")
	parts = ""
	if (content != "" || arr == "" || arr == "[]")
		parts = "{\"type\":\"text\",\"text\":\"" jesc(content) "\"}"
	if (arr != "" && arr != "[]") {
		n = jarr_objs(arr)
		for (i = 1; i <= n; i++) {
			p = omedia_part(JO[i])
			if (p != "") {
				if (parts != "") parts = parts ","
				parts = parts p
			}
		}
	}
	if (parts == "") parts = "{\"type\":\"text\",\"text\":\"\"}"
	return "[" parts "]"
}

function amedia_array(line,   content, arr, n, i, parts, p) {
	content = jgetstr(line, "content")
	arr = jgetarr(line, "media")
	parts = ""
	if (content != "")
		parts = "{\"type\":\"text\",\"text\":\"" jesc(content) "\"}"
	if (arr != "" && arr != "[]") {
		n = jarr_objs(arr)
		for (i = 1; i <= n; i++) {
			p = amedia_part(JO[i])
			if (p != "") {
				if (parts != "") parts = parts ","
				parts = parts p
			}
		}
	}
	if (parts == "") parts = "{\"type\":\"text\",\"text\":\"\"}"
	return "[" parts "]"
}

# openai path: stored tool_calls use shorthand {"id","name","arguments"};
# the wire format wants {"id","type":"function","function":{"name","arguments"}}.
function omsg(line,   role, content, ta, n, i, o, id, nm, args, tc, arr, mparts) {
	role = jgetstr(line, "role")
	arr = jgetarr(line, "media")
	if (role != "assistant") {
		if (arr != "" && arr != "[]") {
			if (role == "user") {
				out("{\"role\":\"user\",\"content\":" omedia_array(line) "}")
				return
			}
			if (role == "tool") {
				out("{\"role\":\"tool\",\"tool_call_id\":\"" jesc(jgetstr(line, "tool_call_id")) "\",\"content\":" omedia_array(line) "}")
				return
			}
		}
		out(line)
		return
	}
	ta = jgetarr(line, "tool_calls")
	if (ta == "") { out(line); return }
	content = jgetstr(line, "content")
	mparts = (arr != "" && arr != "[]") ? omedia_array(line) : ""
	n = jarr_objs(ta)
	tc = ""
	for (i = 1; i <= n; i++) {
		o = JO[i]
		id = jgetstr(o, "id")
		nm = jgetstr(o, "name")
		args = jgetstr(o, "arguments")
		if (args == "") args = "{}"
		if (tc != "") tc = tc ","
		tc = tc "{\"id\":\"" jesc(id) "\",\"type\":\"function\",\"function\":{\"name\":\"" jesc(nm) "\",\"arguments\":\"" jesc(args) "\"}}"
	}
	if (mparts != "")
		out("{\"role\":\"assistant\",\"content\":" mparts ",\"tool_calls\":[" tc "]}")
	else
		out("{\"role\":\"assistant\",\"content\":\"" jesc(content) "\",\"tool_calls\":[" tc "]}")
}

function amsg(line,   role, content, ta, n, i, o, blocks, id, nm, args, tr, arr) {
	role = jgetstr(line, "role")
	arr = jgetarr(line, "media")

	if (role == "tool") {
		if (arr != "" && arr != "[]") {
			tr = "{\"type\":\"tool_result\",\"tool_use_id\":\"" jesc(jgetstr(line, "tool_call_id")) \
			     "\",\"content\":" amedia_array(line) "}"
		} else {
			tr = "{\"type\":\"tool_result\",\"tool_use_id\":\"" jesc(jgetstr(line, "tool_call_id")) \
			     "\",\"content\":\"" jesc(jgetstr(line, "content")) "\"}"
		}
		PEND = (PEND == "" ? tr : PEND "," tr)
		return
	}

	flushpend()

	if (role == "user") {
		if (arr != "" && arr != "[]") {
			out("{\"role\":\"user\",\"content\":" amedia_array(line) "}")
		} else {
			content = jgetstr(line, "content")
			out("{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"" jesc(content) "\"}]}")
		}
	} else if (role == "assistant") {
		content = jgetstr(line, "content")
		blocks = ""
		if (content != "") blocks = "{\"type\":\"text\",\"text\":\"" jesc(content) "\"}"
		ta = jgetarr(line, "tool_calls")
		if (ta != "") {
			n = jarr_objs(ta)
			for (i = 1; i <= n; i++) {
				o = JO[i]
				id = jgetstr(o, "id")
				nm = jgetstr(o, "name")
				args = jgetstr(o, "arguments")
				if (args == "") args = "{}"
				if (blocks != "") blocks = blocks ","
				blocks = blocks "{\"type\":\"tool_use\",\"id\":\"" jesc(id) "\",\"name\":\"" jesc(nm) "\",\"input\":" args "}"
			}
		}
		if (blocks == "") blocks = "{\"type\":\"text\",\"text\":\"\"}"
		out("{\"role\":\"assistant\",\"content\":[" blocks "]}")
	} else {
		out(line)
	}
}

BEGIN {
	nt = 0
	if (TOOLS_FILE != "") {
		while ((getline tl < TOOLS_FILE) > 0)
			if (tl ~ /[^ \t]/) TOOL[++nt] = tl
		close(TOOLS_FILE)
	}
	SYS = ""
	if (SYS_FILE != "") {
		_first = 1
		while ((getline sl < SYS_FILE) > 0) {
			if (!_first) SYS = SYS "\n"
			SYS = SYS sl
			_first = 0
		}
		close(SYS_FILE)
	}
	EMITTED = 0
	PEND = ""

	# model/variant parameters (already merged + mapped by model-params.awk)
	PN = 0
	HAS_MAX = 0
	PARAMS = ""
	if (PARAMS_FILE != "") {
		while ((getline pl < PARAMS_FILE) > 0) PARAMS = PARAMS pl
		close(PARAMS_FILE)
	}
	if (MEDIA_MAP != "") {
		while ((getline ml < MEDIA_MAP) > 0) {
			split(ml, mf, "\t")
			if (mf[1] != "") {
				MSTAT[mf[1]] = mf[2]
				MDATA[mf[1]] = mf[3]
			}
		}
		close(MEDIA_MAP)
	}
	if (PARAMS != "") {
		_pn = jtop_pairs(PARAMS)
		for (_i = 1; _i <= _pn; _i++) {
			_k = junescape(JTOP_K[_i])
			if (_k == "model" || _k == "messages" || _k == "stream" || _k == "tools" || _k == "system") continue
			if (FORCE_MAX + 0 && (_k == "max_tokens" || _k == "max_completion_tokens")) continue
			if (_k == "max_tokens") HAS_MAX = 1
			if (_k == "max_completion_tokens") HAS_MAX_COMPLETION = 1
			if (_k == "stream_options") HAS_STREAM_OPTIONS = 1
			PN++
			PK[PN] = _k
			PR[PN] = JTOP_V[_i]
		}
	}

	printf "{\"model\":\"%s\"", jesc(MODEL)
	if (FORMAT == "anthropic") {
		if ((FORCE_MAX + 0) || !HAS_MAX) {
			if ((MAX_TOKENS + 0) > 0) printf ",\"max_tokens\":%d", MAX_TOKENS + 0
		}
		printf ",\"stream\":true"
		if (SYS != "") printf ",\"system\":\"%s\"", jesc(SYS)
	} else {
		if ((MAX_TOKENS + 0) > 0 && (FORCE_MAX + 0 || (!HAS_MAX && !HAS_MAX_COMPLETION)))
			printf ",\"max_tokens\":%d", MAX_TOKENS + 0
		printf ",\"stream\":true"
		# OpenAI-compatible streams omit usage unless requested; keep it
		# overridable through model settings/body via stream_options.
		if (!HAS_STREAM_OPTIONS)
			printf ",\"stream_options\":{\"include_usage\":true}"
	}
	for (_i = 1; _i <= PN; _i++)
		printf ",\"%s\":%s", jesc(PK[_i]), PR[_i]
	printf ",\"messages\":["
	if (FORMAT != "anthropic" && SYS != "")
		out("{\"role\":\"system\",\"content\":\"" jesc(SYS) "\"}")
}

{
	if (FORMAT == "anthropic") amsg($0)
	else omsg($0)
}

END {
	if (FORMAT == "anthropic") flushpend()
	printf "]"
	if (nt > 0) {
		printf ",\"tools\":["
		for (i = 1; i <= nt; i++) {
			tl = TOOL[i]
			nm = jgetstr(tl, "name")
			dsc = jgetstr(tl, "description")
			params = jsubobj(tl, "parameters")
			if (params == "") params = "{}"
			if (i > 1) printf ","
			if (FORMAT == "anthropic")
				printf "{\"name\":\"%s\",\"description\":\"%s\",\"input_schema\":%s}", jesc(nm), jesc(dsc), params
			else
				printf "{\"type\":\"function\",\"function\":{\"name\":\"%s\",\"description\":\"%s\",\"parameters\":%s}}", jesc(nm), jesc(dsc), params
		}
		printf "]"
	}
	printf "}"
}