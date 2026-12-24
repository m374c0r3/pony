# registry.sh — named providers and models (opencode-style profiles).
#
# provider_register NAME KIND BASE_URL [API_KEY] [TIMEOUT_SEC] [COMMENT]
#   KIND: openai | anthropic | mock
#   COMMENT: optional note shown in lists/tools (never contains the API key)
#   Defines a named endpoint usable as `--provider NAME` or PONY_PROVIDER.
#
# model_register NAME PROVIDER WIRE_ID CONTEXT_LIMIT OUTPUT_LIMIT [COMMENT]
#   NAME is the alias used in --model / PONY_MODEL; WIRE_ID (optional) is
#   what gets sent to the API (e.g. one shared model id for several context
#   variants); CONTEXT_LIMIT drives auto-compaction; OUTPUT_LIMIT is metadata;
#   COMMENT is an optional note shown in lists/tools (never secrets).
#
# Both are ordinary shell functions, so they work anywhere a config file is
# sourced (pony.conf, included profiles, -c FILE, project config, ...).
# Registering the same name again replaces the previous entry (last wins),
# which is what config layering (global -> project -> -c) relies on.

provider_register() {
	_pr_note=${6:-}
	case "$_pr_note" in
		*"$PN_TAB"* | *"$PN_NL"* | *"$PN_CR"*) _pr_note=$(printf '%s' "$_pr_note" | tr '\t\n\r' '   ') ;;
	esac
	pn_reg_remove "$PN_TMP/provreg" "$1"
	printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$1" "$2" "${3:-}" "${4:-}" "${5:-0}" "$_pr_note" >> "$PN_TMP/provreg"
}

model_register() {
	_mr_note=${6:-}
	case "$_mr_note" in
		*"$PN_TAB"* | *"$PN_NL"* | *"$PN_CR"*) _mr_note=$(printf '%s' "$_mr_note" | tr '\t\n\r' '   ') ;;
	esac
	pn_reg_remove "$PN_TMP/modelreg" "$1"
	printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$1" "${2:-}" "${3:-}" "${4:-0}" "${5:-0}" "$_mr_note" >> "$PN_TMP/modelreg"
	if [ "$#" -ge 7 ] && [ -n "${7:-}" ]; then
		model_modalities "$1" "$7" "${8:-text}" || return 1
	fi
}

# ---------------------------------------------------------------------------
# model modalities (opencode-style capabilities.input/output)
#
#   model_modalities MODEL INPUTS [OUTPUTS]
#   model_capabilities MODEL INPUTS [OUTPUTS]     (alias)
#
# INPUTS/OUTPUTS are comma- or space-separated modalities: text, image,
# audio, video, pdf (or concrete MIME types such as image/png). Models without
# an explicit entry use PONY_MODEL_INPUT_MODALITIES (default text,image) and
# PONY_MODEL_OUTPUT_MODALITIES (default text).

_model_modality_norm() {
	LC_ALL=C awk -v s="$1" 'BEGIN {
		n = split(tolower(s), a, /[, \t]+/)
		out = ""
		bad = 0
		for (i = 1; i <= n; i++) {
			t = a[i]
			if (t == "") continue
			if (t == "application/pdf") t = "pdf"
			if (t == "image/*") t = "image"
			if (t == "audio/*") t = "audio"
			if (t == "video/*") t = "video"
			if (t == "text/*") t = "text"
			if (!(t == "text" || t == "image" || t == "audio" || t == "video" || t == "pdf" ||
				t ~ /^[a-z0-9.+-]+\/[a-z0-9.*+-]+$/)) {
				bad = 1
				continue
			}
			if (index("," out ",", "," t ",") == 0) out = out (out == "" ? "" : ",") t
		}
		print out
		exit bad
	}'
}

_model_modality_json_list() {
	_mmjl_obj=$1
	_mmjl_key=$2
	_mmjl_file="$PN_TMP/modalities.json.tmp"
	printf '%s' "$_mmjl_obj" > "$_mmjl_file" 2>/dev/null || return 1
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/json-array-strings.awk" \
		-v KEY="$_mmjl_key" -v INFILE="$_mmjl_file" 2>/dev/null | paste -sd, -
	_mmjl_rc=$?
	rm -f "$_mmjl_file" 2>/dev/null || :
	return "$_mmjl_rc"
}

