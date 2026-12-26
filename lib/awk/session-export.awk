# session-export.awk — export a session JSONL file as one JSON object.

BEGIN {
	first = 1
	n = 0
	st = ""
	if (STATE_FILE != "") {
		while ((getline line < STATE_FILE) > 0) {
			if (SANITIZE + 0 && line ~ /^export PONY_TITLE=/) line = "export PONY_TITLE='[redacted]'"
			st = st line "\n"
		}
		close(STATE_FILE)
	}
}
{
	if (first) {
		hdr = $0
		if (SANITIZE + 0) {
			hdr = jsetraw(hdr, "title", "\"[redacted]\"")
			hdr = jsetraw(hdr, "cwd", "\"[redacted]\"")
		}
		printf "{\"type\":\"pony-session\",\"version\":1,\"name\":\"%s\",\"meta\":%s,\"state\":\"%s\",\"messages\":[", jesc(NAME), hdr, jesc(st)
		first = 0
		next
	}
	if ($0 == "") next
	if (n++) printf ","
	printf "%s", $0
}
END {
	printf "]}\n"
}
