# compact-cut.awk — decide how many leading messages to compact away.

{
	__n++
	L[__n] = $0
	T[__n] = int((length($0) + 4) / 4)
}

END {
	keep = KEEP_TOKENS + 0
	acc = 0
	cut = 0

	for (i = __n; i >= 2; i--) {
		acc += T[i]
		if (acc >= keep) {
			role = jgetstr(L[i], "role")
			if (role == "user" || role == "assistant") { cut = i - 1; break }
		}
	}
	if (cut == 0 && __n > 1) {
		# conversation is smaller than KEEP_TOKENS: cut at the last valid
		# boundary before the final message
		for (i = __n; i >= 2; i--) {
			role = jgetstr(L[i], "role")
			if (role == "user" || role == "assistant") { cut = i - 1; break }
		}
	}
	printf "%d\n", cut
}