model_modalities() {
	_mm_name=${1:-}
	_mm_in=${2:-}
	if [ -z "$_mm_name" ]; then
		pn_warn "model_modalities: model name required"
		return 1
	fi
	if [ -z "$_mm_in" ]; then
		pn_warn "model_modalities: input modalities required"
		return 1
	fi
	case "$_mm_in" in
		\{*)
			# opencode-style capabilities object:
			#   {"input":["text","image"],"output":["text"]}
			_mm_in_raw=$(_model_modality_json_list "$_mm_in" input)
			;;
		*) _mm_in_raw=$_mm_in ;;
	esac
	case "${3:-}" in
		'')
			if [ "${_mm_in#\{}" != "$_mm_in" ]; then
				_mm_out_raw=$(_model_modality_json_list "$_mm_in" output)
			else
				_mm_out_raw=text
			fi
			;;
		\{*) _mm_out_raw=$(_model_modality_json_list "$3" output) ;;
		*) _mm_out_raw=$3 ;;
	esac
	_mm_in_norm=$(_model_modality_norm "$_mm_in_raw" 2>/dev/null) || _mm_in_norm=""
	_mm_out_norm=$(_model_modality_norm "$_mm_out_raw" 2>/dev/null) || _mm_out_norm=""
	[ -n "$_mm_out_norm" ] || _mm_out_norm=text
	if [ -z "$_mm_in_norm" ] || [ -z "$_mm_out_norm" ]; then
		pn_warn "model_modalities: empty or invalid modality list"
		return 1
	fi
	pn_reg_remove "$PN_TMP/modalities.tsv" "$_mm_name"
	printf '%s\t%s\t%s\n' "$_mm_name" "$_mm_in_norm" "$_mm_out_norm" >> "$PN_TMP/modalities.tsv"
	return 0
}

model_capabilities() { model_modalities "$@"; }

model_modalities_input() {
	_mmi_model=${1:-}
	if [ -n "$_mmi_model" ] && pn_reg_row "$PN_TMP/modalities.tsv" "$_mmi_model"; then
		pn_tsv_col "$PN_REG_ROW" 2
		printf '%s' "$PN_TSV_VAL"
		return 0
	fi
	_mmi_raw=${PONY_MODEL_INPUT_MODALITIES:-text,image}
	case "$_mmi_raw" in
		text,image) printf 'text,image'; return 0 ;;
	esac
	if _mmi_norm=$(_model_modality_norm "$_mmi_raw" 2>/dev/null) && [ -n "$_mmi_norm" ]; then
		printf '%s' "$_mmi_norm"
	else
		printf '%s' "$_mmi_raw"
	fi
}

# model_supports_media MODEL TYPE MIME — true when TYPE/MIME is allowed.
model_supports_media() {
	_msm_allowed=$(model_modalities_input "${1:-}")
	[ -n "$_msm_allowed" ] || return 1
	LC_ALL=C awk -v allowed="$_msm_allowed" -v typ="${2:-}" -v mime="${3:-}" 'BEGIN {
		typ = tolower(typ); mime = tolower(mime)
		if (typ == "text") exit 0
		n = split(tolower(allowed), a, /[, \t]+/)
		for (i = 1; i <= n; i++) {
			t = a[i]
			if (t == typ || t == mime || t == typ "/*") exit 0
			if (typ == "pdf" && (t == "pdf" || t == "application/pdf")) exit 0
			if (typ == "pdf" && mime == "application/pdf" && (t == "pdf" || t == "application/pdf")) exit 0
		}
		exit 1
	}'
}

