# toolcall-parse.awk — split one stored tool-call object into per-call files.

BEGIN {}
{
	id = jgetstr($0, "id")
	nm = jgetstr($0, "name")
	if (jgetstrp($0, "arguments")) args = G_VAL
	else args = ""
	if (args == "") args = "{}"
	printf "%s", id > (DIR "/id.txt")
	printf "%s", nm > (DIR "/name.txt")
	printf "%s", args > (DIR "/args.json")
	close(DIR "/id.txt"); close(DIR "/name.txt"); close(DIR "/args.json")
}
