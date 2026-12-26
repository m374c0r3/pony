# last-message.awk — emit the last assistant message content (or last non-empty content).
{
	role = jgetstr($0, "role")
	c = jgetstr($0, "content")
	if (c != "") {
		last_any = c
		if (role == "assistant") last = c
	}
}
END { printf "%s", (last != "" ? last : last_any) }