# config_apply_provider NAME — resolve a provider name (profile or protocol)
# and set PONY_PROVIDER / PONY_API_BASE / PONY_API_KEY / timeout.
config_apply_provider() {
	_cp_name=$1
	_cp_kind=""
	_cp_base=""
	_cp_key=""
	_cp_tmo=0
	if pn_reg_row "$PN_TMP/provreg" "$_cp_name"; then
		pn_tsv_col "$PN_REG_ROW" 2; _cp_kind=$PN_TSV_VAL
		pn_tsv_col "$PN_REG_ROW" 3; _cp_base=$PN_TSV_VAL
		pn_tsv_col "$PN_REG_ROW" 4; _cp_key=$PN_TSV_VAL
		pn_tsv_col "$PN_REG_ROW" 5; _cp_tmo=$PN_TSV_VAL
	else
		case "$_cp_name" in
			openai | anthropic | mock) _cp_kind=$_cp_name ;;
			*) return 1 ;;
		esac
	fi
	case "$_cp_kind" in
		openai | anthropic | mock) ;;
		*) return 1 ;;
	esac
	PN_PROVIDER_KIND=$_cp_kind
	PONY_PROVIDER=$_cp_name
	PONY_API_BASE=$_cp_base
	PONY_API_KEY=$_cp_key
	if [ "${PN_CFG_TIMEOUT:-0}" -gt 0 ] 2>/dev/null; then
		PONY_REQUEST_TIMEOUT=$PN_CFG_TIMEOUT
	else
		PONY_REQUEST_TIMEOUT=${_cp_tmo:-0}
	fi
	return 0
}

# config_apply_model NAME — set model alias + its registry metadata.
# Sets PN_MODEL_WIRE / PN_MODEL_CTX / PN_MODEL_OUT / PN_MODEL_PROVIDER.
config_apply_model() {
	_cm_name=$1
	_cm_var=""
	case "$_cm_name" in
		*'#'*)
			_cm_var=${_cm_name#*#}
			_cm_name=${_cm_name%%#*}
			;;
	esac
	PN_MODEL_PROVIDER=""
	_cm_wire=""
	_cm_ctx=0
	_cm_out=0
	if pn_reg_row "$PN_TMP/modelreg" "$_cm_name"; then
		pn_tsv_col "$PN_REG_ROW" 2; PN_MODEL_PROVIDER=$PN_TSV_VAL
		pn_tsv_col "$PN_REG_ROW" 3; _cm_wire=$PN_TSV_VAL
		pn_tsv_col "$PN_REG_ROW" 4; _cm_ctx=$PN_TSV_VAL
		pn_tsv_col "$PN_REG_ROW" 5; _cm_out=$PN_TSV_VAL
	fi
	PONY_MODEL=$_cm_name
	PN_MODEL_WIRE=${_cm_wire:-$PONY_MODEL}
	_cm_ctx_fb=${PN_MODEL_CONTEXT_CFG:-${PONY_MODEL_CONTEXT:-0}}
	_cm_out_fb=${PN_MODEL_OUTPUT_CFG:-${PONY_MODEL_OUTPUT:-0}}
	case "${_cm_ctx:-0}" in '' | 0) _cm_ctx=$_cm_ctx_fb ;; esac
	case "${_cm_out:-0}" in '' | 0) _cm_out=$_cm_out_fb ;; esac
	PN_MODEL_CTX=${_cm_ctx:-0}
	PN_MODEL_OUT=${_cm_out:-0}
	PONY_MODEL_WIRE=$PN_MODEL_WIRE
	PONY_MODEL_CONTEXT=$PN_MODEL_CTX
	PONY_MODEL_OUTPUT=$PN_MODEL_OUT
	[ -n "$_cm_var" ] && PONY_VARIANT=$_cm_var
	return 0
}

# config_resolve — startup pass: bind model -> provider, resolve the provider
# profile, then re-apply explicit base/key overrides (from config/env/CLI).
config_resolve() {
	PN_CFG_BASE=${PN_CLI_API_BASE:-$PONY_API_BASE}
	PN_CFG_KEY=${PN_CLI_API_KEY:-$PONY_API_KEY}
	PN_CFG_TIMEOUT=${PONY_REQUEST_TIMEOUT:-0}

	config_apply_model "$PONY_MODEL"
	if [ -n "${PN_CLI_PROVIDER:-}" ]; then
		config_apply_provider "$PN_CLI_PROVIDER" || \
			pn_die "unknown provider: $PN_CLI_PROVIDER"
	elif [ -n "$PN_MODEL_PROVIDER" ]; then
		config_apply_provider "$PN_MODEL_PROVIDER" || \
			pn_die "unknown provider for model $PONY_MODEL: $PN_MODEL_PROVIDER"
	else
		config_apply_provider "$PONY_PROVIDER" || \
			pn_die "unknown provider: $PONY_PROVIDER (use provider_register or openai|anthropic|mock)"
	fi

	[ -n "$PN_CFG_BASE" ] && PONY_API_BASE=$PN_CFG_BASE
	[ -n "$PN_CFG_KEY" ] && PONY_API_KEY=$PN_CFG_KEY

	# variant precedence: CLI --variant > model#variant selector > PONY_VARIANT
	if [ -n "${PN_CLI_VARIANT:-}" ]; then
		PONY_VARIANT=$PN_CLI_VARIANT
	fi
	if [ -n "${PONY_VARIANT:-}" ] && ! model_has_variant "${PONY_MODEL:-}" "$PONY_VARIANT"; then
		pn_die "unknown variant: $PONY_VARIANT for model $PONY_MODEL"
	fi
	return 0
}

