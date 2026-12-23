# tools-schemas.awk — rebuild tool schemas JSONL from the TSV registry.
# Requires jsonlib.awk as the first -f program.
#
# Registry columns: name <TAB> escaped-description <TAB> escaped-parameters
#   -v ENABLED_FILE=file   one enabled tool name per line
# argv[1]                  tool registry TSV
#
# Description/parameters were JSON-escaped at registration time, so the
# output is valid JSON regardless of quotes/newlines in the original text.

BEGIN {
	while ((getline n < ENABLED_FILE) > 0) EN[n] = 1
	close(ENABLED_FILE)
}
($1 in EN) {
	printf "{\"name\":\"%s\",\"description\":\"%s\",\"parameters\":%s}\n", \
		jesc($1), $2, jcompact(junescape($3))
}
