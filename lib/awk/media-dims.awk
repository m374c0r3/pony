# media-dims.awk — extract raster image dimensions from a byte stream
# (decimal bytes produced by `od -An -v -tu1`, limited to the header area).
# Output: "WIDTH HEIGHT" or "0 0" when unknown.

function at(i) { return (i >= 1 && i <= n) ? B[i] : 0 }
function be32(i) { return at(i) * 16777216 + at(i + 1) * 65536 + at(i + 2) * 256 + at(i + 3) }
function le32(i) { return at(i) + at(i + 1) * 256 + at(i + 2) * 65536 + at(i + 3) * 16777216 }
function le16(i) { return at(i) + at(i + 1) * 256 }

BEGIN { n = 0; W = 0; H = 0 }

{
	for (i = 1; i <= NF; i++) {
		B[++n] = $i + 0
		if (n >= 65536) exit
	}
}

END {
	if (n >= 24 && at(1) == 137 && at(2) == 80 && at(3) == 78 && at(4) == 71 && at(5) == 13 && at(6) == 10 && at(7) == 26 && at(8) == 10) {
		W = be32(17); H = be32(21)
	} else if (n >= 10 && at(1) == 71 && at(2) == 73 && at(3) == 70 && at(4) == 56) {
		W = le16(7); H = le16(9)
	} else if (n >= 26 && at(1) == 66 && at(2) == 77) {
		W = le32(19); H = le32(23)
	} else if (n >= 4 && at(1) == 255 && at(2) == 216) {
		for (i = 3; i + 8 <= n; i++) {
			if (at(i) != 255) continue
			while (i <= n && at(i) == 255) i++
			m = at(i)
			if (m == 216 || m == 217) continue
			if (m >= 208 && m <= 215) continue
			if (m == 218) break
			len = at(i + 1) * 256 + at(i + 2)
			if ((m >= 192 && m <= 195) || (m >= 197 && m <= 199) || (m >= 201 && m <= 203) || (m >= 205 && m <= 207)) {
				W = at(i + 6) * 256 + at(i + 7)
				H = at(i + 4) * 256 + at(i + 5)
				break
			}
			if (len < 2) break
			i += len
		}
	} else if (n >= 16 && at(1) == 82 && at(2) == 73 && at(3) == 70 && at(4) == 70 && at(9) == 87 && at(10) == 69 && at(11) == 66 && at(12) == 80) {
		if (n >= 30 && at(13) == 86 && at(14) == 80 && at(15) == 56 && at(16) == 88) {
			W = 1 + at(25) + at(26) * 256 + at(27) * 65536
			H = 1 + at(28) + at(29) * 256 + at(30) * 65536
		} else if (n >= 30 && at(13) == 86 && at(14) == 80 && at(15) == 56 && at(16) == 32) {
			W = (at(27) + at(28) * 256) % 16384
			H = (at(29) + at(30) * 256) % 16384
		} else if (n >= 25 && at(13) == 86 && at(14) == 80 && at(15) == 56 && at(16) == 76) {
			v = at(22) + at(23) * 256 + at(24) * 65536 + at(25) * 16777216
			W = 1 + (v % 16384)
			H = 1 + (int(v / 16384) % 16384)
		}
	}
	printf "%d %d\n", W, H
}