# config_apply_cli_selection — re-apply explicit CLI model/provider/variant
# overrides after session resume restored saved metadata. CLI flags win over
# session metadata (as documented in config/pony.conf), and the effective
# variant is validated for the effective model in every mode.
config_apply_cli_selection() {
	_acs_clear_variant=0
	if [ -n "${PN_CLI_MODEL:-}" ]; then
		case "$PN_CLI_MODEL" in
			*'#'*) ;;
			*)
				if [ "${PN_CLI_MODEL%%#*}" != "${PONY_MODEL:-}" ]; then
					_acs_clear_variant=1
					PONY_VARIANT=""
				fi
				;;
		esac
		config_apply_model "$PN_CLI_MODEL" || return 1
		if [ "$_acs_clear_variant" = 1 ] && [ -z "${PN_CLI_VARIANT:-}" ] && \
			[ -z "${PONY_VARIANT:-}" ]; then
			_acs_fv=$(config_first_variant "$PONY_MODEL" 2>/dev/null) || _acs_fv=""
			[ -n "$_acs_fv" ] && PONY_VARIANT=$_acs_fv
		fi
	fi
	if [ -n "${PN_CLI_PROVIDER:-}" ]; then
		config_apply_provider "$PN_CLI_PROVIDER" || \
			pn_die "unknown provider: $PN_CLI_PROVIDER"
	elif [ -n "${PN_CLI_MODEL:-}" ] && [ -n "$PN_MODEL_PROVIDER" ]; then
		config_apply_provider "$PN_MODEL_PROVIDER" || \
			pn_die "unknown provider for model $PONY_MODEL: $PN_MODEL_PROVIDER"
	fi
	if [ -n "${PN_CLI_VARIANT:-}" ]; then
		PONY_VARIANT=$PN_CLI_VARIANT
	fi
	[ -n "${PN_CFG_BASE:-}" ] && PONY_API_BASE=$PN_CFG_BASE
	[ -n "${PN_CFG_KEY:-}" ] && PONY_API_KEY=$PN_CFG_KEY
	if [ -n "${PONY_VARIANT:-}" ] && ! model_has_variant "${PONY_MODEL:-}" "$PONY_VARIANT"; then
		pn_die "unknown variant: $PONY_VARIANT for model $PONY_MODEL"
	fi
	return 0
}

# _models_sorted — model registry rows sorted by model name; list and index
# selection both use this exact order.
_models_sorted() {
	[ -f "$PN_TMP/modelreg" ] || return 0
	LC_ALL=C sort -f -t "$PN_TAB" -k1,1 "$PN_TMP/modelreg" 2>/dev/null
}

# config_model_by_index N / config_provider_by_index N — resolve the N-th
# entry as shown by config_list_models / config_list_providers (1-based).
config_model_by_index() {
	case "${1:-}" in '' | *[!0-9]*) return 1 ;; esac
	[ -f "$PN_TMP/modelreg" ] || return 1
	_models_sorted | LC_ALL=C awk -F "$PN_TAB" -v n="$1" 'NR == n { print $1; found = 1; exit } END { exit !found }'
}

config_provider_by_index() {
	case "${1:-}" in '' | *[!0-9]*) return 1 ;; esac
	_n=0
	if [ -f "$PN_TMP/provreg" ]; then
		while IFS="$PN_TAB" read -r _pn _rest; do
			[ -n "$_pn" ] || continue
			_n=$((_n + 1))
			if [ "$_n" -eq "$1" ]; then
				printf '%s' "$_pn"
				return 0
			fi
		done < "$PN_TMP/provreg"
	fi
	for _pn in openai anthropic mock; do
		_n=$((_n + 1))
		if [ "$_n" -eq "$1" ]; then
			printf '%s' "$_pn"
			return 0
		fi
	done
	return 1
}

