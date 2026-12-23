# todos.awk — parse/normalize todowrite input and render todo lists.
# Requires jsonlib.awk as the first -f program.
#
#   -v MODE=set   -v INFILE=args.json -v OUT=normalized.json [-v MAX=n]
#       prints a one-line summary ("N completed, ..."); writes compact JSON array
#   -v MODE=show  -v INFILE=todos.json
#       prints "- [ ] content" lines for the system prompt / /todos
#   -v MODE=count -v INFILE=todos.json
#       prints total count

function status_ok(s) {
	return (s == "pending" || s == "in_progress" || s == "completed" || s == "cancelled")
}

function mark(s) {
	if (s == "completed") return "[x]"
	if (s == "in_progress") return "[~]"
	if (s == "cancelled") return "[-]"
	return "[ ]"
}

function readfile(path,   line, s, first) {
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

BEGIN {
	if (MAX == "") MAX = 100
	MAX += 0
}

END {
	buf = ""
	if (INFILE != "") buf = readfile(INFILE)
	if (MODE == "show") {
		arr = buf
		# allow both a bare array and an object {"todos":[...]}
		t = jgetarr(buf, "todos")
		if (t != "") arr = t
		if (arr == "" || arr == "[]") exit 0
		n = jarr_objs(arr)
		for (i = 1; i <= n; i++) {
			content = jgetstr(JO[i], "content")
			st = jgetstr(JO[i], "status")
			if (content == "") continue
			print "- " mark(st) " " content
		}
		exit 0
	}
	if (MODE == "count") {
		t = jgetarr(buf, "todos")
		if (t != "") arr = t
		else arr = buf
		n = (arr == "" || arr == "[]" ? 0 : jarr_objs(arr))
		print n
		exit 0
	}
	# MODE=set
	arr = jgetarr(buf, "todos")
	if (arr == "") {
		print "todowrite: missing todos array"
		exit 2
	}
	n = 0
	if (arr != "[]") n = jarr_objs(arr)
	out = "["
	cp = 0; ip = 0; pp = 0; xp = 0
	if (n > MAX) {
		print "todowrite: too many todos (max " MAX ")"
		exit 2
	}
	for (i = 1; i <= n; i++) {
		content = jgetstr(JO[i], "content")
		st = jgetstr(JO[i], "status")
		if (st == "") st = "pending"
		if (content == "") {
			print "todowrite: todo " i " has empty content"
			exit 2
		}
		if (!status_ok(st)) {
			print "todowrite: invalid status for todo " i ": " st
			exit 2
		}
		content = jutf8_trunc(content, 500)
		if (i > 1) out = out ","
		out = out "{\"content\":\"" jesc(content) "\",\"status\":\"" st "\"}"
		if (st == "completed") cp++
		else if (st == "in_progress") ip++
		else if (st == "pending") pp++
		else if (st == "cancelled") xp++
	}
	out = out "]"
	if (OUT != "") {
		printf "%s", out > OUT
		close(OUT)
	}
	if (n == 0) print "Todos cleared"
	else printf "%d completed, %d in progress, %d pending, %d cancelled\n", cp, ip, pp, xp
	exit 0
}
