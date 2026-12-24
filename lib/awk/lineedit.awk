# lineedit.awk — minimal raw-mode line editor for the pony TUI.
#
# Pure POSIX awk + dd: reads one byte at a time from the terminal (the caller
# puts the tty into noncanonical/no-echo mode) and draws the edit line on
# TTY (usually /dev/tty via -v TTY=...). The accepted line is printed to
# stdout without a trailing newline, so the shell can capture it with $(...).
#
# Supported keys:
#   printable text (incl. UTF-8), Enter        accept
#   Alt+Enter (Esc+Enter, Esc[13;2u etc.)      insert newline (multiline input)
#   Left/Right, Home/End (Ctrl-A)              move cursor (UTF-8 aware)
#   Up/Down                                    command history (or vertical
#                                              movement in multiline buffers)
#   Backspace / Delete                         delete previous / next char
#   Ctrl-U / Ctrl-K / Ctrl-W                   kill before cursor / after / word
#   Ctrl-C                                     cancel line (exit 130)
#   Ctrl-D on empty line                       EOF (exit 1)
#   Shift+Tab (Esc+[Z)                         return current buffer with
#                                              exit 11 (mode toggle hook)
#   Tab                                        insert two spaces
#   Ctrl-E                                     return current buffer with
#                                              exit 12 (external editor hook)
#   Ctrl-R                                     return current buffer with
#                                              exit 13 (session refresh hook)
#   Ctrl-T                                     return current buffer with
#                                              exit 14 (variant cycle hook)
#   Esc+[D/C/H/F, Esc+O D/C/H/F, [1~ [3~ [4~   xterm/vt variants
#
# -v INITIAL=text seeds the buffer (used to preserve text across toggles).
# -v HISTORY=file  optional history file (one command per line, last HMAX).
# -v HMAX=n        max history entries loaded (default 500).
# Exit: 0 line accepted, 1 EOF, 11 toggle requested, 12 editor requested,
#       13 refresh requested, 14 variant cycle requested, 130 cancelled.

function out(s) {
	printf "%s", s >> TTY
	close(TTY)
}

function readbyte(   cmd, c, r) {
	cmd = "dd bs=1 count=1 2>/dev/null"
	r = (cmd | getline c)
	close(cmd)
	if (r <= 0) { RB = ""; return 0 }
	RB = c
	return 1
}

function iscont(c,   b) {
	b = ORD[c]
	return (b >= 128 && b < 192)
}

# byte index before the previous character when cursor is at pos
function prevbound(pos,   i, c) {
	i = pos
	while (i > 0) {
		c = substr(buf, i, 1)
		i--
		if (!iscont(c)) return i
	}
	return 0
}

# byte index after the next character when cursor is at pos
function nextbound(pos,   i, n) {
	n = length(buf)
	i = pos + 1
	if (i > n) return pos
	i++
	while (i <= n && iscont(substr(buf, i, 1))) i++
	return i - 1
}

# UTF-8 codepoint length in bytes at byte index i (1-based).
function utf8_len_at(s, i,   b) {
	b = ORD[substr(s, i, 1)]
	if (b < 128) return 1
	if (b < 224) return 2
	if (b < 240) return 3
	return 4
}

# Display width of the UTF-8 codepoint starting at byte index i. Wide emoji
# (including the pony mascot U+1F984) occupy two terminal cells.
function utf8_width_at(s, i,   n, b, b2, b3, b4, cp) {
	n = length(s)
	b = ORD[substr(s, i, 1)]
	if (b < 128 || (b >= 128 && b < 192)) return 1
	if (b < 224) return 1
	if (b < 240) {
		if (i + 2 > n) return 1
		# BMP emoji/symbols such as U+2600..U+27BF are ambiguous; keep 1.
		return 1
	}
	if (i + 3 > n) return 1
	b2 = ORD[substr(s, i + 1, 1)]
	b3 = ORD[substr(s, i + 2, 1)]
	b4 = ORD[substr(s, i + 3, 1)]
	cp = (b - 240) * 262144 + (b2 - 128) * 4096 + (b3 - 128) * 64 + (b4 - 128)
	if ((cp >= 127744 && cp <= 129791) || (cp >= 9728 && cp <= 10175)) return 2
	return 1
}

function char_width(s,   i, n, cnt) {
	cnt = 0
	n = length(s)
	i = 1
	while (i <= n) {
		cnt += utf8_width_at(s, i)
		i += utf8_len_at(s, i)
	}
	return cnt
}