# config_first_model — first registered model (sorted list order).
config_first_model() {
	[ -s "$PN_TMP/modelreg" ] || return 1
	_models_sorted | LC_ALL=C awk -F "$PN_TAB" 'NR == 1 { print $1; found = 1; exit } END { exit !found }'
}

# config_first_variant MODEL — first variant in sorted variant order (standard
# effort variants first; shell-only fast path avoids spawning awk at startup).
config_first_variant() {
	_cfv_model=${1:-$PONY_MODEL}
	[ -f "$PN_TMP/modeltune.tsv" ] || return 1
	_cfv_best=""
	_cfv_rank=99
	_cfv_custom=0
	while IFS="$PN_TAB" read -r _cfv_m _cfv_v _cfv_k _cfv_j || [ -n "$_cfv_m" ]; do
		[ "$_cfv_m" = "$_cfv_model" ] || continue
		case "$_cfv_v" in "" | -) continue ;; esac
		case "$_cfv_v" in
			low) _cfv_r=1 ;;
			medium) _cfv_r=2 ;;
			high) _cfv_r=3 ;;
			xhigh) _cfv_r=4 ;;
			off) _cfv_r=5 ;;
			*) _cfv_r=10 ;;
		esac
		if [ "$_cfv_r" -lt "$_cfv_rank" ]; then
			_cfv_rank=$_cfv_r
			_cfv_best=$_cfv_v
		fi
		[ "$_cfv_r" -eq 10 ] && _cfv_custom=1
	done < "$PN_TMP/modeltune.tsv"
	if [ "$_cfv_rank" -lt 10 ]; then
		printf '%s' "$_cfv_best"
		return 0
	fi
	[ "$_cfv_custom" = 1 ] || return 1
	_cfv_out=$(model_variant_ids "$_cfv_model" | LC_ALL=C awk 'NR == 1 { print; found = 1; exit } END { exit !found }') || return 1
	[ -n "$_cfv_out" ] || return 1
	printf '%s' "$_cfv_out"
}

# config_prepare_new_session — defaults for a freshly created session:
# first registered model when no explicit model was configured (still the
# built-in default) and the first variant when the model defines variants.
config_prepare_new_session() {
	if [ "${PONY_MODEL:-gpt-4o-mini}" = "gpt-4o-mini" ] && [ -s "$PN_TMP/modelreg" ]; then
		if ! pn_reg_row "$PN_TMP/modelreg" "gpt-4o-mini"; then
			_cpn_model=$(config_first_model 2>/dev/null) || _cpn_model=""
			if [ -n "$_cpn_model" ]; then
				config_apply_model "$_cpn_model" 2>/dev/null || :
				if [ -n "${PN_MODEL_PROVIDER:-}" ] && command -v config_apply_provider >/dev/null 2>&1; then
					config_apply_provider "$PN_MODEL_PROVIDER" 2>/dev/null || :
				fi
			fi
		fi
	fi
	if [ -z "${PONY_VARIANT:-}" ]; then
		_cpn_var=$(config_first_variant "$PONY_MODEL" 2>/dev/null) || _cpn_var=""
		[ -n "$_cpn_var" ] && PONY_VARIANT=$_cpn_var
	fi
	pn_export_pony_env
	return 0
}

# _sync_session_meta — persist runtime switches when session support is loaded.
_sync_session_meta() {
	command -v session_sync_runtime_meta >/dev/null 2>&1 && session_sync_runtime_meta || :
	return 0
}

# config_switch_model NAME_OR_INDEX — runtime /model switch (also switches
# provider when the registered model belongs to another profile). A numeric
# argument selects the N-th entry from /models when such an index exists.
config_switch_model() {
	case "${1:-}" in
		'' | *[!0-9]*) ;;
		*)
			if _cm_idx=$(config_model_by_index "$1"); then
				set -- "$_cm_idx"
			fi
			;;
	esac
	_cm_req=$1
	PONY_VARIANT=""
	config_apply_model "$1"
	if [ -n "$PN_MODEL_PROVIDER" ]; then
		config_apply_provider "$PN_MODEL_PROVIDER" || {
			pn_warn "unknown provider for model $1: $PN_MODEL_PROVIDER"
			return 1
		}
	fi
	if [ -n "${PONY_VARIANT:-}" ] && ! model_has_variant "$PONY_MODEL" "$PONY_VARIANT"; then
		pn_warn "unknown variant: $PONY_VARIANT for model $PONY_MODEL"
		PONY_VARIANT=""
		return 1
	fi
	PN_RT_MODEL_SET=1
	PN_RT_PROVIDER_SET=""
	PN_RT_VARIANT_SET=""
	_sync_session_meta
	pn_export_pony_env
	return 0
}

