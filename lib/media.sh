# media.sh — multimodal attachment detection, validation and packing.
#
# Supported modalities: text, image (PNG/JPEG/GIF/WebP/BMP), audio
# (MP3/WAV/OGG/FLAC/M4A), video (MP4/WebM/MKV/AVI/MPEG) and PDF.
# Attachments are referenced by paths in message JSON (`"media":[...]`) and
# encoded to Base64 only when a request is built.

media_category_of_mime() {
	case "${1:-}" in
		image/svg+xml) printf 'text' ;;
		image/*)       printf 'image' ;;
		audio/*)       printf 'audio' ;;
		video/*)       printf 'video' ;;
		application/pdf) printf 'pdf' ;;
		text/*)        printf 'text' ;;
		*)             printf 'binary' ;;
	esac
}

media_ext_of() {
	_me_base=${1##*/}
	case "$_me_base" in
		*.*) _me_ext=${_me_base##*.} ;;
		*)   _me_ext="" ;;
	esac
	printf '%s' "$_me_ext" | tr 'A-Z' 'a-z'
}

# media_mime_of FILE — detect a media MIME type from magic bytes, falling back
# to a conservative extension/text detection.
media_mime_of() {
	_mmf_file=$1
	[ -f "$_mmf_file" ] || return 1
	_mmf_ext=$(media_ext_of "$_mmf_file")
	_mmf_hex=""
	if command -v od >/dev/null 2>&1; then
		_mmf_hex=$(LC_ALL=C od -An -tx1 -N32 -- "$_mmf_file" 2>/dev/null | tr -d ' \t\n\r')
	fi
	case "$_mmf_hex" in
		89504e470d0a1a0a*) _mmf_mime=image/png ;;
		ffd8ff*)           _mmf_mime=image/jpeg ;;
		47494638*)         _mmf_mime=image/gif ;;
		52494646????????57454250*) _mmf_mime=image/webp ;;
		424d*)             _mmf_mime=image/bmp ;;
		25504446*)         _mmf_mime=application/pdf ;;
		494433*|fffb*|fff3*|fff2*|fffa*) _mmf_mime=audio/mpeg ;;
		52494646????????57415645*) _mmf_mime=audio/wav ;;
		4f676753*)         _mmf_mime=audio/ogg ;;
		664c6143*)         _mmf_mime=audio/flac ;;
		1a45dfa3*)
			if [ "$_mmf_ext" = mkv ]; then _mmf_mime=video/x-matroska; else _mmf_mime=video/webm; fi
			;;
		52494646????????41564920*) _mmf_mime=video/x-msvideo ;;
		000001ba*|000001b3*) _mmf_mime=video/mpeg ;;
		????????66747970*)
			_mmf_brand=${_mmf_hex#????????66747970}
			_mmf_brand=${_mmf_brand%"${_mmf_brand#????????}"}
			case "$_mmf_brand" in
				4d344120|4d3420*) _mmf_mime=audio/mp4 ;;
				71742020)         _mmf_mime=video/quicktime ;;
				336770*)          _mmf_mime=video/3gpp ;;
				*)                _mmf_mime=video/mp4 ;;
			esac
			;;
	esac
	if [ -z "${_mmf_mime:-}" ]; then
		case "$_mmf_ext" in
			png) _mmf_mime=image/png ;;
			jpg|jpeg) _mmf_mime=image/jpeg ;;
			gif) _mmf_mime=image/gif ;;
			webp) _mmf_mime=image/webp ;;
			bmp) _mmf_mime=image/bmp ;;
			svg) _mmf_mime=image/svg+xml ;;
			pdf) _mmf_mime=application/pdf ;;
			mp3|mpga) _mmf_mime=audio/mpeg ;;
			wav|wave) _mmf_mime=audio/wav ;;
			ogg|oga) _mmf_mime=audio/ogg ;;
			flac) _mmf_mime=audio/flac ;;
			m4a) _mmf_mime=audio/mp4 ;;
			aac) _mmf_mime=audio/aac ;;
			opus) _mmf_mime=audio/opus ;;
			mp4|m4v) _mmf_mime=video/mp4 ;;
			webm) _mmf_mime=video/webm ;;
			mov) _mmf_mime=video/quicktime ;;
			mkv) _mmf_mime=video/x-matroska ;;
			avi) _mmf_mime=video/x-msvideo ;;
			mpg|mpeg) _mmf_mime=video/mpeg ;;
			3gp) _mmf_mime=video/3gpp ;;
			txt|md|markdown|json|jsonl|yaml|yml|toml|ini|conf|cfg|sh|bash|zsh|py|js|ts|tsx|jsx|css|html|htm|xml|svg|c|h|cc|cpp|hpp|rs|go|java|rb|php|pl|lua|sql|log|csv|tsv)
				_mmf_mime=text/plain ;;
			*)
				if [ -z "$_mmf_hex" ]; then
					_mmf_mime=application/octet-stream
				else
					case "$_mmf_hex" in
						*00*) _mmf_mime=application/octet-stream ;;
						*)    _mmf_mime=text/plain ;;
					esac
				fi
				;;
		esac
	fi
	printf '%s' "$_mmf_mime"
}