# scan_layout S UPTO — compute terminal row/column after S[1..UPTO] using
# COLS cells per row and PROMPT_W visible prompt cells. Sets SCAN_ROW/SCAN_COL
# (visual screen coordinates) and SCAN_LROW/SCAN_LCOL (logical line/column).
function scan_layout(s, upto,   i, n, c, w, row, col, lrow, lcol) {
	row = 0
	col = PROMPT_W
	while (col > COLS) { row++; col -= COLS }
	lrow = 0
	lcol = 0
	n = (upto < 0 ? length(s) : upto)
	i = 1
	while (i <= n) {
		c = substr(s, i, 1)
		if (c == "\n") {
			row++
			col = 0
			lrow++
			lcol = 0
			i++
			continue
		}
		w = utf8_width_at(s, i)
		if (col + w > COLS) {
			row++
			col = 0
		}
		col += w
		lcol += w
		i += utf8_len_at(s, i)
	}
	SCAN_ROW = row
	SCAN_COL = col
	SCAN_LROW = lrow
	SCAN_LCOL = lcol
}

# total display rows of buf, accounting for terminal line wrapping
function total_rows() {
	scan_layout(buf, -1)
	return SCAN_ROW + 1
}

# compute cursor visual/logical position on screen; sets CUR_ROW/CUR_COL and
# CUR_LROW/CUR_LCOL. Row 0 starts after PROMPT_W visible prompt cells.
function cursor_pos() {
	scan_layout(buf, cur)
	CUR_ROW = SCAN_ROW
	CUR_COL = SCAN_COL
	CUR_LROW = SCAN_LROW
	CUR_LCOL = SCAN_LCOL
}

# clear the whole edit area (from the top row of the last drawing)
function clear_area() {
	out("\r")
	if (VIS_ROW > 0) out("\033[" VIS_ROW "A")
	out("\033[J")
	VIS_ROW = 0
}

function redraw(   rows, up, c) {
	rows = total_rows()
	cursor_pos()
	clear_area()
	out(PROMPT buf)
	up = rows - 1 - CUR_ROW
	if (up > 0) out("\033[" up "A")
	out("\r")
	if (CUR_COL > 0) out("\033[" CUR_COL "C")
	VIS_ROW = CUR_ROW
}

function insert(ch) {
	buf = substr(buf, 1, cur) ch substr(buf, cur + 1)
	cur += length(ch)
}

function delprev(   s) {
	if (cur <= 0) return
	s = prevbound(cur)
	buf = substr(buf, 1, s) substr(buf, cur + 1)
	cur = s
}

function delnext(   e) {
	if (cur >= length(buf)) return
	e = nextbound(cur)
	buf = substr(buf, 1, cur) substr(buf, e + 1)
}

function moveleft() {
	if (cur > 0) cur = prevbound(cur)
}

function moveright() {
	if (cur < length(buf)) cur = nextbound(cur)
}

# byte range [LB_START, LB_END] of logical line `target` (0-based)
function line_bounds(target,   i, n, row, ls, c) {
	n = length(buf)
	row = 0
	ls = 1
	for (i = 1; i <= n + 1; i++) {
		c = (i <= n ? substr(buf, i, 1) : "\n")
		if (c == "\n") {
			if (row == target) {
				LB_START = ls
				LB_END = i - 1
				return 1
			}
			row++
			ls = i + 1
		}
	}
	return 0
}

# move cursor up/down between logical lines, preserving text column
function move_vertical(dir,   trow, tcol, p, col) {
	cursor_pos()
	tcol = CUR_LCOL
	trow = CUR_LROW + dir
	if (trow < 0) return
	if (!line_bounds(trow)) return
	p = LB_START - 1
	col = 0
	while (p < LB_END && col < tcol) {
		p = nextbound(p)
		col++
	}
	cur = p
}

# history navigation: H[1..HN] loaded from HISTORY; HIDX == HN+1 means the
# current unsaved input (SAVED). HIST_NAV tracks whether Up/Down is browsing.
function hist_load(   line, n, i) {
	HN = 0
	if (HISTORY == "") return
	while ((getline line < HISTORY) > 0) {
		HN++
		H[HN] = line
	}
	close(HISTORY)
	if (HMAX == "") HMAX = 500
	HMAX += 0
	if (HMAX < 1) HMAX = 500
	if (HN > HMAX) {
		n = 0
		for (i = HN - HMAX + 1; i <= HN; i++) H[++n] = H[i]
		HN = n
	}
	HIDX = HN + 1
	SAVED = ""
	HIST_NAV = 0
}

function history_up(   ) {
	if (HN == 0) return
	if (HIDX == HN + 1) SAVED = buf
	if (HIDX > 1) HIDX--
	buf = H[HIDX]
	cur = length(buf)
	HIST_NAV = 1
}

function history_down(   ) {
	if (HN == 0 || HIDX > HN) return
	HIDX++
	if (HIDX > HN) {
		buf = SAVED
		HIST_NAV = 0
	} else {
		buf = H[HIDX]
	}
	cur = length(buf)
}

function killword(   i, c) {
	# skip spaces before cursor, then non-spaces
	i = cur
	while (i > 0) {
		c = substr(buf, i, 1)
		if (c != " ") break
		i = prevbound(i)
	}
	while (i > 0) {
		c = substr(buf, i, 1)
		if (c == " " || c == "\n") break
		i = prevbound(i)
	}
	buf = substr(buf, 1, i) substr(buf, cur + 1)
	cur = i
}