# config_switch_provider NAME_OR_INDEX — runtime /provider switch. A numeric
# argument selects the N-th entry from /providers when such an index exists.
config_switch_provider() {
	case "${1:-}" in
		'' | *[!0-9]*) ;;
		*)
			if _cp_idx=$(config_provider_by_index "$1"); then
				set -- "$_cp_idx"
			fi
			;;
	esac
	config_apply_provider "$1" || {
		pn_warn "unknown provider: $1"
		return 1
	}
	PN_RT_PROVIDER_SET=1
	_sync_session_meta
	pn_export_pony_env
	return 0
}


# ---------------------------------------------------------------------------
# model parameters and variants (opencode-style settings/body/variants)
#
#   model_settings MODEL '{"temperature":0.2,"reasoningEffort":"medium"}'
#   model_body     MODEL '{"store":false}'
#   model_variant  MODEL VAR '{"reasoningEffort":"high"}'
#   model_variant_body MODEL VAR '{"some":"value"}'
#
# Later variant values override model values. Settings keys are mapped to
# wire names (reasoningEffort -> reasoning_effort, topP -> top_p, ...);
# body objects are merged as-is. Use MODEL#VAR (or --variant VAR) to select.

_model_tune_set() {
	_mt_model=$1
	_mt_var=$2
	_mt_kind=$3
	_mt_json=$4
	case "$_mt_kind" in
		settings | body) ;;
		*) pn_warn "model tune: bad kind: $_mt_kind"; return 1 ;;
	esac
	case "$_mt_json" in
		*"$PN_NL"* | *"$PN_TAB"*) _mt_json=$(printf '%s' "$_mt_json" | json_compact 2>/dev/null) ;;
	esac
	[ -n "$_mt_json" ] || _mt_json='{}'
	# Append-only registry: readers apply rows in order (last registration
	# wins), so no per-call rewrite/awk process is needed during startup.
	printf '%s\t%s\t%s\t%s\n' "$_mt_model" "$_mt_var" "$_mt_kind" "$_mt_json" \
		>> "$PN_TMP/modeltune.tsv"
}

model_settings() {
	[ -n "${1:-}" ] || { pn_warn "model_settings: model name required"; return 1; }
	_mj=${2:-}
	[ -n "$_mj" ] || _mj='{}'
	_model_tune_set "$1" "-" settings "$_mj"
}

model_body() {
	[ -n "${1:-}" ] || { pn_warn "model_body: model name required"; return 1; }
	_mj=${2:-}
	[ -n "$_mj" ] || _mj='{}'
	_model_tune_set "$1" "-" body "$_mj"
}

model_variant() {
	[ -n "${1:-}" ] || { pn_warn "model_variant: model name required"; return 1; }
	case "${2:-}" in
		"" | - | *[!A-Za-z0-9._-]*)
			pn_warn "model_variant: invalid variant id: ${2:-}"
			return 1
			;;
	esac
	_mj=${3:-}
	[ -n "$_mj" ] || _mj='{}'
	_model_tune_set "$1" "$2" settings "$_mj"
}

model_variant_body() {
	[ -n "${1:-}" ] || { pn_warn "model_variant_body: model name required"; return 1; }
	case "${2:-}" in
		"" | - | *[!A-Za-z0-9._-]*)
			pn_warn "model_variant_body: invalid variant id: ${2:-}"
			return 1
			;;
	esac
	_mj=${3:-}
	[ -n "$_mj" ] || _mj='{}'
	_model_tune_set "$1" "$2" body "$_mj"
}