# media_base64_file FILE — print Base64 of FILE (no line breaks).
media_base64_file() {
	if command -v base64 >/dev/null 2>&1; then
		base64 < "$1" 2>/dev/null | tr -d '\r\n'
		return $?
	fi
	if command -v od >/dev/null 2>&1; then
		LC_ALL=C od -An -v -tu1 -- "$1" 2>/dev/null | \
			LC_ALL=C awk -f "$PN_AWK/base64.awk"
		return $?
	fi
	return 1
}

# media_image_dimensions FILE — print "WIDTH HEIGHT" (0 0 when unknown).
media_image_dimensions() {
	if command -v od >/dev/null 2>&1; then
		LC_ALL=C od -An -v -tu1 -N65536 -- "$1" 2>/dev/null | \
			LC_ALL=C awk -f "$PN_AWK/media-dims.awk"
	else
		printf '0 0\n'
	fi
}

_media_image_auto_resize() {
	printf '%s' "${PONY_MEDIA_IMAGE_AUTO_RESIZE:-${PONY_IMAGE_AUTO_RESIZE:-1}}"
}

_media_image_max_width() {
	printf '%s' "${PONY_MEDIA_IMAGE_MAX_WIDTH:-${PONY_IMAGE_MAX_WIDTH:-2000}}"
}

_media_image_max_height() {
	printf '%s' "${PONY_MEDIA_IMAGE_MAX_HEIGHT:-${PONY_IMAGE_MAX_HEIGHT:-2000}}"
}

_media_image_max_b64() {
	printf '%s' "${PONY_MEDIA_IMAGE_MAX_BASE64_BYTES:-${PONY_IMAGE_MAX_BASE64_BYTES:-5242880}}"
}

_media_max_bytes() {
	printf '%s' "${PONY_MEDIA_MAX_BYTES:-${PONY_MEDIA_MAX_DECODED_BYTES:-20971520}}"
}

_media_truthy() {
	case "${1:-}" in
		1|true|TRUE|yes|YES|on|ON) return 0 ;;
		*) return 1 ;;
	esac
}

_media_num() {
	case "${1:-}" in
		''|*[!0-9]*) printf '0' ;;
		*) printf '%s' "$1" ;;
	esac
}

_media_resizer() {
	if command -v magick >/dev/null 2>&1; then
		printf 'magick'
	elif command -v convert >/dev/null 2>&1; then
		printf 'convert'
	else
		printf ''
	fi
}

