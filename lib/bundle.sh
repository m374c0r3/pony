# bundle.sh — create self-extracting pony bundles.

bundle_create() (
	_b_dest=${1:-./pony}
	[ -n "$_b_dest" ] || _b_dest=./pony
	_b_dest_dir=.
	case "$_b_dest" in
		*/*) _b_dest_dir=${_b_dest%/*}; [ -n "$_b_dest_dir" ] || _b_dest_dir=/ ;;
	esac
	[ -d "$_b_dest_dir" ] || {
		pn_warn "bundle: directory not found: $_b_dest_dir"
		exit 1
	}
	_b_dest_dir_abs=$(cd "$_b_dest_dir" 2>/dev/null && pwd) || {
		pn_warn "bundle: cannot resolve output directory: $_b_dest_dir"
		exit 1
	}
	_b_dest_base=${_b_dest##*/}
	[ -n "$_b_dest_base" ] || {
		pn_warn "bundle: invalid output path: $_b_dest"
		exit 1
	}
	_b_dest_abs=${_b_dest_dir_abs%/}/$_b_dest_base
	_b_src_bin=${PN_HOME%/}/bin/pony
	if [ "$_b_dest_abs" = "$_b_src_bin" ]; then
		pn_warn "bundle: refusing to overwrite $_b_src_bin"
		exit 1
	fi
	for _b_need in bin/pony lib prompts; do
		[ -e "$PN_HOME/$_b_need" ] || {
			pn_warn "bundle: missing runtime path: $PN_HOME/$_b_need"
			exit 1
		}
	done

	umask 077
	_b_tmp=$(mktemp -d "${TMPDIR:-/tmp}/pony-bundle.XXXXXX") || {
		pn_warn "bundle: mktemp failed"
		exit 1
	}
	_b_out_tmp=""
	trap 'rm -rf "$_b_tmp"; [ -n "${_b_out_tmp:-}" ] && rm -f "$_b_out_tmp"' 0 HUP INT TERM

	if command -v tar >/dev/null 2>&1; then
		_b_tar() { tar "$@"; }
	elif command -v busybox >/dev/null 2>&1 && busybox --list 2>/dev/null | grep -qx tar; then
		_b_tar() { busybox tar "$@"; }
	else
		pn_warn "bundle: tar not found"
		exit 1
	fi
	if command -v gzip >/dev/null 2>&1; then
		_b_gzip() { gzip -9nc; }
	elif command -v busybox >/dev/null 2>&1 && busybox --list 2>/dev/null | grep -qx gzip; then
		_b_gzip() { busybox gzip -9nc; }
	else
		pn_warn "bundle: gzip not found"
		exit 1
	fi

	_b_phome_abs=$PONY_HOME
	if [ -d "$PONY_HOME" ]; then
		_b_phome_abs=$(cd "$PONY_HOME" 2>/dev/null && pwd) || _b_phome_abs=$PONY_HOME
	fi

	_b_tar_file="$_b_tmp/payload.tar"
	set -- -cf "$_b_tar_file" -C "$PN_HOME"
	for _b_name in bin lib prompts config extensions; do
		[ -e "$PN_HOME/$_b_name" ] && set -- "$@" "$_b_name"
	done
	if [ -d "$PONY_HOME" ]; then
		_b_user_added=0
		for _b_name in pony.conf providers.conf models.conf AGENTS.md secrets skills extensions systems; do
			[ -e "$PONY_HOME/$_b_name" ] || continue
			if [ "$_b_name" = extensions ] && [ "$_b_phome_abs" = "$PN_HOME" ]; then
				continue
			fi
			if [ "$_b_user_added" = 0 ]; then
				set -- "$@" -C "$PONY_HOME"
				_b_user_added=1
			fi
			set -- "$@" "$_b_name"
		done
	fi
	_b_tar "$@" || {
		pn_warn "bundle: tar failed"
		exit 1
	}

	_b_payload="$_b_tmp/payload.gz"
	_b_gzip < "$_b_tar_file" > "$_b_payload" || {
		pn_warn "bundle: gzip failed"
		exit 1
	}

	_b_sum=$(cksum "$_b_payload" 2>/dev/null | awk '{print $1}') || _b_sum=""
	[ -n "$_b_sum" ] || _b_sum=$(wc -c < "$_b_payload" | tr -d ' ')
	_b_id="bundle-$(date +%s 2>/dev/null)-$$-${_b_sum}"

	_b_stub_tpl="$_b_tmp/stub.tpl"
	cat > "$_b_stub_tpl" <<'PONY_BUNDLE_STUB'
#!/bin/sh
h=${PONY_HOME:-$HOME/.pony};i='__PN_BUNDLE_ID__';s=$0;case "$s" in */*);;*)s=$(command -v "$s")||s=$0;;esac;l="$h/.bundle-id";p="$h/bin/pony";[ -f "$l" ]&&IFS= read -r r<"$l";[ "$r" = "$i" ]&&[ -x "$p" ]&&exec "$p" "$@";umask 077;mkdir -p "$h"||exit 1;v(){ command -v "$1">/dev/null;};v tail&&x=tail||x="busybox tail";v gzip&&g="gzip -dc"||{ v gunzip&&g="gunzip -c"||g="busybox gzip -dc";};v tar&&t=tar||t="busybox tar";o=000000000000;while [ $o != ${o#0} ];do o=${o#0};done;echo "$h" >&2;$x -c +$((o+1)) "$s"|$g|$t -xvf - -C "$h" >&2||exit 1;[ -x "$p" ]||exit 1;printf '%s\n' "$i">"$l"||exit 1;exec "$p" "$@"
PONY_BUNDLE_STUB

	_b_stub_id="$_b_tmp/stub.id"
	LC_ALL=C sed "s/__PN_BUNDLE_ID__/$_b_id/g" "$_b_stub_tpl" > "$_b_stub_id" || {
		pn_warn "bundle: stub generation failed"
		exit 1
	}
	_b_stub_size=$(wc -c < "$_b_stub_id" | tr -d ' ')
	_b_off_pad=$(printf '%012d' "$_b_stub_size" 2>/dev/null) || _b_off_pad=""
	if [ "${#_b_off_pad}" -ne 12 ]; then
		pn_warn "bundle: stub size out of range"
		exit 1
	fi
	_b_stub_final="$_b_tmp/stub"
	LC_ALL=C sed "s/o=000000000000/o=$_b_off_pad/" "$_b_stub_id" > "$_b_stub_final" || {
		pn_warn "bundle: stub offset generation failed"
		exit 1
	}
	_b_out_tmp=$(mktemp "$_b_dest_dir/.pony-bundle.XXXXXX") || {
		pn_warn "bundle: mktemp failed in $_b_dest_dir"
		exit 1
	}
	cat "$_b_stub_final" "$_b_payload" > "$_b_out_tmp" || {
		pn_warn "bundle: cannot write bundle"
		exit 1
	}
	chmod 700 "$_b_out_tmp" || {
		pn_warn "bundle: cannot chmod bundle"
		exit 1
	}
	mv -f "$_b_out_tmp" "$_b_dest" || {
		pn_warn "bundle: cannot install bundle: $_b_dest"
		exit 1
	}
	_b_out_tmp=""
	_b_size=$(wc -c < "$_b_dest" | tr -d ' ')
	printf 'bundle: %s (%s bytes, id %s)\n' "$_b_dest" "$_b_size" "$_b_id"
)