# model_variant_effort MODEL — register the standard reasoning variants:
# low, medium, high, xhigh and off (reasoningEffort none).
model_variant_effort() {
	_mve_model=$1
	[ -n "$_mve_model" ] || { pn_warn "model_variant_effort: model name required"; return 1; }
	model_variant "$_mve_model" low    '{"reasoningEffort":"low"}'    || return 1
	model_variant "$_mve_model" medium '{"reasoningEffort":"medium"}' || return 1
	model_variant "$_mve_model" high   '{"reasoningEffort":"high"}'   || return 1
	model_variant "$_mve_model" xhigh  '{"reasoningEffort":"xhigh"}'  || return 1
	model_variant "$_mve_model" off    '{"reasoningEffort":"none"}'   || return 1
}

# model_variant_ids MODEL — variant ids for MODEL (may be empty). Standard
# effort variants come first in reasoning order (low, medium, high, xhigh,
# off); any other variants follow alphabetically.
model_variant_ids() {
	[ -f "$PN_TMP/modeltune.tsv" ] || return 0
	LC_ALL=C awk -F "$PN_TAB" -v m="${1:-}" '
		function rank(v) {
			if (v == "low") return 1
			if (v == "medium") return 2
			if (v == "high") return 3
			if (v == "xhigh") return 4
			if (v == "off") return 5
			return 10
		}
		$1 == m && $2 != "-" && !seen[$2]++ {
			n++
			val[n] = $2
			rk[n] = rank($2)
		}
		END {
			for (i = 1; i <= n; i++)
				for (j = i + 1; j <= n; j++) {
					a = tolower(val[i]); b = tolower(val[j])
					if (rk[j] < rk[i] || (rk[j] == rk[i] && b < a)) {
						t = val[i]; val[i] = val[j]; val[j] = t
						t = rk[i]; rk[i] = rk[j]; rk[j] = t
					}
				}
			for (i = 1; i <= n; i++) print val[i]
		}
	' "$PN_TMP/modeltune.tsv" 2>/dev/null
}

# model_has_variant MODEL VARIANT (pure shell; hot on startup/resume)
model_has_variant() {
	[ -f "$PN_TMP/modeltune.tsv" ] || return 1
	_mhv_m=$1
	_mhv_v=$2
	while IFS="$PN_TAB" read -r _mhv_1 _mhv_2 _mhv_rest || [ -n "$_mhv_1" ]; do
		[ "$_mhv_1" = "$_mhv_m" ] && [ "$_mhv_2" = "$_mhv_v" ] && return 0
	done < "$PN_TMP/modeltune.tsv"
	return 1
}

# model_params_write OUTFILE — write merged wire-ready params JSON for the
# active model/variant to OUTFILE ("{}" when none).
model_params_write() {
	_mpw_out=$1
	if [ ! -s "$PN_TMP/modeltune.tsv" ]; then
		printf '{}\n' > "$_mpw_out"
		return 0
	fi
	case "${PN_PROVIDER_KIND:-${PONY_PROVIDER:-openai}}" in
		anthropic) _mpw_format=anthropic ;;
		*) _mpw_format=openai ;;
	esac
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/model-params.awk" \
		-v TUNE="$PN_TMP/modeltune.tsv" \
		-v MODEL="${PONY_MODEL:-}" \
		-v VARIANT="${PONY_VARIANT:-}" \
		-v FORMAT="$_mpw_format" \
		> "$_mpw_out"
}

# config_variant_by_index N — N-th variant in the sorted variant list.
config_variant_by_index() {
	case "${1:-}" in '' | *[!0-9]* | 0) return 1 ;; esac
	_vb_name=$(model_variant_ids "${PONY_MODEL:-}" | LC_ALL=C awk -v n="$1" 'NR == n { print; found = 1; exit } END { exit !found }')
	[ -n "$_vb_name" ] || return 1
	printf '%s' "$_vb_name"
}

# config_list_variants — numbered sorted variants for the current model.
config_list_variants() {
	_vl_n=0
	_vl_ids=$(model_variant_ids "${PONY_MODEL:-}")
	if [ -z "$_vl_ids" ]; then
		printf '(no variants for %s)\n' "${PONY_MODEL:-?}"
		return 0
	fi
	printf '%s\n' "$_vl_ids" | while IFS= read -r _vl_id; do
		[ -n "$_vl_id" ] || continue
		_vl_n=$((_vl_n + 1))
		printf '%d | %s\n' "$_vl_n" "$_vl_id"
	done
}