# media_resize_image SRC OUTDIR MAXW MAXH MAXB64 — try to fit an image within
# limits when ImageMagick is available; prints the output path on success.
media_resize_image() {
	_mri_src=$1
	_mri_dir=$2
	_mri_mw=$3
	_mri_mh=$4
	_mri_mb=$5
	_mri_tool=$(_media_resizer)
	[ -n "$_mri_tool" ] || return 1
	mkdir -p "$_mri_dir" 2>/dev/null || return 1
	case "$(media_ext_of "$_mri_src")" in
		jpg|jpeg) _mri_ext=jpg ;;
		*)        _mri_ext=png ;;
	esac
	for _mri_q in 85 70 50 30; do
		_mri_out="$_mri_dir/resized_$_mri_q.$_mri_ext"
		if [ "$_mri_tool" = magick ]; then
			magick "$_mri_src" -resize "${_mri_mw}x${_mri_mh}>" -strip -quality "$_mri_q" "$_mri_out" 2>/dev/null || continue
		else
			convert "$_mri_src" -resize "${_mri_mw}x${_mri_mh}>" -strip -quality "$_mri_q" "$_mri_out" 2>/dev/null || continue
		fi
		[ -s "$_mri_out" ] || continue
		set -- $(media_image_dimensions "$_mri_out")
		_mri_w=$(_media_num "${1:-0}")
		_mri_h=$(_media_num "${2:-0}")
		pn_file_size "$_mri_out"; _mri_sz=$PN_SIZE
		_mri_b64=$(( ((_mri_sz + 2) / 3) * 4 ))
		if [ "$_mri_w" -gt 0 ] && [ "$_mri_w" -le "$_mri_mw" ] && \
			[ "$_mri_h" -le "$_mri_mh" ] && [ "$_mri_b64" -le "$_mri_mb" ]; then
			printf '%s' "$_mri_out"
			return 0
		fi
	done
	return 1
}

