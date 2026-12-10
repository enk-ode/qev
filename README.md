# qev

Query the event store. An expression of selectors on the command line
becomes one SQL statement; the database answers it. The user gives
names and data, the knowledge of tables and joins is in the tool.

    qev start-error caledonia idea 14:30
    qev select /: and /: host /: @caledonia@ :/ app /: @idea@ :/ :/ :/
    qev near /: @30s@ select /: message /: @%socket%@ :/ :/ :/

## The language

An expression is made of words of the command line.

- A **term** is a head, `/:`, its arguments, `:/`.
- A **constant** is written `@value@`. Nothing else is a constant; a
  constant with a blank or a `*` needs the shell's quotes around it
  (`"@A started@"`).
- Every other word is a head.
- `::/` closes two terms, `:::/` three, and so on; there is no such
  word for `/:`, a head stands between any two of them.

Three sorts of terms, told by their place:

- A **condition** holds for one line. A field takes exactly one
  criterion: `host /: @caledonia@ :/`. A criterion is a constant (with
  `%` a pattern) or `and`, `or`, `not` of criteria:
  `host /: or /: @caledonia@ @raetia@ :/ :/`. Conditions are joined by
  `and`, `or`, `not` as well.
  `x-session /: @guest@ @app@ :/` holds for both sides of an x session:
  `session-<app>` in the guest, `session-<app>@<guest>` and its `.wm`
  on the host.
- A **set** is what `select /: <condition> :/` makes of a condition.
  `union`, `intersect`, `difference` join sets. A relation takes a set
  and gives the lines that stand in that relation to it, looked for in
  the whole event store: `near`, `after`, `before`, `across`.
- A **report** stands outermost: `count /: @host@ @program@ <set> :/`
  counts the lines, `last /: @host@ @program@ <set> :/` gives the time
  of the last line, the longest silent first. Around a set or a report:
  `order-by /: desc /: @lines@ :/ @host@ <report> :/` orders by columns
  of the answer, `first /: @10@ <report> :/` keeps the first lines.

- The report `book /: @guest@ @chapter@ :/` reads the book of a guest
  (the tables `guest_*`, what the host measured about it, and `spy_*`,
  what its spy said): `qev book dalmatia` names the chapters with their
  lines, `qev book dalmatia run` gives one. It is asked of the database
  book (`QEV_CONF` names its conf).

`qev list` names every head with its arguments.

## Searching on from a result

An expression is a value. To search on, put it into a larger one:

    qev select /: message /: "@%permission denied%@" :/ :/
    qev near /: @30s@ select /: message /: "@%permission denied%@" :/ :/ :/
    qev across /: @5s@ near /: @30s@ select /: message /: "@%permission denied%@" :/ :/ :/ :/

A sequence, "A was started and later B ran", on every machine:

    qev intersect /: select /: message /: "@%B ran%@" :/ :/ after /: @10m@ select /: message /: "@%A started%@" :/ :/ :/ :/

## Named selectors

A file gives an expression a name: a line of description, a line of
parameters (`name` or `name=default`), the expression. A word that is a
parameter stands for the argument given; an argument is a constant or a
term.

There are two directories, and a name stands in one of them:
`share/qev/selectors` (the package) and `~/.qev/selector` (the user).

    $ qev show sequence
    # on every machine: lines matching <second> that follow a line matching <first> within a duration
    first second within=10m
    intersect /: select /: message /: second :/ :/ after /: within select /: message /: first :/ :/ :/ :/

A named selector is a head like any other: it stands wherever its
expression may stand, takes named selectors as arguments and is used in
the files of other named selectors.

    qev intersect /: tail /: @alpha@ @3h@ :/ select /: worse /: @error@ :::/
    qev context /: sequence /: "@%A started%@" "@%B ran%@" ::/

The package brings selectors for what is asked every day (`qev list`):
`tail`, `grep`, `by-program`, `session`, `kernel`, `console`, `errors`,
`errors-of`, `lead-up`, `context`, `start-error`, `sequence`, `logins`,
`login-failures`, `sudo`, `notable`, `tunnel`, and the reports `busiest`, `laziest`,
`laziest-host`, `severities`, `errors-by`. `start-error` is itself written with `context`. Called alone, the data
of a selector are plain words: `qev sequence "%A started%" "%B ran%"`.

## Commands

- `qev`, `qev list`: what there is to ask.
- `qev show <name>`: the file of a named selector.
- `qev explain <expression>`: the SQL statement, not sent.
- `qev <expression>`: the answer of the database.
- `qev complete <word>...`: what may stand in place of the last word,
  from `qev list` of this machine; nothing is asked of the event store.
  `completion/qev.bash` asks this at every Tab (the package installs it
  for bash-completion).

## The database

`share/qev/schema.sql` is the event store itself: tables, views and the
functions that admit a machine. It is here because qev knows its tables
and columns; the two are one version. It changes nothing on a second
run.

The first line of `etc/qev.conf` (or of the file `QEV_CONF` names) says
where the answer comes from; `share/examples/qev/qev.conf.sample`.

- `sql <command>`: the command gets one SQL statement as its `"$1"` and
  prints the answer (`psql -c "$1"`: psql hands the statement to the
  server as it is). This is qev in the event store itself.
- `qevd <command>`: the command reaches qevd of the event store, the
  reader's ssh. The whole call is asked there, `list`, `show` and
  `explain` as well, with the named selectors of that machine.

## qevd

`libexec/qev/qevd <reader>` is one call of qev for a reader: sshd of the
event store starts it as the forced command of the reader's key, it
reads the argument vector of the call on stdin, one word a line, and
runs qev with it. No reader sends SQL; a word is an argument of qev and
a constant reaches the statement as a literal. qev asks the database as
the role `reader`, which may SELECT what qev names and nothing else
(`share/qev/schema.sql`). `etc/qevd.conf` holds the limits of a call
(`share/examples/qev/qevd.conf.sample`); every call is written to the
log with the name of the reader.

## Installing

    make package
    pkg add -f pkg/qev-<version>.pkg

The package puts qev under /usr/local and, where none lies,
`/usr/local/etc/qev.conf` as a copy of `qev.conf.sample`: the reader's
ssh to qevd of the event store, with the key `~/.ssh/id_qev` of whoever
calls qev. From a checkout qev runs as `sh bin/qev`, with `etc/qev.conf`
beside it.

## State

First version (30.11.2026): lines of syslog (`event.log`). Not built:
the runs and findings of sysdiag as sets, absence ("no line of ... in
..."), the form of a message, durations between two lines, following
lines as they arrive.

`make check`, `make test` (a PostgreSQL of the test and the schema of
the event store). The manual is `man/man1/qev.1` (`man -l` reads it);
`make manpage` renders it to `docs/index.html`, the page GitHub Pages
serves from /docs.
