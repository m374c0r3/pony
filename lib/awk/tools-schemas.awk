# tools-schemas.awk — rebuild tool schemas JSONL from the TSV registry.

BEGIN {
	while ((getline n < ENABLED_FILE) > 0) EN[n] = 1
	close(ENABLED_FILE)
}
($1 in EN) {
	printf "{\"name\":\"%s\",\"description\":\"%s\",\"parameters\":%s}\n", \
		jesc($1), jesc($2), jcompact($3)
}