# config_switch_variant NAME_OR_INDEX_OR_off — select a variant at runtime.
config_switch_variant() {
	_vs_arg=${1:-}
	if [ -z "$_vs_arg" ]; then
		printf '%s\n' "${PONY_VARIANT:-(none)}"
		return 0
	fi
	if model_has_variant "${PONY_MODEL:-}" "$_vs_arg"; then
		PONY_VARIANT=$_vs_arg
		PN_RT_VARIANT_SET=1
		_sync_session_meta
		pn_export_pony_env
		return 0
	fi
	case "$_vs_arg" in
		off | default | none | -)
			PONY_VARIANT=""
			PN_RT_VARIANT_SET=1
			_sync_session_meta
			pn_export_pony_env
			return 0
			;;
		'' | *[!0-9]*) ;;
		*)
			if _vs_idx=$(config_variant_by_index "$_vs_arg"); then
				PONY_VARIANT=$_vs_idx
				PN_RT_VARIANT_SET=1
				_sync_session_meta
				pn_export_pony_env
				return 0
			fi
			;;
	esac
	if _vs_idx=$(config_variant_by_index "$_vs_arg") && [ -n "$_vs_idx" ]; then
		PONY_VARIANT=$_vs_idx
		PN_RT_VARIANT_SET=1
		_sync_session_meta
		pn_export_pony_env
		return 0
	fi
	pn_warn "unknown variant: $_vs_arg for model ${PONY_MODEL:-?}"
	return 1
}

# config_cycle_variant — cycle to the next sorted variant (Ctrl+T); prints the
# new variant id, status 1 when the model has no variants.
config_cycle_variant() {
	_vc_ids=$(model_variant_ids "${PONY_MODEL:-}")
	if [ -z "$_vc_ids" ]; then
		pn_warn "no variants for model ${PONY_MODEL:-?} (define with: model_variant MODEL NAME '{\"reasoningEffort\":\"low\"}')"
		return 1
	fi
	_vc_cur="${PONY_VARIANT:-}"
	_vc_next=""
	_vc_found=0
	_vc_first=""
	while IFS= read -r _vc_id; do
		[ -n "$_vc_id" ] || continue
		[ -n "$_vc_first" ] || _vc_first=$_vc_id
		if [ "$_vc_found" = 1 ]; then
			_vc_next=$_vc_id
			break
		fi
		if [ "$_vc_id" = "$_vc_cur" ]; then
			_vc_found=1
		fi
	done <<EOF
$_vc_ids
EOF
	if [ -z "$_vc_next" ]; then
		_vc_next=$_vc_first
	fi
	PONY_VARIANT=$_vc_next
	PN_RT_VARIANT_SET=1
	_sync_session_meta
	pn_export_pony_env
	return 0
}

# config_list_models / config_list_providers — human-readable registry dump.
config_list_models() {
	if [ ! -s "$PN_TMP/modelreg" ]; then
		printf '%s\n' "(no registered models)"
		return 0
	fi
	_models_sorted | LC_ALL=C awk -F "$PN_TAB" '{
		printf "%d | %s | %s | %s | %s | %s | %s\n", NR, $1, ($2 == "" ? "-" : $2), ($4 == "" ? "-" : $4), ($5 == "" ? "-" : $5), ($3 == "" ? $1 : $3), ($6 == "" ? "-" : $6)
	}'
}

config_list_providers() {
	_pl_n=0
	if [ -s "$PN_TMP/provreg" ]; then
		while IFS="$PN_TAB" read -r _pl_name _pl_kind _pl_base _pl_key _pl_tmo _pl_note; do
			[ -n "$_pl_name" ] || continue
			_pl_n=$((_pl_n + 1))
			[ -n "${_pl_note:-}" ] || _pl_note="-"
			printf '%d | %s | %s | %s | %s | %s\n' \
				"$_pl_n" "$_pl_name" "$_pl_kind" "$_pl_base" "${_pl_tmo:-0}" "$_pl_note"
		done < "$PN_TMP/provreg"
	fi
	for _pl_name in openai anthropic mock; do
		_pl_n=$((_pl_n + 1))
		printf '%d | %s | %s | %s | %s | %s\n' \
			"$_pl_n" "$_pl_name" "$_pl_name" "(default)" "-" "-"
	done
	return 0
}
