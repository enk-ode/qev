#!/bin/sh
# test-qev.sh -- qev against a PostgreSQL of the test: an instance of an
# ordinary user under a directory of the test, the schema of the event
# store, two machines and a handful of lines. What it asserts stands at
# the end; every line names what was looked at.
#
#   EVENTSTORE_SCHEMA=<schema.sql> sh test/test-qev.sh
#                             POSTGRES_BIN and POSTGRES_LIB name
#                             PostgreSQL when it is not installed
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
[ -r "${EVENTSTORE_SCHEMA:-}" ] || { echo "test-qev: EVENTSTORE_SCHEMA names the schema.sql of the event store"; exit 1; }
: "${POSTGRES_BIN:=/usr/local/bin}"
: "${POSTGRES_LIB:=/usr/local/lib}"
LD_LIBRARY_PATH=$POSTGRES_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
export LD_LIBRARY_PATH
dir=$(mktemp -d /var/tmp/test-qev.XXXXXX) || exit 1
failed=0
ok() { echo "ok: $1"; }
nok() { echo "FAILED: $1"; failed=$((failed + 1)); }
trap '"$POSTGRES_BIN/pg_ctl" -D "$dir/data" -m immediate stop > /dev/null 2>&1; rm -rf "$dir"' EXIT
mkdir -p "$dir/home/.qev/selector"
qev() { HOME=$dir/home QEV_CONF=$dir/qev.conf sh "$root/bin/qev" "$@"; }
# says <what> <pattern> <expression>...: the error of the expression matches
says() {
	what=$1; pattern=$2; shift 2
	qev explain "$@" > "$dir/out" 2> "$dir/err" && { nok "$what (no error)"; return; }
	grep -q -e "$pattern" "$dir/err" && ok "$what" || { nok "$what: $(cat "$dir/err")"; }
}

# --- the language, without a database

