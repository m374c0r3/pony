{
	_f = $0
	_line = ""
	if ((getline _line < _f) > 0) {
		if (jgetstr(_line, "cwd") == CWD) { print _f; close(_f); exit }
	}
	close(_f)
}
