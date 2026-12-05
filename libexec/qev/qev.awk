# qev.awk -- a qev expression, one word a line on stdin, to one SQL
# statement on stdout.
#
#   term      = constant | head "/:" term... ":/"
#   constant  = "@" text "@"
#   ::/ stands for :/ :/, :::/ for three of them, and so on
#
# Three sorts of terms, told by their place:
#   condition   holds for one line: <field> /: <criterion> :/, since, until,
#               around, worse; joined by and, or, not
#   set         select /: <condition> :/; union, intersect, difference of
#               sets; near, after, before, across /: <duration> <set> :/; a named
#               selector of the directory -v dir= or, for the names of
#               -v names=, of the directory -v own=
#   report      count /: <column>... <set> :/, last /: <column>... <set> :/,
#               book /: <guest> [<chapter>] :/, outermost; around a set or a report: order-by /: <key>...
#               <report> :/ with a key @column@ or desc /: @column@ :/,
#               first /: @n@ <report> :/
#
# A criterion is a constant, or and, or, not of criteria.

function fail(msg) {
	printf "qev: %s\n", msg > "/dev/stderr"
	failed = 1
	exit 1
}
function isconst(t) { return length(t) >= 2 && substr(t, 1, 1) == "@" && substr(t, length(t), 1) == "@" }
function constval(t) { return substr(t, 2, length(t) - 2) }
function shown(t) { return t == "" ? "the end of the expression" : "'" t "'" }
function lit(v) { gsub(/'/, "''", v); return "'" v "'" }

function open(h) {
	if (T[pos] != "/:") fail("'" h "' is a head, after it comes /: -- found " shown(T[pos]) " (a constant is written @" h "@)")
	pos++
}
function close_(h) {
	if (T[pos] != ":/") fail("'" h "' ends with :/ -- found " shown(T[pos]))
	pos++
}
function const(h, what,   t) {
	t = T[pos]
	if (!isconst(t)) fail("'" h "' takes " what " as a constant @...@ -- found " shown(t))
	pos++
	return constval(t)
}

# a duration: 30s 10m 2h 1d
function interval(h, v,   n, u) {
	if (v !~ /^[0-9]+[smhd]$/) fail("'" h "' takes a duration like 30s, 10m, 2h, 1d -- found '" v "'")
	n = substr(v, 1, length(v) - 1); u = substr(v, length(v), 1)
	return "interval '" n " " (u == "s" ? "seconds" : u == "m" ? "minutes" : u == "h" ? "hours" : "days") "'"
}
# a point in time: a duration back from now, a time of today, today,
# yesterday, a date, a date and a time
function moment(h, v) {
	if (v ~ /^[0-9]+[smhd]$/) return "(now() - " interval(h, v) ")"
	if (v == "today") return "current_date::timestamptz"
	if (v == "yesterday") return "(current_date - 1)::timestamptz"
	if (v ~ /^[0-9][0-9]?:[0-9][0-9](:[0-9][0-9])?$/) return "(current_date + time " lit(v) ")"
	if (v ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]([ T][0-9][0-9]?:[0-9][0-9](:[0-9][0-9])?)?$/) return "timestamptz " lit(v)
	fail("'" h "' takes a time: 14:30, today, yesterday, 2026-11-30, '2026-11-30 14:30', or a duration back from now like 2h -- found '" v "'")
}

# a criterion on the column col: a constant (with % a pattern), or and,
# or, not of criteria
function criterion(h, col,   t, s, n) {
	t = T[pos]
	if (isconst(t)) {
		pos++
		t = constval(t)
		return col (index(t, "%") ? " LIKE " : " = ") lit(t)
	}
	if (t == "and" || t == "or") {
		pos++; open(t)
		s = "(" criterion(h, col); n = 1
		while (T[pos] != ":/" && pos <= N) { s = s (t == "and" ? " AND " : " OR ") criterion(h, col); n++ }
		close_(t)
		return s ")"
	}
	if (t == "not") {
		pos++; open(t)
		s = "(NOT " criterion(h, col) ")"
		close_(t)
		return s
	}
	fail("the field '" h "' takes one criterion: a constant @...@, or and, or, not of criteria -- found " shown(t))
}

function condition(   h, s, n, a, b) {
	h = T[pos]
	if (h == "" || h == ":/") fail("a condition is expected (a field like host, or since, until, around, worse, and, or, not) -- found " shown(h))
	if (isconst(h)) fail("a condition is expected, found the constant " h " -- a constant stands inside a field: host /: " h " :/")
	pos++; open(h)
	if (h == "and" || h == "or") {
		s = "(" condition(); n = 1
		while (T[pos] != ":/" && pos <= N) { s = s (h == "and" ? " AND " : " OR ") condition(); n++ }
		s = s ")"
	} else if (h == "not") s = "(NOT " condition() ")"
	else if (h == "since") s = "l.occurred_at >= " moment(h, const(h, "a time"))
	else if (h == "until") s = "l.occurred_at < " moment(h, const(h, "a time"))
	else if (h == "around") {
		a = moment(h, const(h, "a time")); b = interval(h, const(h, "a duration after the time"))
		s = "l.occurred_at BETWEEN " a " - " b " AND " a " + " b
	}
	else if (h == "worse") {
		a = const(h, "a severity")
		if (!(a in SEVERITY)) fail("'worse' takes a severity: emergency, alert, critical, error, warning, notice, info, debug -- found '" a "'")
		s = "l.severity <= (SELECT v.severity FROM event.severity v WHERE v.name = " lit(a) ")"
	}
	else if (h == "host") s = "l.host IN (SELECT h.id FROM event.host h WHERE " criterion(h, "h.name") ")"
	else if (h == "severity") s = "l.severity IN (SELECT v.severity FROM event.severity v WHERE " criterion(h, "v.name") ")"
	else if (h == "facility") s = "l.facility IN (SELECT f.facility FROM event.facility f WHERE " criterion(h, "f.name") ")"
	else if (h == "program") s = criterion(h, "l.program")
	else if (h == "message") s = criterion(h, "l.message")
	else if (h == "app") s = "(l.program LIKE 'session-%' AND " criterion(h, "substr(l.program, 9)") ")"
	else if (h == "x-session") {
		a = const(h, "a guest"); b = const(h, "an application after the guest")
		s = "((l.host IN (SELECT h.id FROM event.host h WHERE h.name = " lit(a) ") AND l.program = " lit("session-" b) ") OR l.program IN (" lit("session-" b "@" a) ", " lit("session-" b "@" a ".wm") "))"
	}
	else fail("no field or condition named '" h "' (qev list names them)")
	close_(h)
	return s
}

function set(   h, s, n, op, d, rel) {
	h = T[pos]
	if (h == "" || h == ":/") fail("a set is expected (select, union, intersect, difference, near, after, before, across, a named selector) -- found " shown(h))
	if (isconst(h)) fail("a set is expected, found the constant " h)
	pos++; open(h)
	if (h == "select") s = "SELECT l.* FROM event.log l WHERE " condition()
	else if (h == "union" || h == "intersect" || h == "difference") {
		op = h == "union" ? "UNION" : h == "intersect" ? "INTERSECT" : "EXCEPT"
		s = "(" set() ")"; n = 1
		while (T[pos] != ":/" && pos <= N) { s = s " " op " (" set() ")"; n++ }
		if (n < 2) fail("'" h "' takes two sets or more")
	}
	else if (h == "near" || h == "after" || h == "before" || h == "across") {
		d = interval(h, const(h, "a duration"))
		if (h == "near") rel = "s.host = l.host AND l.occurred_at BETWEEN s.occurred_at - " d " AND s.occurred_at + " d
		if (h == "after") rel = "s.host = l.host AND l.occurred_at > s.occurred_at AND l.occurred_at <= s.occurred_at + " d
		if (h == "before") rel = "s.host = l.host AND l.occurred_at < s.occurred_at AND l.occurred_at >= s.occurred_at - " d
		if (h == "across") rel = "s.host <> l.host AND l.occurred_at BETWEEN s.occurred_at - " d " AND s.occurred_at + " d
		s = "SELECT l.* FROM event.log l WHERE EXISTS (SELECT 1 FROM (" set() ") s WHERE " rel ")"
	}
	else if (h == "count" || h == "last" || h == "order-by" || h == "first") fail("'" h "' is a report, it stands outermost, around a set")
	else if (h in CONDITION) fail("'" h "' is a condition, a set is expected here -- select /: " h " /: ... :/ :/ makes the set")
	else fail("no set named '" h "' (qev list names them)")
	close_(h)
	return s
}

# a report: what is asked of a set. It leaves the statement in three
# parts: RB its body, RO the order of its lines, RC the columns shown.
# order-by and first take a report and give one, so they nest.
function report(   h, nc, c, i, col, by, keys, n, shown_) {
	h = T[pos]
	if (h == "order-by") {
		pos++; open(h)
		n = 0
		while (isconst(T[pos]) || T[pos] == "desc") {
			if (T[pos] == "desc") { pos++; open("desc"); c = const("desc", "a column"); close_("desc"); keys[++n] = c " DESC" }
			else { c = constval(T[pos++]); keys[++n] = c }
			col[n] = c
		}
		if (n == 0) fail("'order-by' takes the columns to order by, as constants or as desc /: @column@ :/, then a set or a report")
		report()
		for (i = 1; i <= n; i++) if (index(", " RC ", ", ", " col[i] ", ") == 0) fail("'order-by' orders by a column of the answer (" RC ") -- found '" col[i] "'")
		by = ""
		for (i = 1; i <= n; i++) by = by keys[i] ", "
		RO = by RO
		close_(h)
		return
	}
	if (h == "first") {
		pos++; open(h)
		c = const(h, "a number of lines")
		if (c !~ /^[1-9][0-9]*$/) fail("'first' takes a number of lines -- found '" c "'")
		report()
		RB = "SELECT * FROM (\n" RB "\nORDER BY " RO " LIMIT " c "\n) f"
		close_(h)
		return
	}
	if (h == "book") { book(); return }
	nc = 0
	if (h == "count" || h == "last") {
		pos++; open(h)
		while (isconst(T[pos])) {
			c = constval(T[pos++])
			if (h == "count" && !(c in COLUMN)) fail("'count' counts by host, program, severity, message, hour, day -- found '" c "'")
			if (h == "last" && !(c in GROUP)) fail("'last' groups by host, program, severity, message -- found '" c "'")
			col[++nc] = c
		}
		if (nc == 0) fail("'" h "' takes its columns as constants, then a set: " h " /: @host@ @program@ select /: ... :/ :/")
	}
	RB = "SELECT l.occurred_at AS time, h.name AS host, v.name AS severity, l.program, l.message, l.id\nFROM (\n" set() "\n) l JOIN event.host h ON h.id = l.host JOIN event.severity v ON v.severity = l.severity"
	if (!nc) { RC = "time, host, severity, program, message"; RO = "time, id"; return }
	close_(h)
	by = ""; RC = ""; keys[0] = ""
	for (i = 1; i <= nc; i++) {
		c = col[i]
		by = by (i > 1 ? ", " : "") (c == "hour" ? "date_trunc('hour', time) AS hour" : c == "day" ? "date_trunc('day', time) AS day" : c)
		RC = RC (i > 1 ? ", " : "") c
		keys[0] = keys[0] (i > 1 ? ", " : "") i
	}
	RB = "SELECT " by ", " (h == "last" ? "max(time) AS last, " : "") "count(*) AS lines FROM (\n" RB "\n) r GROUP BY " keys[0]
	RO = (h == "last" ? "last" : "lines DESC") ", " RC
	RC = RC (h == "last" ? ", last" : "") ", lines"
}

# the book of a guest: book /: @guest@ :/ names the chapters with their
# lines and the time of the last one; book /: @guest@ @chapter@ :/ gives
# the lines of one chapter. A chapter is one event table: what the host
# measured about the guest (the tables guest_*, the guest named in the
# line) or what the guest's spy said (the tables spy_*, the guest the
# machine that delivered).
function whose(c, g) { return CHAPTER_TABLE[c] ~ /^guest_/ ? "t.guest = " lit(g) : "t.host IN (SELECT h.id FROM event.host h WHERE h.name = " lit(g) ")" }
function book(   g, c, i) {
	pos++; open("book")
	g = const("book", "a guest")
	if (!isconst(T[pos])) {
		close_("book")
		RB = ""
		for (i = 1; i <= NCHAPTER; i++) {
			c = CHAPTER[i]
			RB = RB (i > 1 ? "\nUNION ALL\n" : "") "SELECT " i " AS number, " lit(c) " AS chapter, count(*) AS lines, max(t.occurred_at) AS last FROM event." CHAPTER_TABLE[c] " t WHERE " whose(c, g)
		}
		RC = "chapter, lines, last"; RO = "number"
		return
	}
	c = constval(T[pos++])
	if (!(c in CHAPTER_TABLE)) fail("'book' takes a chapter: " CHAPTERS " -- found '" c "'")
	close_("book")
	RB = "SELECT t.occurred_at AS time, " CHAPTER_COLUMNS[c] ", t.id FROM event." CHAPTER_TABLE[c] " t WHERE " whose(c, g)
	RC = "time, " CHAPTER_COLUMNS[c]; RO = "time, id"
}
function chapter(name, table, columns) { CHAPTER[++NCHAPTER] = name; CHAPTER_TABLE[name] = table; CHAPTER_COLUMNS[name] = columns; CHAPTERS = CHAPTERS (NCHAPTER > 1 ? ", " : "") name }

# the file of a named selector: a line of description (# ...), a line of
# parameters (name or name=default), then the expression; a word that
# is a parameter and no head (no /: after it) stands for the constant given
function load(name,   file, line, n, i, w, c, k, m) {
	file = dir "/" name
	if ((getline line < file) <= 0) {
		close(file)
		if (!(name in OWN)) return 0
		file = own "/" name
		if ((getline line < file) <= 0) fail("the selector '" name "' of " own " has no line of description")
	}
	if ((getline line < file) <= 0) fail("the selector '" name "' has no line of parameters")
	NP[name] = split(line, w, /[ \t]+/)
	if (line ~ /^[ \t]*$/) NP[name] = 0
	for (i = 1; i <= NP[name]; i++) {
		k = index(w[i], "=")
		PN[name, i] = k ? substr(w[i], 1, k - 1) : w[i]
		PH[name, i] = k ? 1 : 0
		PD[name, i] = k ? substr(w[i], k + 1) : ""
	}
	n = 0; c = ""
	while ((getline line < file) > 0) {
		k = split(line, w, /[ \t]+/)
		for (i = 1; i <= k; i++) {
			if (w[i] == "") continue
			if (c != "") { c = c " " w[i]; if (substr(w[i], length(w[i]), 1) == "@") { BODY[name, ++n] = c; c = "" } continue }
			if (substr(w[i], 1, 1) == "@" && !isconst(w[i])) { c = w[i]; continue }
			if (w[i] ~ /^:+\/$/) for (m = length(w[i]); m > 1; m--) BODY[name, ++n] = ":/"
			else BODY[name, ++n] = w[i]
		}
	}
	if (c != "") fail("the selector '" name "' has a constant that does not end: " c)
	close(file)
	NB[name] = n
	return 1
}

# named selectors put in place, until none is left
function expand(   i, j, k, m, name, na, arg, an, out, no, v, p, depth, level, found) {
	for (depth = 0; depth < 32; depth++) {
		found = 0
		for (i = 1; i < N; i++) {
			name = T[i]
			if (isconst(name) || T[i + 1] != "/:" || (name in BUILTIN) || name !~ /^[a-z][a-z0-9-]*$/) continue
			if (!(name in NB) && !load(name)) continue
			found = 1
			na = 0
			for (j = i + 2; j <= N && T[j] != ":/"; j++) {
				na++; an[na] = 0
				if (isconst(T[j])) { arg[na, ++an[na]] = T[j]; continue }
				if (T[j + 1] != "/:") fail("the selector '" name "' takes constants @...@ and terms -- found " shown(T[j]))
				level = 0
				for (; j <= N; j++) {
					arg[na, ++an[na]] = T[j]
					if (T[j] == "/:") level++
					if (T[j] == ":/" && --level == 0) break
				}
			}
			if (j > N) fail("'" name "' ends with :/ -- found the end of the expression")
			if (na > NP[name]) fail("the selector '" name "' takes " NP[name] " arguments, " na " are given (qev show " name ")")
			for (k = 1; k <= NP[name]; k++) {
				if (k <= na) VAL[PN[name, k]] = k
				else if (PH[name, k]) { VAL[PN[name, k]] = k; an[k] = 1; arg[k, 1] = "@" PD[name, k] "@" }
				else fail("the selector '" name "' takes '" PN[name, k] "' and has no default for it (qev show " name ")")
			}
			no = 0
			for (k = 1; k < i; k++) out[++no] = T[k]
			for (k = 1; k <= NB[name]; k++) {
				v = BODY[name, k]
				if ((v in VAL) && BODY[name, k + 1] != "/:") for (m = 1; m <= an[VAL[v]]; m++) out[++no] = arg[VAL[v], m]
				else out[++no] = v
			}
			for (k = j + 1; k <= N; k++) out[++no] = T[k]
			for (p in VAL) delete VAL[p]
			for (k = 1; k <= no; k++) T[k] = out[k]
			for (k = no + 1; k <= N; k++) delete T[k]
			N = no
			break
		}
		if (!found) return
	}
	fail("named selectors nest deeper than 32, one of them names itself")
}

BEGIN {
	chapter("run", "guest_run", "phase, run, image, image_sha256, specification_sha256, chain")
	chapter("specification", "guest_specification", "run, line_number, line")
	chapter("file", "guest_file", "run, phase, change, path, type, size, mode, sha256")
	chapter("decoy", "guest_decoy", "run, path, finding")
	chapter("sample", "spy_sample", "period, reason, load_one, load_five, load_fifteen, process_count, memory_used, memory_free, swap_used, swap_free")
	chapter("interface", "spy_interface", "name, bytes_in, packets_in, bytes_out, packets_out")
	chapter("process", "spy_process", "pid, parent, user_name, started_at, program, sha256, arguments")
	chapter("usage", "spy_usage", "pid, cpu, memory, program")
	chapter("connection", "spy_connection", "pid, user_name, command, protocol, local_address, remote_address")
	chapter("login", "spy_login", "user_name, terminal, origin, since")
	chapter("mount", "spy_mount", "device, path, type, options")
	chapter("module", "spy_module", "name")
	chapter("disk", "spy_file", "change, path, size, mode, owner, sha256")
	split("book select union intersect difference near after before across count last order-by first desc and or not since until around worse host severity facility program message app", w, " ")
	for (i in w) BUILTIN[w[i]] = 1
	split("and or not since until around worse host severity facility program message app", w, " ")
	for (i in w) CONDITION[w[i]] = 1
	split("emergency alert critical error warning notice info debug", w, " ")
	for (i in w) SEVERITY[w[i]] = 1
	split("host program severity message hour day", w, " ")
	for (i in w) COLUMN[w[i]] = 1
	split("host program severity message", w, " ")
	for (i in w) GROUP[w[i]] = 1
	n = split(names, w, " ")
	for (i = 1; i <= n; i++) {
		if (w[i] !~ /^[a-z][a-z0-9-]*$/) fail("'" w[i] "' in " own " is no name of a selector (a small letter, then small letters, digits, -)")
		if (w[i] in BUILTIN) fail("'" w[i] "' in " own " has the name of a head of qev")
		if ((getline line < (dir "/" w[i])) > 0) fail("the selector '" w[i]"' stands in " own " and in " dir)
		close(dir "/" w[i])
		OWN[w[i]] = 1
	}
}
{ if ($0 ~ /^:+\/$/) for (i = length($0); i > 1; i--) T[++N] = ":/"; else T[++N] = $0 }
END {
	if (failed) exit 1
	if (N == 0) fail("no expression")
	expand()
	pos = 1
	report()
	if (pos <= N) fail("the expression is complete before " shown(T[pos]))
	printf "SELECT %s FROM (\n%s\n) q ORDER BY %s;\n", RC, RB, RO
}