qev explain select /: and /: host /: @caledonia@ :/ app /: @idea@ :/ :/ :/ > "$dir/out" 2> "$dir/err" \
&& grep -q "h.name = 'caledonia'" "$dir/out" && grep -q "substr(l.program, 9) = 'idea'" "$dir/out" && [ "$(grep -c ';' "$dir/out")" = 1 ] \
&& ok "an expression becomes one statement" || nok "an expression becomes one statement: $(cat "$dir/out" "$dir/err")"
qev explain session caledonia idea > "$dir/out" 2> "$dir/err" \
&& grep -qF "h.name = 'caledonia') AND l.program = 'session-idea') OR l.program IN ('session-idea@caledonia', 'session-idea@caledonia.wm')" "$dir/out" \
&& ok "x-session: both sides of an x session, the guest's and the host's" || nok "x-session: $(cat "$dir/out" "$dir/err")"
says "x-session takes a guest and an application" "'x-session' takes an application after the guest as a constant" select /: x-session /: @caledonia@ :/ :/
says "a bare word is no constant" "found 'caledonia'" select /: host /: caledonia :/ :/
says "a field takes one criterion" "'host' ends with :/ -- found '@b@'" select /: host /: @a@ @b@ :/ :/
says "a constant is no condition" "a condition is expected, found the constant @a@" select /: @a@ :/
says "a condition is no set" "'host' is a condition, a set is expected" union /: host /: @a@ :/ host /: @b@ :/ :/
says "union takes two sets" "'union' takes two sets or more" union /: select /: host /: @a@ :/ :/ :/
says "an unknown head is named" "no set named 'slect'" slect /: host /: @a@ :/ :/
says "an expression that does not end" "ends with :/ -- found the end" select /: host /: @a@ :/
says "words after the expression" "complete before '@x@'" select /: host /: @a@ :/ :/ @x@
says "a duration is checked" "takes a duration like 30s" near /: @soon@ select /: host /: @a@ :/ :/ :/
says "a time is checked" "takes a time" select /: since /: @sometime@ :/ :/
says "a severity is one of the eight names" "takes a severity: emergency" select /: worse /: @bad@ :/ :/
says "count names its columns" "counts by host, program" count /: @colour@ select /: host /: @a@ :/ :/ :/
says "a named selector says what it lacks" "takes 'guest' and has no default" tail /: :/
qev explain select /: message /: "@it's; drop table x@" :/ :/ 2> "$dir/err" | grep -q "l.message = 'it''s; drop table x'" \
&& ok "an apostrophe in a constant stays inside the constant" || nok "an apostrophe in a constant stays inside the constant"
qev explain select /: host /: or /: @a@ not /: @b%@ :/ :/ :/ :/ 2> "$dir/err" | grep -q "(h.name = 'a' OR (NOT h.name LIKE 'b%'))" \
&& ok "and, or, not join criteria inside a field; % makes a pattern" || nok "and, or, not join criteria inside a field: $(cat "$dir/err")"
[ "$(qev explain tail caledonia)" = "$(qev explain tail /: @caledonia@ :/)" ] && qev explain tail caledonia | grep -q "interval '10 minutes'" \
&& ok "plain words after a name are its constants; a default fills what is not given" || nok "plain words after a name are its constants"
qev list | grep -q "^  start-error guest app time window=15m  *what was written" && qev list | grep -q "^  near /: @duration@ <set> :/" && qev | grep -q "^named selectors" \
&& ok "list names heads and named selectors with their data; no argument lists" || nok "list"
printf '%s\n' '# the lines of a program on a machine' 'guest program' 'select /: and /: host /: guest :/ program /: program :::/' > "$dir/home/.qev/selector/of"
printf '%s\n' '# the lines of a set and what followed them' 'lines within=10m' 'union /: lines after /: within lines ::/' > "$dir/home/.qev/selector/with-after"
qev list | grep -q "^  of guest program  *the lines of a program" && qev show of | grep -q "^guest program$" \
&& ok "list and show know the selectors of ~/.qev/selector" || nok "list and show know the selectors of ~/.qev/selector"
[ "$(qev explain with-after /: of /: @alpha@ @job@ :/ @5m@ :/)" = "$(qev explain union /: select /: and /: host /: @alpha@ :/ program /: @job@ :::/ after /: @5m@ select /: and /: host /: @alpha@ :/ program /: @job@ :::/ ::/)" ] \
&& ok "an argument of a selector is a constant or a term; a selector of the user takes a selector as its argument" || nok "an argument of a selector is a constant or a term: $(qev explain with-after /: of /: @alpha@ @job@ :/ @5m@ :/ 2>&1)"
qev explain context /: with-after /: sequence /: @a@ @b@ ::/ :/ > /dev/null 2> "$dir/err" \
&& ok "selectors of the package and of the user nest in one expression" || nok "selectors nest: $(cat "$dir/err")"
: > "$dir/home/.qev/selector/tail"
says "a name stands in one of the two directories" "the selector 'tail' stands in" select /: host /: @a@ ::/
rm "$dir/home/.qev/selector/tail"; : > "$dir/home/.qev/selector/near"
says "a selector does not take the name of a head" "'near' in .* has the name of a head" select /: host /: @a@ ::/
rm "$dir/home/.qev/selector/near"
says "a bare word is no argument of a selector" "takes constants @...@ and terms -- found 'x'" tail /: x :/
qev show ../../../bin/qev 2>&1 | grep -q "is no name of a selector" && ! qev show ../../../bin/qev > /dev/null 2>&1 \
&& ok "show takes a name, no path" || nok "show takes a name, no path"
qev show sequence | grep -q "^intersect /: select /: message /: second :/ :/ after" && ok "show prints the file of a selector" || nok "show"
: > "$dir/qev.conf"
qev select /: host /: @a@ :/ :/ 2>&1 | grep -q "names no database" && ok "without a database the run says what etc/qev.conf holds" || nok "without a database"

# --- against the event store

