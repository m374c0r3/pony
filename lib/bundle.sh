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
		_b_gzip() { gzip -9c; }
	elif command -v busybox >/dev/null 2>&1 && busybox --list 2>/dev/null | grep -qx gzip; then
		_b_gzip() { busybox gzip -9c; }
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
# pony self-extracting bundle
PN_BUNDLE_ID='__PN_BUNDLE_ID__'
PN_BUNDLE_OFFSET=000000000000
PONY_HOME=${PONY_HOME:-$HOME/.pony}
_b_self=$0
case "$_b_self" in
	*/*) ;;
	*) _b_self=$(command -v -- "$_b_self" 2>/dev/null) || _b_self=$0 ;;
esac
_b_lock="$PONY_HOME/.bundle-id"
_b_have=""
if [ -f "$_b_lock" ]; then
	IFS= read -r _b_have < "$_b_lock" 2>/dev/null || :
fi
if [ "$_b_have" = "$PN_BUNDLE_ID" ] && [ -x "$PONY_HOME/bin/pony" ]; then
	exec "$PONY_HOME/bin/pony" "$@"
fi
umask 077
mkdir -p "$PONY_HOME" || {
	printf 'pony: bundle: cannot create %s\n' "$PONY_HOME" >&2
	exit 1
}
if command -v tail >/dev/null 2>&1; then
	_b_tail() { tail "$@"; }
elif command -v busybox >/dev/null 2>&1 && busybox --list 2>/dev/null | grep -qx tail; then
	_b_tail() { busybox tail "$@"; }
else
	printf 'pony: bundle: tail not found\n' >&2
	exit 1
fi
if command -v gzip >/dev/null 2>&1; then
	_b_decomp() { gzip -dc; }
elif command -v gunzip >/dev/null 2>&1; then
	_b_decomp() { gunzip -c; }
elif command -v busybox >/dev/null 2>&1 && busybox --list 2>/dev/null | grep -qx gzip; then
	_b_decomp() { busybox gzip -dc; }
else
	printf 'pony: bundle: gzip/gunzip not found\n' >&2
	exit 1
fi
if command -v tar >/dev/null 2>&1; then
	_b_tar() { tar "$@"; }
elif command -v busybox >/dev/null 2>&1 && busybox --list 2>/dev/null | grep -qx tar; then
	_b_tar() { busybox tar "$@"; }
else
	printf 'pony: bundle: tar not found\n' >&2
	exit 1
fi
_b_off=$PN_BUNDLE_OFFSET
while :; do
	case "$_b_off" in
		0?*) _b_off=${_b_off#0} ;;
		*) break ;;
	esac
done
printf 'pony bundle: extracting to %s\n' "$PONY_HOME" >&2
if ! _b_tail -c +$((_b_off + 1)) "$_b_self" | _b_decomp | _b_tar -xvf - -C "$PONY_HOME" >&2; then
	printf 'pony: bundle: extraction failed\n' >&2
	exit 1
fi
if [ ! -x "$PONY_HOME/bin/pony" ]; then
	printf 'pony: bundle: extraction incomplete\n' >&2
	exit 1
fi
_b_tmp_lock="$PONY_HOME/.bundle-id.tmp.$$"
(umask 077; printf '%s\n' "$PN_BUNDLE_ID" > "$_b_tmp_lock") && mv -f "$_b_tmp_lock" "$_b_lock" || {
	printf 'pony: bundle: cannot write lock file\n' >&2
	exit 1
}
exec "$PONY_HOME/bin/pony" "$@"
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
	LC_ALL=C sed "s/PN_BUNDLE_OFFSET=000000000000/PN_BUNDLE_OFFSET=$_b_off_pad/" "$_b_stub_id" > "$_b_stub_final" || {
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
