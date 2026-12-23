# base64.awk — encode decimal byte values (from od) as Base64.
# Reads whitespace-separated decimal bytes from stdin, writes Base64 to stdout.

BEGIN {
	CH = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	n = 0
}

{
	for (i = 1; i <= NF; i++) {
		b[++n] = $i + 0
		if (n == 3) {
			v = b[1] * 65536 + b[2] * 256 + b[3]
			printf "%s%s%s%s", substr(CH, int(v / 262144) + 1, 1), substr(CH, int(v / 4096) % 64 + 1, 1), substr(CH, int(v / 64) % 64 + 1, 1), substr(CH, v % 64 + 1, 1)
			n = 0
		}
	}
}

END {
	if (n == 1) {
		v = b[1] * 65536
		printf "%s%s==", substr(CH, int(v / 262144) + 1, 1), substr(CH, int(v / 4096) % 64 + 1, 1)
	} else if (n == 2) {
		v = b[1] * 65536 + b[2] * 256
		printf "%s%s%s=", substr(CH, int(v / 262144) + 1, 1), substr(CH, int(v / 4096) % 64 + 1, 1), substr(CH, int(v / 64) % 64 + 1, 1)
	}
	printf "\n"
}