# media_attach_add KIND PATH [OUTFILE] — validate and queue an attachment.
# KIND is auto/image/audio/video/pdf/text (auto detects from content).
media_attach_add() {
	_maa_kind=${1:-auto}
	_maa_path=${2:-}
	_maa_out=${3:-${PN_TMP:-/tmp}/attachments.jsonl}
	if [ -z "$_maa_path" ]; then
		pn_warn "media: missing file path"
		return 1
	fi
	case "$_maa_path" in
		/*) _maa_abs=$_maa_path ;;
		*)  _maa_abs="$PWD/$_maa_path" ;;
	esac
	if [ ! -f "$_maa_abs" ] || [ ! -r "$_maa_abs" ]; then
		pn_warn "media: not a readable file: $_maa_path"
		return 1
	fi
	_maa_mime=$(media_mime_of "$_maa_abs") || {
		pn_warn "media: cannot detect type: $_maa_path"
		return 1
	}
	_maa_cat=$(media_category_of_mime "$_maa_mime")
	if [ "$_maa_kind" = auto ] || [ -z "$_maa_kind" ]; then
		_maa_kind=$_maa_cat
	else
		_maa_kind=$(printf '%s' "$_maa_kind" | tr 'A-Z' 'a-z')
		case "$_maa_kind" in
			image|audio|video|pdf|text) ;;
			*) pn_warn "media: invalid kind: $_maa_kind"; return 1 ;;
		esac
		if [ "$_maa_kind" != "$_maa_cat" ]; then
			case "$_maa_kind:$_maa_cat" in
				pdf:pdf|text:text|image:image|audio:audio|video:video) ;;
				pdf:binary|text:binary) _maa_cat=$_maa_kind ;;
				*)
					pn_warn "media: $_maa_path is $_maa_cat ($_maa_mime), not $_maa_kind"
					return 1
					;;
			esac
		fi
	fi
	case "$_maa_cat" in
		image|audio|video|pdf|text) ;;
		*) pn_warn "media: unsupported media type: $_maa_mime"; return 1 ;;
	esac
	pn_file_size "$_maa_abs"; _maa_sz=$PN_SIZE
	_maa_max=$(_media_num "$(_media_max_bytes)")
	[ "$_maa_max" -gt 0 ] || _maa_max=20971520
	if [ "$_maa_sz" -gt "$_maa_max" ]; then
		pn_warn "media: file too large: $_maa_path ($_maa_sz > $_maa_max bytes)"
		return 1
	fi
	if [ "$_maa_cat" = image ]; then
		_maa_auto=$(_media_image_auto_resize)
		if ! _media_truthy "$_maa_auto"; then
			_maa_mw=$(_media_num "$(_media_image_max_width)")
			_maa_mh=$(_media_num "$(_media_image_max_height)")
			_maa_mb=$(_media_num "$(_media_image_max_b64)")
			set -- $(media_image_dimensions "$_maa_abs")
			_maa_w=$(_media_num "${1:-0}")
			_maa_h=$(_media_num "${2:-0}")
			_maa_b64=$(( ((_maa_sz + 2) / 3) * 4 ))
			if { [ "$_maa_w" -gt 0 ] && { [ "$_maa_w" -gt "$_maa_mw" ] || [ "$_maa_h" -gt "$_maa_mh" ]; }; } || \
				[ "$_maa_b64" -gt "$_maa_mb" ]; then
				pn_warn "media: image exceeds limits (${_maa_w}x${_maa_h}, base64 $_maa_b64 bytes): $_maa_path"
				return 1
			fi
		fi
	fi
	_maa_name=${_maa_abs##*/}
	[ -n "$_maa_name" ] || _maa_name=media
	if command -v json_esc_str >/dev/null 2>&1; then
		json_esc_str "$_maa_abs"; _maa_pjson=$PN_JSON_ESC
		json_esc_str "$_maa_name"; _maa_njson=$PN_JSON_ESC
	elif command -v json_esc >/dev/null 2>&1; then
		_maa_pjson=$(printf '%s' "$_maa_abs" | json_esc)
		_maa_njson=$(printf '%s' "$_maa_name" | json_esc)
	else
		_maa_pjson=$_maa_abs
		_maa_njson=$_maa_name
	fi
	pn_path_dir "$_maa_out"
	mkdir -p "$PN_DIR" 2>/dev/null || :
	printf '{"type":"%s","mime":"%s","path":"%s","name":"%s"}\n' \
		"$_maa_cat" "$_maa_mime" "$_maa_pjson" "$_maa_njson" >> "$_maa_out" || return 1
	return 0
}

# media_pending_field — print `,"media":[...]` for queued attachments.
media_pending_field() {
	[ -n "${PN_TMP:-}" ] && [ -s "$PN_TMP/attachments.jsonl" ] || return 0
	_pf_media=$(paste -sd, "$PN_TMP/attachments.jsonl" 2>/dev/null || \
		LC_ALL=C awk 'BEGIN{RS=""} { gsub(/\n/, ",", $0); print $0 }' "$PN_TMP/attachments.jsonl")
	[ -n "$_pf_media" ] && printf ',"media":[%s]' "$_pf_media"
}

media_pending_reset() {
	[ -n "${PN_TMP:-}" ] && : > "$PN_TMP/attachments.jsonl" 2>/dev/null || :
}

