# tools-schemas.awk — rebuild tool schemas JSONL from the TSV registry.
# Requires jsonlib.awk as the first -f program.
#
# Registry columns: name <TAB> raw-description <TAB> raw-parameters JSON
#   -v ENABLED_FILE=file   one enabled tool name per line
# argv[1]                  tool registry TSV
#
# Descriptions are JSON-escaped here and parameters compacted, so the output
# is always valid single-line JSON.

BEGIN {
	while ((getline n < ENABLED_FILE) > 0) EN[n] = 1
	close(ENABLED_FILE)
}
($1 in EN) {
	printf "{\"name\":\"%s\",\"description\":\"%s\",\"parameters\":%s}\n", \
		jesc($1), jesc($2), jcompact($3)
}
