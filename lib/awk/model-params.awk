# model-params.awk — merge model settings/body and active variant settings/body
# into one JSON object of request-body parameters.
# Requires jsonlib.awk as the first -f program.
#
#   -v TUNE=path       modeltune.tsv: model<TAB>variant<TAB>kind<TAB>json
#   -v MODEL=name      active model alias
#   -v VARIANT=name    active variant (empty = none)
#   -v FORMAT=openai|anthropic
#
# Order (later overrides earlier): model settings, model body, variant
# settings, variant body. OpenCode-style camelCase setting names are mapped to
# wire names; unknown keys pass through as-is. Supported optional sampling /
# generation parameters: temperature, top_p/topP, top_k/topK, min_p/minP,
# seed, max_tokens/maxTokens/maxOutputTokens, max_completion_tokens/
# maxCompletionTokens (mapped to max_tokens for anthropic), frequencyPenalty,
# presencePenalty, stopSequences, reasoningEffort, reasoningSummary,
# textVerbosity, include, thinking (budgetTokens -> budget_tokens).

function mapkey(k,   f) {
	f = tolower(k)
	# OpenCode-style camelCase options -> wire names
	if (f == "reasoningeffort") return "reasoning_effort"
	if (f == "reasoningsummary") return "reasoning_summary"
	if (f == "textverbosity") return "verbosity"
	if (f == "topp") return "top_p"
	if (f == "topk") return "top_k"
	if (f == "minp") return "min_p"
	if (f == "frequencypenalty") return "frequency_penalty"
	if (f == "presencepenalty") return "presence_penalty"
	if (f == "maxtokens") return "max_tokens"
	if (f == "maxoutputtokens") return "max_tokens"
	if (f == "maxcompletiontokens") return "max_completion_tokens"
	if (f == "stopsequences") return "stop_sequences"
	return k
}

function put(k, v) {
	if (k == "" || k == "model" || k == "messages" || k == "stream" || k == "tools" || k == "system") return
	# Anthropic accepts only max_tokens (not max_completion_tokens)
	if (FORMAT == "anthropic" && k == "max_completion_tokens") k = "max_tokens"
	if (!(k in OUT)) ORDER[++ON] = k
	OUT[k] = v
}

function apply_obj(s, isbody,   n, i, k, v) {
	n = jtop_pairs(s)
	for (i = 1; i <= n; i++) {
		k = junescape(JTOP_K[i])
		v = JTOP_V[i]
		if (isbody) {
			put(k, v)
		} else {
			k = mapkey(k)
			if (k == "thinking") gsub(/"budgetTokens"[ \t]*:/, "\"budget_tokens\":", v)
			put(k, v)
		}
	}
}

BEGIN {
	nl = 0
	while ((getline line < TUNE) > 0) {
		nl++
		L[nl] = line
	}
	close(TUNE)

	ON = 0
	# pass 1: model settings, pass 2: model body,
	# pass 3: variant settings, pass 4: variant body
	for (pass = 1; pass <= 4; pass++) {
		for (i = 1; i <= nl; i++) {
			nf = split(L[i], f, "\t")
			if (nf < 4) continue
			if (f[1] != MODEL) continue
			if (pass <= 2) {
				if (f[2] != "-") continue
				kind = (pass == 1 ? "settings" : "body")
			} else {
				if (VARIANT == "" || f[2] != VARIANT) continue
				kind = (pass == 3 ? "settings" : "body")
			}
			if (f[3] != kind) continue
			apply_obj(f[4], (kind == "body"))
		}
	}

	printf "{"
	for (i = 1; i <= ON; i++) {
		if (i > 1) printf ","
		printf "\"%s\":%s", jesc(ORDER[i]), OUT[ORDER[i]]
	}
	printf "}\n"
}
