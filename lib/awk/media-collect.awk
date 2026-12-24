# media-collect.awk — list media attachments referenced by messages JSONL.
# Requires jsonlib.awk as the first -f program.
#
# Output: one TSV row per path-bearing attachment:
#   type <TAB> mime <TAB> name <TAB> path

BEGIN { FS = "\t" }

{
	arr = jgetarr($0, "media")
	if (arr == "" || arr == "[]") next
	n = jarr_objs(arr)
	for (i = 1; i <= n; i++) {
		o = JO[i]
		path = jgetstr(o, "path")
		if (path == "" || seen[path]++) continue
		typ = jgetstr(o, "type")
		mime = jgetstr(o, "mime")
		name = jgetstr(o, "name")
		if (name == "") {
			name = path
			sub(/.*\//, "", name)
		}
		gsub(/[\t\r\n]/, " ", typ)
		gsub(/[\t\r\n]/, " ", mime)
		gsub(/[\t\r\n]/, " ", name)
		gsub(/[\t\r\n]/, " ", path)
		printf "%s\t%s\t%s\t%s\n", typ, mime, name, path
	}
}