# media_prepare_request MESSAGES_JSONL MAPFILE — create Base64 payload files for
# all supported path attachments and write path<TAB>status<TAB>datafile rows.
# status: ok | text | unsupported | missing | toolarge | error
media_prepare_request() {
	_mpr_msgs=$1
	_mpr_map=$2
	: > "$_mpr_map" 2>/dev/null || :
	[ -n "${_mpr_msgs:-}" ] && [ -s "$_mpr_msgs" ] || return 0
	# Fast path: most requests carry no attachments at all; avoid scanning the
	# whole history with awk (or creating the base64 temp dir) in that case.
	LC_ALL=C grep -q '"media":' "$_mpr_msgs" 2>/dev/null || return 0
	_mpr_b64dir="$PN_TMP/media_b64"
	rm -rf "$_mpr_b64dir" 2>/dev/null || :
	_mpr_list="$PN_TMP/media_list.tsv"
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/media-collect.awk" "$_mpr_msgs" > "$_mpr_list" 2>/dev/null || :
	[ -s "$_mpr_list" ] || return 0
	_mpr_i=0
	_mpr_maxb=$(_media_num "$(_media_max_bytes)")
	[ "$_mpr_maxb" -gt 0 ] || _mpr_maxb=20971520
	_mpr_mw=$(_media_num "$(_media_image_max_width)")
	_mpr_mh=$(_media_num "$(_media_image_max_height)")
	_mpr_mb=$(_media_num "$(_media_image_max_b64)")
	_mpr_auto=$(_media_image_auto_resize)
	while IFS="$PN_TAB" read -r _mpr_type _mpr_mime _mpr_name _mpr_path; do
		[ -n "$_mpr_path" ] || continue
		if [ -z "$_mpr_type" ]; then
			_mpr_type=$(media_category_of_mime "$_mpr_mime")
		fi
		_mpr_status=ok
		_mpr_data=""
		if [ ! -f "$_mpr_path" ] || [ ! -r "$_mpr_path" ]; then
			_mpr_status=missing
		elif [ "$_mpr_type" != text ] && \
			command -v model_supports_media >/dev/null 2>&1 && \
			! model_supports_media "${PONY_MODEL:-}" "$_mpr_type" "$_mpr_mime"; then
			_mpr_status=unsupported
		elif [ "$_mpr_type" = text ]; then
			_mpr_status=text
			_mpr_data=$_mpr_path
		else
			pn_file_size "$_mpr_path"; _mpr_sz=$PN_SIZE
			_mpr_src=$_mpr_path
			if [ "$_mpr_type" = image ]; then
				set -- $(media_image_dimensions "$_mpr_path")
				_mpr_w=$(_media_num "${1:-0}")
				_mpr_h=$(_media_num "${2:-0}")
				_mpr_b64=$(( ((_mpr_sz + 2) / 3) * 4 ))
				_mpr_over=0
				if [ "$_mpr_w" -gt 0 ] && { [ "$_mpr_w" -gt "$_mpr_mw" ] || [ "$_mpr_h" -gt "$_mpr_mh" ]; }; then
					_mpr_over=1
				fi
				[ "$_mpr_b64" -gt "$_mpr_mb" ] && _mpr_over=1
				if [ "$_mpr_over" = 1 ]; then
					if ! _media_truthy "$_mpr_auto"; then
						_mpr_status=toolarge
					elif [ -n "$(_media_resizer)" ]; then
						if _mpr_resized=$(media_resize_image "$_mpr_path" "$_mpr_b64dir" "$_mpr_mw" "$_mpr_mh" "$_mpr_mb"); then
							_mpr_src=$_mpr_resized
						else
							_mpr_status=toolarge
						fi
					fi
				fi
			fi
			if [ "$_mpr_status" = ok ]; then
				if [ "$_mpr_sz" -gt "$_mpr_maxb" ]; then
					_mpr_status=toolarge
				else
					_mpr_i=$((_mpr_i + 1))
					[ -d "$_mpr_b64dir" ] || mkdir -p "$_mpr_b64dir" 2>/dev/null || :
					_mpr_bf="$_mpr_b64dir/$_mpr_i.b64"
					if media_base64_file "$_mpr_src" > "$_mpr_bf" 2>/dev/null; then
						_mpr_data=$_mpr_bf
					else
						_mpr_status=error
						_mpr_data=""
					fi
				fi
			fi
		fi
		printf '%s\t%s\t%s\n' "$_mpr_path" "$_mpr_status" "$_mpr_data" >> "$_mpr_map"
	done < "$_mpr_list"
	return 0
}