"$POSTGRES_BIN/initdb" -D "$dir/data" -U postgres --auth-local=trust --auth-host=reject --encoding=UTF8 --locale=C > "$dir/initdb.log" 2>&1 || { cat "$dir/initdb.log"; exit 1; }
mkdir "$dir/socket"
"$POSTGRES_BIN/pg_ctl" -D "$dir/data" -l "$dir/postgres.log" -w -o "-c listen_addresses= -c unix_socket_directories=$dir/socket" start > /dev/null 2>&1 || { cat "$dir/postgres.log"; exit 1; }
psql() { "$POSTGRES_BIN/psql" -h "$dir/socket" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
psql -U postgres -d postgres -c "CREATE DATABASE events" || exit 1
super() { psql -U postgres -d events "$@"; }
super -f "$EVENTSTORE_SCHEMA" > "$dir/schema.log" 2>&1 || { cat "$dir/schema.log"; exit 1; }
key='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFakeFakeFakeFakeFakeFakeFakeFakeFakeFakeFake'
super -c "select keeper.host_admit('alpha', '192.0.2.1', '${key}One')" > "$dir/admit.log" 2>&1 && super -c "select keeper.host_admit('beta', '192.0.2.2', '${key}Two')" >> "$dir/admit.log" 2>&1 || { nok "admit"; cat "$dir/admit.log"; }
super > "$dir/insert.log" 2>&1 <<'EOF' || { nok "the lines of the test"; cat "$dir/insert.log"; }
INSERT INTO event.log (host, uuid, occurred_at, facility, severity, program, message)
SELECT h.id, gen_random_uuid(), now() - back, facility, severity, program, message
FROM (VALUES
	('alpha', interval '120 minutes', 1, 6, 'cron', '(root) CMD (true)'),
	('alpha', interval '60 minutes', 1, 6, 'job', 'A started'),
	('alpha', interval '55 minutes', 1, 6, 'job', 'B ran'),
	('alpha', interval '30 minutes', 1, 6, 'job', 'B ran'),
	('alpha', interval '5 minutes', 1, 3, 'session-idea', 'failed to create socket'),
	('alpha', interval '5 minutes' - interval '10 seconds', 1, 6, 'sshd', 'Accepted publickey for alice'),
	('beta', interval '55 minutes' - interval '2 seconds', 14, 4, 'kernel', 'pf blocked'),
	('beta', interval '20 minutes', 1, 6, 'job', 'B ran')
) AS t (host_name, back, facility, severity, program, message) JOIN event.host h ON h.name = t.host_name;
EOF
printf '%s\n' "sql LD_LIBRARY_PATH=$POSTGRES_LIB $POSTGRES_BIN/psql -h $dir/socket -U reader -d events -X -q -At --csv -v ON_ERROR_STOP=1 -c \"\$1\"" > "$dir/qev.conf"
# gives <what> <expected, lines joined by |> <expression>...: host,program,message of the answer
gives() {
	what=$1; expected=$2; shift 2
	got=$(qev "$@" 2> "$dir/err" | awk -F, '{ printf "%s%s %s %s", (NR > 1 ? "|" : ""), $2, $4, $5 }')
	[ "$got" = "$expected" ] && ok "$what" || nok "$what: got '$got' $(cat "$dir/err")"
}
gives "select: conditions joined by and" "alpha session-idea failed to create socket" \
	select /: and /: host /: @alpha@ :/ app /: @idea@ :/ :/ :/
gives "a criterion of or inside a field, not on a field" "beta kernel pf blocked|beta job B ran" \
	select /: and /: host /: or /: @alpha@ @beta@ :/ :/ not /: host /: @alpha@ :/ :/ :/ :/
gives "since and until bound the time" "alpha job A started|alpha job B ran|beta kernel pf blocked" \
	select /: and /: since /: @70m@ :/ until /: @40m@ :/ :/ :/
gives "worse: that severity and worse" "alpha session-idea failed to create socket" \
	select /: worse /: @error@ :/ :/
gives "near: the same machine around the lines of a set" "alpha session-idea failed to create socket|alpha sshd Accepted publickey for alice" \
	near /: @30s@ select /: message /: @%socket%@ :/ :/ :/
gives "across: the other machines around the lines of a set" "beta kernel pf blocked" \
	across /: @5s@ select /: and /: host /: @alpha@ :/ message /: "@B ran@" :/ :/ :/ :/
gives "after and intersect: B that follows A on the same machine, and no other B" "alpha job B ran" \
	intersect /: select /: message /: "@B ran@" :/ :/ after /: @10m@ select /: message /: "@A started@" :/ :/ :/ :/
gives "before: A that precedes B on the same machine; ::/ and :::/ close two and three terms" "alpha job A started" \
	intersect /: select /: message /: "@A started@" ::/ before /: @10m@ select /: message /: "@B ran@" :::/ :/
gives "logins: what sshd accepted" "alpha sshd Accepted publickey for alice" logins
gives "facility: the lines of a facility by name" "beta kernel pf blocked" select /: facility /: @console@ :/ :/
gives "console: what went to the console of a machine" "beta kernel pf blocked" console beta 3h
gives "grep: a pattern of the text on all machines" "beta kernel pf blocked" grep "%blocked%"
gives "lead-up: the errors of a machine and what it wrote before them" "alpha job B ran|alpha session-idea failed to create socket" lead-up alpha 40m
gives "session: an application in a guest" "alpha session-idea failed to create socket" session alpha idea
gives "the same as a named selector, its data as plain words" "alpha job B ran" \
	sequence "A started" "B ran"
gives "difference: the first set without the others" "alpha cron (root) CMD (true)|alpha session-idea failed to create socket|alpha sshd Accepted publickey for alice" \
	difference /: select /: host /: @alpha@ :/ :/ select /: program /: @job@ :/ :/ :/
gives "union of sets, each line once" "alpha job A started|alpha job B ran|alpha job B ran|beta job B ran" \
	union /: select /: program /: @job@ :/ :/ select /: message /: "@B ran@" :/ :/ :/
gives "a named selector inside an expression" "alpha session-idea failed to create socket" \
	intersect /: tail /: @alpha@ @3h@ :/ select /: severity /: @error@ :/ :/ :/
[ "$(qev count /: @host@ select /: since /: @3h@ :/ :/ :/ 2> "$dir/err" | tr '\n' ' ')" = "alpha,6 beta,2 " ] \
&& ok "count: the lines of a set by a column" || nok "count: $(qev count /: @host@ select /: since /: @3h@ :/ :/ :/ 2>&1)"
gives "order-by: the lines by a column of the answer, desc turns it" "beta job B ran|beta kernel pf blocked" \
	order-by /: desc /: @time@ :/ select /: host /: @beta@ :::/
[ "$(qev first /: @2@ order-by /: desc /: @lines@ :/ @host@ count /: @host@ @program@ select /: since /: @3h@ :::::/ 2> "$dir/err" | tr '\n' ' ')" = "alpha,job,3 alpha,cron,1 " ] \
&& ok "first and order-by stand around a report and nest" || nok "first and order-by around a report: $(cat "$dir/err")"
[ "$(qev order-by /: @program@ first /: @2@ order-by /: desc /: @time@ :/ select /: host /: @alpha@ :::::/ 2> "$dir/err" | awk -F, '{ printf "%s|", $4 }')" = "session-idea|sshd|" ] \
&& ok "order-by around first orders what first left" || nok "order-by around first: $(cat "$dir/err")"
[ "$(qev laziest-host 3h 2> "$dir/err" | awk -F, '{ printf "%s %s|", $1, $3 }')" = "beta 2|alpha 6|" ] \
&& ok "laziest-host: the last line of every machine, the longest silent first" || nok "laziest-host: $(cat "$dir/err")"
says "order-by names the columns of the answer" "orders by a column of the answer (host, lines)" order-by /: @program@ count /: @host@ errors /: :::/
says "a report stands outermost" "'count' is a report, it stands outermost" union /: count /: @host@ errors /: ::/ errors /: ::/
says "first takes a number" "'first' takes a number of lines" first /: @x@ errors /: ::/
[ "$(qev laziest 3h 2> "$dir/err" | awk -F, '{ printf "%s %s %s|", $1, $2, $4 }')" = "alpha cron 1|beta kernel 1|alpha job 3|beta job 1|alpha session-idea 1|alpha sshd 1|" ] \
&& ok "last: the last line by machine and program, the longest silent first" || nok "last: $(qev laziest 3h 2>&1)"
says "last names its columns" "'last' groups by host, program" last /: @hour@ select /: host /: @a@ :/ :/ :/
[ "$(qev count /: @host@ @program@ select /: program /: @job@ :/ :/ :/ 2> "$dir/err" | tr '\n' ' ')" = "alpha,job,3 beta,job,1 " ] \
&& ok "count by two columns" || nok "count by two columns: $(cat "$dir/err")"
qev start-error alpha idea "$(date -v-5M '+%H:%M')" > "$dir/out" 2> "$dir/err" && grep -q "failed to create socket" "$dir/out" && grep -q "Accepted publickey for alice" "$dir/out" \
&& ok "start-error: guest, application and an approximate time give the session's lines and the guest around them" || nok "start-error: $(cat "$dir/out" "$dir/err")"

# --- the role of the readers: what qev names, and nothing else
as_reader() { LD_LIBRARY_PATH=$POSTGRES_LIB "$POSTGRES_BIN/psql" -h "$dir/socket" -U reader -d events -X -q -At -v ON_ERROR_STOP=1 -c "$1" 2>&1; }
as_reader "INSERT INTO event.log (host, uuid, occurred_at, facility, severity, program, message) SELECT host, gen_random_uuid(), now(), 1, 6, 'x', 'x' FROM event.log LIMIT 1" | grep -q -e "permission denied" -e "read-only" \
&& as_reader "DELETE FROM event.log" | grep -q -e "permission denied" -e "read-only" \
&& ok "the role reader writes nothing" || nok "the role reader writes nothing"
as_reader "SELECT public_key FROM event.host" | grep -q "permission denied" && as_reader "SELECT * FROM event.reader" | grep -q "permission denied" \
&& as_reader "SELECT * FROM event.sysdiag" | grep -q "permission denied" && as_reader "SELECT keeper.reader_admit('x', '192.0.2.9', 'ssh-ed25519 AAAA')" | grep -q "permission denied" \
&& ok "the role reader reads no key, no reader, no table qev does not name, and admits nobody" || nok "the role reader reads too much"

# --- qevd: one call of qev for a reader, its words one a line on stdin
printf '%s\n' 'QEVD_WORDS=40' 'QEVD_WORD_BYTES=64' 'QEVD_MEMORY=262144' "QEVD_LOGGER=sh $dir/logger" > "$dir/qevd.conf"
printf '%s\n' 'shift; echo "$*" >> '"$dir/calls" > "$dir/logger"
qevd() { HOME=$dir/home QEV_CONF=$dir/qev.conf QEVD_CONF=$dir/qevd.conf sh "$root/libexec/qev/qevd" "$@"; }
printf '%s\n' "qevd HOME=$dir/home QEV_CONF=$dir/qev.conf QEVD_CONF=$dir/qevd.conf sh $root/libexec/qev/qevd probe" > "$dir/remote.conf"
remote() { HOME=$dir/elsewhere QEV_CONF=$dir/remote.conf sh "$root/bin/qev" "$@"; }
[ -n "$(qev logins)" ] && [ "$(remote logins)" = "$(qev logins)" ] && [ "$(remote select /: message /: "@B ran@" ::/)" = "$(qev select /: message /: "@B ran@" ::/)" ] \
&& ok "qevd answers a call as qev does: a named selector, an expression with a blank in a constant" || nok "qevd answers a call as qev does: $(remote logins 2>&1)"
remote list | grep -q "^  of guest program" && remote show of | grep -q "^guest program$" && remote explain logins | grep -q "^SELECT" \
&& ok "list, show and explain are asked of qevd: the selectors are those of its machine" || nok "list, show and explain are asked of qevd"
grep -q "^probe: qev select /: message /: @B ran@ ::/$" "$dir/calls" && ok "qevd writes every call with the name of the reader" || nok "qevd writes every call: $(cat "$dir/calls")"
remote select /: host /: "@$(printf '%080d' 0)@" ::/ 2>&1 | grep -q "a word has 64 bytes at most" && grep -q "^probe: refused: a word has 64" "$dir/calls" \
&& ok "qevd refuses a word over the length and reports it" || nok "qevd refuses a word over the length"
remote union /: $(i=0; while [ $i -lt 20 ]; do printf 'errors /: :/ '; i=$((i + 1)); done) :/ 2>&1 | grep -q "a call has 40 words at most" \
&& ok "qevd refuses a call over the number of words" || nok "qevd refuses a call over the number of words"
echo list | (SSH_ORIGINAL_COMMAND="psql events"; export SSH_ORIGINAL_COMMAND; qevd probe) 2>&1 | grep -q "the call comes on stdin" && echo list | qevd 2>&1 | grep -q "no reader named" \
&& echo list | qevd probe more 2>&1 | grep -q "nothing else" \
&& ok "qevd takes no command of ssh, and the name of the reader only" || nok "qevd takes no command of ssh"
printf '%s\n' "select" "/:" "message" "/:" "@x'; DROP TABLE event.log; --@" "::/" | qevd probe > "$dir/out" 2> "$dir/err"; [ "$(qev count /: @host@ select /: since /: @3h@ :::/ | tr '\n' ' ')" = "alpha,6 beta,2 " ] \
&& ok "what a reader sends as a constant stays a constant" || nok "what a reader sends as a constant stays a constant: $(cat "$dir/err")"
for word in "@\\! touch $dir/escaped@" "@'; \\! touch $dir/escaped@" "@\$(touch $dir/escaped)@" "@\`touch $dir/escaped\`@" "@:'HOME'@" "@x@; touch $dir/escaped" "-f$dir/escaped" "\\! touch $dir/escaped"; do
	remote select /: message /: "$word" ::/ > /dev/null 2>&1
	remote grep "$word" > /dev/null 2>&1
	remote show "$word" > /dev/null 2>&1
	remote "$word" > /dev/null 2>&1
done
[ ! -e "$dir/escaped" ] && [ "$(remote select /: message /: "@\\! true@" ::/ 2>&1)" = "" ] && [ "$(remote explain select /: message /: "@:'HOME'@" ::/ | grep -c "l.message = ':''HOME'''")" = 1 ] \
&& ok "no word of a reader reaches a shell or a command of psql: backslash commands, substitutions, variables, options" || nok "a word of a reader reached a shell: $(ls "$dir/escaped" 2>&1) $(remote select /: message /: "@\\! true@" ::/ 2>&1)"
# the book of a guest: the host's chapters name the guest in the line, the
# spy's chapters are what the guest itself delivered
super -c "INSERT INTO event.guest_run (host, uuid, occurred_at, guest, run, phase, image, image_sha256, specification_sha256, chain) SELECT id, gen_random_uuid(), now() - interval '2 minutes', 'beta', '11111111-1111-1111-1111-111111111111', 'start', 'img:x:v1', '-', repeat('a', 64), repeat('b', 64) FROM event.host WHERE name = 'alpha'" \
&& super -c "INSERT INTO event.guest_run (host, uuid, occurred_at, guest, run, phase, image, image_sha256, specification_sha256, chain) SELECT id, gen_random_uuid(), now(), 'beta', '11111111-1111-1111-1111-111111111111', 'stop', 'img:x:v1', '-', repeat('a', 64), repeat('c', 64) FROM event.host WHERE name = 'alpha'" \
&& super -c "INSERT INTO event.spy_module (host, uuid, occurred_at, name) SELECT id, gen_random_uuid(), now(), 'zfs.ko' FROM event.host WHERE name = 'beta'" \
&& super -c "INSERT INTO event.spy_module (host, uuid, occurred_at, name) SELECT id, gen_random_uuid(), now(), 'other.ko' FROM event.host WHERE name = 'alpha'" || nok "book: lines"
[ "$(qev book beta run 2> "$dir/err" | cut -d, -f2,3,4 | tr '\n' ' ')" = "start,11111111-1111-1111-1111-111111111111,img:x:v1 stop,11111111-1111-1111-1111-111111111111,img:x:v1 " ] \
&& ok "book: the chapter run of a guest, what the host wrote about it, in the order of time" || nok "book run: $(qev book beta run 2>&1)"
[ "$(qev book beta module 2> "$dir/err" | cut -d, -f2)" = "zfs.ko" ] && ok "book: a chapter of the spy holds what the guest itself delivered" || nok "book module: $(qev book beta module 2>&1)"
[ "$(qev book beta 2> "$dir/err" | cut -d, -f1,2 | tr '\n' ' ')" = "run,2 specification,0 file,0 decoy,0 sample,0 interface,0 process,0 usage,0 connection,0 login,0 mount,0 module,1 disk,0 " ] \
&& ok "book: without a chapter, every chapter with its lines" || nok "book: $(qev book beta 2>&1)"
[ "$(qev first /: @1@ order-by /: desc /: @time@ :/ book /: @beta@ @run@ :::/ 2> "$dir/err" | cut -d, -f2)" = "stop" ] && ok "book: a chapter is a report, order-by and first stand around it" || nok "book first: $(qev first /: @1@ order-by /: desc /: @time@ :/ book /: @beta@ @run@ :::/ 2>&1)"
[ "$(env -u HOME QEV_CONF="$dir/qev.conf" sh "$root/bin/qev" book beta module 2> "$dir/err" | cut -d, -f2)" = "zfs.ko" ] && ok "a call without HOME is answered: it has no selectors of its own" || nok "without HOME: $(cat "$dir/err")"
says "book names its chapters" "'book' takes a chapter: run, specification, file, decoy" book /: @beta@ @pages@ :/
printf 'nothing\n' > "$dir/bad2.conf"
QEV_CONF=$dir/bad2.conf sh "$root/bin/qev" logins 2>&1 | grep -q "is 'sql <command>'" && ok "the conf says sql or qevd" || nok "the conf says sql or qevd"

echo
[ "$failed" -eq 0 ] && echo "all passed" || echo "$failed FAILED"
[ "$failed" -eq 0 ]
