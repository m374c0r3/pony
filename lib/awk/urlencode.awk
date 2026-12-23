# urlencode.awk — percent-encode stdin for use in a URL query string.
# Reads all stdin (newlines become %0A) and prints the encoded text.

BEGIN {
	for (i = 0; i < 256; i++) ORD[sprintf("%c", i)] = i
}

{
	if (NR > 1) str = str "\n"
	str = str $0
}

END {
	out = ""
	n = length(str)
	for (i = 1; i <= n; i++) {
		c = substr(str, i, 1)
		b = ORD[c]
		if ((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) ||
		    c == "-" || c == "_" || c == "." || c == "~") {
			out = out c
		} else if (c == " ") {
			out = out "+"
		} else {
			out = out sprintf("%%%02X", b)
		}
	}
	printf "%s", out
}
