# session-export.awk — export a session JSONL file as one JSON object.
# Requires jsonlib.awk as the first -f program.
#
#   -v NAME=session-name
#   -v SANITIZE=0|1   redact title and cwd when 1
#   argv[1]           session JSONL file
#
# Output:
#   {"type":"pony-session","version":1,"name":"...","meta":{...},
#    "messages":[{...},...]}

BEGIN {
	first = 1
	n = 0
}
{
	if (first) {
		hdr = $0
		if (SANITIZE + 0) {
			hdr = jsetraw(hdr, "title", "\"[redacted]\"")
			hdr = jsetraw(hdr, "cwd", "\"[redacted]\"")
		}
		printf "{\"type\":\"pony-session\",\"version\":1,\"name\":\"%s\",\"meta\":%s,\"messages\":[", jesc(NAME), hdr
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