# read one UTF-8 character (first byte already in RB) into RBCH
function readutf8(   b, v, need, i, ch) {
	b = RB
	v = ORD[b]
	if (v >= 240) need = 4
	else if (v >= 224) need = 3
	else if (v >= 192) need = 2
	else need = 1
	ch = b
	for (i = 2; i <= need; i++) {
		if (!readbyte()) break
		ch = ch RB
	}
	RBCH = ch
}

function readesc(   c1, seq, i, c2) {
	if (!readbyte()) return
	c1 = RB
	# Alt+Enter: ESC followed by CR or LF (getline strips LF -> c1 == "")
	if (c1 == "\r" || c1 == "") { insert("\n"); return }
	if (c1 != "[" && c1 != "O") return
	seq = ""
	for (i = 0; i < 12; i++) {
		if (!readbyte()) break
		c2 = RB
		seq = seq c2
		if (c2 ~ /[A-Za-z~]/) break
	}
	if (c1 == "[" && (seq == "Z" || seq ~ /Z$/)) {
		# Shift+Tab (xterm sends ESC [ Z, some terminals ESC [ 1 ; 2 Z)
		clear_area()
		printf "%s", buf
		exit 11
	}
	if ((c1 == "[" || c1 == "O") && (seq == "13;2u" || seq == "13;3u" || seq ~ /^27;[23];13~$/)) {
		# Shift/Alt+Enter in kitty/xterm modifyOtherKeys encoding
		insert("\n")
		return
	}
	if (c1 == "[") {
		if (seq == "D") moveleft()
		else if (seq == "C") moveright()
		else if (seq == "A") {
			if (HIST_NAV != 0 || (HN > 0 && index(buf, "\n") == 0)) history_up()
			else move_vertical(-1)
		} else if (seq == "B") {
			if (HIST_NAV != 0 || (HN > 0 && index(buf, "\n") == 0)) history_down()
			else move_vertical(1)
		} else if (seq == "H" || seq == "1~" || seq == "7~") cur = 0
		else if (seq == "F" || seq == "4~" || seq == "8~") cur = length(buf)
		else if (seq == "3~") delnext()
	} else {
		if (seq == "D") moveleft()
		else if (seq == "C") moveright()
		else if (seq == "A") {
			if (HIST_NAV != 0 || (HN > 0 && index(buf, "\n") == 0)) history_up()
			else move_vertical(-1)
		} else if (seq == "B") {
			if (HIST_NAV != 0 || (HN > 0 && index(buf, "\n") == 0)) history_down()
			else move_vertical(1)
		} else if (seq == "H") cur = 0
		else if (seq == "F") cur = length(buf)
	}
}

BEGIN {
	for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i
	if (COLS == "") COLS = 80
	COLS += 0
	if (COLS < 4) COLS = 4
	buf = INITIAL
	cur = length(buf)
	_pclean = PROMPT
	gsub(/\033\[[0-9;]*[A-Za-z]/, "", _pclean)
	PROMPT_W = char_width(_pclean)
	VIS_ROW = 0
	if (TTY == "") TTY = "/dev/tty"
	hist_load()
	redraw()
	while (1) {
		if (!readbyte()) {
			clear_area()
			out("\n")
			exit 1
		}
		c = RB
		# getline strips the trailing newline, so a 0x0a byte arrives as ""
		if (c == "" || c == "\r" || c == "\n") {
			clear_area()
			out(PROMPT buf "\n")
			printf "%s", buf
			exit 0
		}
		HIST_NAV = 0
		if (c == "\177" || c == "\b") {
			delprev()
		} else if (c == "\033") {
			readesc()
		} else if (c == "\t") {               # Tab: insert two spaces
			insert("  ")
		} else if (c == "\005") {             # Ctrl-E: edit in $EDITOR
			clear_area()
			printf "%s", buf
			exit 12
		} else if (c == "\022") {             # Ctrl-R: refresh session
			clear_area()
			printf "%s", buf
			exit 13
		} else if (c == "\024") {             # Ctrl-T: cycle variant
			clear_area()
			printf "%s", buf
			exit 14
		} else if (c == "\003") {             # Ctrl-C
			clear_area()
			out(PROMPT buf "^C\n")
			exit 130
		} else if (c == "\004") {             # Ctrl-D
			if (buf == "") {
				clear_area()
				out("\n")
				exit 1
			}
			delnext()
		} else if (c == "\001") {             # Ctrl-A
			cur = 0
		} else if (c == "\025") {             # Ctrl-U
			buf = substr(buf, cur + 1)
			cur = 0
		} else if (c == "\013") {             # Ctrl-K
			buf = substr(buf, 1, cur)
		} else if (c == "\027") {             # Ctrl-W
			killword()
		} else if (c == "\014") {             # Ctrl-L
			# redraw below
		} else if (ORD[c] < 32) {
			# other control chars: ignore
		} else {
			readutf8()
			insert(RBCH)
		}
		redraw()
	}
}
