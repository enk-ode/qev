-- Event store (Konzepte/ereignisspeicher-kontrollzentren.md).
--
-- One table per kind of event, each partitioned by the delivering machine
-- (host) and below that by the month of arrival. A machine delivers over
-- ssh: its key starts the receiver for its name (eventstore-keys,
-- eventstore-receive), and the receiver writes through the role of that
-- machine, which may do nothing but INSERT into the partitions of its host.
-- The partition fills in the host, the database the number and the time of
-- arrival, so a producer can name neither. Every event carries the uuid its
-- producer gave it; an event delivered twice (a producer sends a batch
-- again when its confirmation did not arrive) is taken once: the uuid is
-- unique within a month of a host. Nobody updates or deletes: retention is
-- DROP TABLE of a month, done by the keeper.
--
-- Reading goes the same way in: the key of an admitted reader starts qevd
-- (eventstore-keys), which hands the words it is sent to qev, and qev asks
-- as the role reader. That role may SELECT what qev names and nothing else;
-- no reader sends SQL.
--
-- Applied by the superuser of the instance, on every start; a second run
-- changes nothing. Schema event holds the data, schema keeper the upkeep.

\set ON_ERROR_STOP on

CREATE SCHEMA IF NOT EXISTS event;
CREATE SCHEMA IF NOT EXISTS keeper;
REVOKE ALL ON SCHEMA event, keeper FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
DO $$ BEGIN
	EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
END $$;

-- The group every producer role is a member of: the right to connect and to
-- name the tables, nothing else. The role receiver is the one sshd asks for
-- the keys of the machines; the user of that name may also come in as any
-- producer (pg_ident), which is how the receiver writes.
DO $$ BEGIN
	IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'producer') THEN
		CREATE ROLE producer NOLOGIN;
	END IF;
	IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'receiver') THEN
		CREATE ROLE receiver LOGIN;
	END IF;
	EXECUTE format('GRANT CONNECT ON DATABASE %I TO producer, receiver', current_database());
	EXECUTE format('GRANT TEMPORARY ON DATABASE %I TO producer', current_database());
END $$;
GRANT USAGE ON SCHEMA event TO producer, receiver;

CREATE TABLE IF NOT EXISTS event.host (
	id          smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
	name        text NOT NULL UNIQUE CHECK (name ~ '^[a-z][a-z0-9]{0,30}$'),
	description text NOT NULL DEFAULT '',
	network     inet NOT NULL UNIQUE,
	public_key  text NOT NULL UNIQUE CHECK (public_key ~ '^ssh-ed25519 [A-Za-z0-9+/]+=*$'),
	created_at  timestamptz NOT NULL DEFAULT now(),
	retired_at  timestamptz
);
COMMENT ON TABLE event.host IS 'the delivering machines; a machine without a row here has no partition and no role, and cannot write. Its name is the name of its role and of its partitions: event.log_<name>';
COMMENT ON COLUMN event.host.network IS 'the address the machine delivers from';
COMMENT ON COLUMN event.host.public_key IS 'the public ssh host key of the machine: what it proves itself with when it delivers';
GRANT SELECT ON event.host TO receiver;

-- A line of syslog. facility and severity are the numbers of RFC 5424, and
-- so is the program of a line that names none: - (its NILVALUE). The column
-- says so as its default, the receiver gives an empty value the default of
-- its column, and an empty program is refused.
CREATE TABLE IF NOT EXISTS event.log (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	facility smallint NOT NULL CHECK (facility BETWEEN 0 AND 23),
	severity smallint NOT NULL CHECK (severity BETWEEN 0 AND 7),
	program  text NOT NULL DEFAULT '-' CONSTRAINT log_program_named CHECK (program <> ''),
	message  text NOT NULL,
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.log IS 'producer columns: uuid occurred_at facility severity program message';
-- An event store from before the default: the column gets it, in every
-- partition, and the lines that named no program name - from now on.
ALTER TABLE event.log ALTER COLUMN program SET DEFAULT '-';
DO $$ BEGIN
	IF NOT EXISTS (SELECT FROM pg_constraint WHERE conrelid = 'event.log'::regclass AND conname = 'log_program_named') THEN
		UPDATE event.log SET program = DEFAULT WHERE program = '';
		ALTER TABLE event.log ADD CONSTRAINT log_program_named CHECK (program <> '');
	END IF;
END $$;

-- A run of a sysdiag module: what it judged. summary is the module's own,
-- or code and message of the error that kept it from judging.
CREATE TABLE IF NOT EXISTS event.sysdiag (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	module   text NOT NULL CHECK (module ~ '^[a-z0-9][a-z0-9-]*$'),
	kind     text NOT NULL CHECK (kind IN ('source', 'analysis')),
	status   text NOT NULL CHECK (status IN ('ok', 'warn', 'crit', 'error')),
	duration integer NOT NULL CHECK (duration >= 0),
	summary  text NOT NULL,
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.sysdiag IS 'producer columns: uuid occurred_at module kind status duration summary';

-- A finding of a run; host, module and occurred_at name the run.
CREATE TABLE IF NOT EXISTS event.sysdiag_finding (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	module   text NOT NULL CHECK (module ~ '^[a-z0-9][a-z0-9-]*$'),
	level    text NOT NULL CHECK (level IN ('warn', 'crit')),
	key      text NOT NULL,
	text     text NOT NULL,
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.sysdiag_finding IS 'producer columns: uuid occurred_at module level key text';

-- The book of a guest: what was measured, as events. What a guest should
-- be stands in the database of vm-bake; here stands what was found, and
-- the state of that expectation at every start. Two producers:
--
-- The spy of a guest delivers the tables spy_*, as the guest itself (host
-- is the guest). A measurement is one instant: every line of it carries
-- the same occurred_at. What the spy says is a statement of the guest.
--
-- The host delivers the tables guest_*, about a guest it names (guest),
-- within a run of that guest (run: one start to its stop). What the host
-- measures from outside is evidence.

-- One line per measurement of the spy: its period, why it was taken, the
-- load, the number of processes that have a program file, and memory and
-- swap in bytes (memory_free: what the system hands out without swapping).
CREATE TABLE IF NOT EXISTS event.spy_sample (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	period   integer NOT NULL CHECK (period > 0),
	reason   text NOT NULL CHECK (reason IN ('start', 'period', 'once')),
	load_one     real NOT NULL,
	load_five    real NOT NULL,
	load_fifteen real NOT NULL,
	process_count integer NOT NULL CHECK (process_count >= 0),
	memory_used bigint NOT NULL CHECK (memory_used >= 0),
	memory_free bigint NOT NULL CHECK (memory_free >= 0),
	swap_used   bigint NOT NULL CHECK (swap_used >= 0),
	swap_free   bigint NOT NULL CHECK (swap_free >= 0),
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.spy_sample IS 'producer columns: uuid occurred_at period reason load_one load_five load_fifteen process_count memory_used memory_free swap_used swap_free';

-- The network interfaces at every measurement: bytes and packets in and
-- out as the system counts them since its start. A counter that falls
-- says the system started anew.
CREATE TABLE IF NOT EXISTS event.spy_interface (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	name        text NOT NULL,
	bytes_in    bigint NOT NULL CHECK (bytes_in >= 0),
	packets_in  bigint NOT NULL CHECK (packets_in >= 0),
	bytes_out   bigint NOT NULL CHECK (bytes_out >= 0),
	packets_out bigint NOT NULL CHECK (packets_out >= 0),
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.spy_interface IS 'producer columns: uuid occurred_at name bytes_in packets_in bytes_out packets_out';

-- A process the spy saw for the first time (every process, in a
-- measurement of the reasons start and once). sha256 is that of the
-- program file, - when it could not be read.
CREATE TABLE IF NOT EXISTS event.spy_process (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	pid        integer NOT NULL CHECK (pid >= 0),
	parent     integer NOT NULL CHECK (parent >= 0),
	user_name  text NOT NULL,
	started_at timestamptz NOT NULL,
	program    text NOT NULL,
	sha256     text NOT NULL CHECK (sha256 ~ '^([0-9a-f]{64}|-)$'),
	arguments  text NOT NULL,
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.spy_process IS 'producer columns: uuid occurred_at pid parent user_name started_at program sha256 arguments';

-- A process at or above the floor of the spy: percent of one cpu, memory
-- in kilobytes.
CREATE TABLE IF NOT EXISTS event.spy_usage (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	pid      integer NOT NULL CHECK (pid >= 0),
	cpu      real NOT NULL CHECK (cpu >= 0),
	memory   bigint NOT NULL CHECK (memory >= 0),
	program  text NOT NULL,
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.spy_usage IS 'producer columns: uuid occurred_at pid cpu memory program';

-- A connection or a listening socket seen for the first time.
CREATE TABLE IF NOT EXISTS event.spy_connection (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	pid            integer NOT NULL CHECK (pid >= 0),
	user_name      text NOT NULL,
	command        text NOT NULL,
	protocol       text NOT NULL,
	local_address  text NOT NULL,
	remote_address text NOT NULL,
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.spy_connection IS 'producer columns: uuid occurred_at pid user_name command protocol local_address remote_address';

-- A login seen for the first time.
CREATE TABLE IF NOT EXISTS event.spy_login (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	user_name text NOT NULL,
	terminal  text NOT NULL,
	origin    text NOT NULL,
	since     text NOT NULL,
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.spy_login IS 'producer columns: uuid occurred_at user_name terminal origin since';

-- The mounts, all of them whenever they changed.
CREATE TABLE IF NOT EXISTS event.spy_mount (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	device  text NOT NULL,
	path    text NOT NULL,
	type    text NOT NULL,
	options text NOT NULL,
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.spy_mount IS 'producer columns: uuid occurred_at device path type options';

-- The kernel modules, all of them whenever they changed.
CREATE TABLE IF NOT EXISTS event.spy_module (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	name text NOT NULL,
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.spy_module IS 'producer columns: uuid occurred_at name';

-- A file of the system disk made or changed since the pass before.
CREATE TABLE IF NOT EXISTS event.spy_file (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	change text NOT NULL CHECK (change IN ('changed')),
	path   text NOT NULL,
	size   bigint NOT NULL CHECK (size >= 0),
	mode   text NOT NULL CHECK (mode ~ '^[0-7]{1,4}$'),
	owner  text NOT NULL,
	sha256 text NOT NULL CHECK (sha256 ~ '^([0-9a-f]{64}|-)$'),
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.spy_file IS 'producer columns: uuid occurred_at change path size mode owner sha256';

-- A run of a guest, as the host saw it begin and end: the image it was
-- cloned from and the digest of the expectation (guest show) it was
-- started under. phase crash: the start after found the run without its
-- stop. chain is the sha256 over this line and the chain of the line
-- before of the same guest: a line taken out or changed breaks it.
CREATE TABLE IF NOT EXISTS event.guest_run (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	guest  text NOT NULL CHECK (guest ~ '^[a-z][a-z0-9-]*$'),
	run    uuid NOT NULL,
	phase  text NOT NULL CHECK (phase IN ('start', 'stop', 'crash')),
	image  text NOT NULL,
	image_sha256         text NOT NULL CHECK (image_sha256 ~ '^([0-9a-f]{64}|-)$'),
	specification_sha256 text NOT NULL CHECK (specification_sha256 ~ '^[0-9a-f]{64}$'),
	chain  text NOT NULL CHECK (chain ~ '^[0-9a-f]{64}$'),
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.guest_run IS 'producer columns: uuid occurred_at guest run phase image image_sha256 specification_sha256 chain';

-- The expectation a run was started under: the lines of guest show, in
-- their order.
CREATE TABLE IF NOT EXISTS event.guest_specification (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	guest       text NOT NULL CHECK (guest ~ '^[a-z][a-z0-9-]*$'),
	run         uuid NOT NULL,
	line_number integer NOT NULL CHECK (line_number > 0),
	line        text NOT NULL,
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.guest_specification IS 'producer columns: uuid occurred_at guest run line_number line';

-- A file of the view of a guest, from a snapshot the host took: at the
-- first start every file (change present), from then on what differs from
-- the list before -- at a start against the stop before it (anything
-- there was done to the view while the guest was off), at a stop against
-- its start.
CREATE TABLE IF NOT EXISTS event.guest_file (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	guest  text NOT NULL CHECK (guest ~ '^[a-z][a-z0-9-]*$'),
	run    uuid NOT NULL,
	phase  text NOT NULL CHECK (phase IN ('start', 'stop', 'crash')),
	change text NOT NULL CHECK (change IN ('present', 'new', 'changed', 'removed')),
	path   text NOT NULL,
	type   text NOT NULL,
	size   bigint NOT NULL CHECK (size >= 0),
	mode   text NOT NULL CHECK (mode ~ '^[0-7]{1,4}$'),
	sha256 text NOT NULL CHECK (sha256 ~ '^([0-9a-f]{64}|-)$'),
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.guest_file IS 'producer columns: uuid occurred_at guest run phase change path type size mode sha256';

-- A decoy of a guest, looked at by the host: a file in the view nothing
-- rightful ever touches. finding intact says it was looked at and found
-- as laid; read, changed and removed are the alarm.
CREATE TABLE IF NOT EXISTS event.guest_decoy (
	host        smallint NOT NULL REFERENCES event.host (id),
	id       bigint GENERATED ALWAYS AS IDENTITY,
	received_at timestamptz NOT NULL DEFAULT now(),
	uuid        uuid NOT NULL,
	occurred_at timestamptz NOT NULL,
	guest   text NOT NULL CHECK (guest ~ '^[a-z][a-z0-9-]*$'),
	run     uuid NOT NULL,
	path    text NOT NULL,
	finding text NOT NULL CHECK (finding IN ('laid', 'intact', 'read', 'changed', 'removed')),
	PRIMARY KEY (host, received_at, id)
) PARTITION BY LIST (host);
COMMENT ON TABLE event.guest_decoy IS 'producer columns: uuid occurred_at guest run path finding';

CREATE OR REPLACE VIEW event.severity (severity, name) AS VALUES
	(0::smallint, 'emergency'), (1::smallint, 'alert'), (2::smallint, 'critical'), (3::smallint, 'error'),
	(4::smallint, 'warning'), (5::smallint, 'notice'), (6::smallint, 'info'), (7::smallint, 'debug');

-- The facility by name: the numbers of RFC 5424 with the names of FreeBSD's
-- syslog.h (12 ntp, 13 security, 14 console; 15 is the clock daemon of the
-- RFC, FreeBSD leaves it unused).
CREATE OR REPLACE VIEW event.facility (facility, name) AS VALUES
	(0::smallint, 'kern'), (1::smallint, 'user'), (2::smallint, 'mail'), (3::smallint, 'daemon'),
	(4::smallint, 'auth'), (5::smallint, 'syslog'), (6::smallint, 'lpr'), (7::smallint, 'news'),
	(8::smallint, 'uucp'), (9::smallint, 'cron'), (10::smallint, 'authpriv'), (11::smallint, 'ftp'),
	(12::smallint, 'ntp'), (13::smallint, 'security'), (14::smallint, 'console'), (15::smallint, 'clock'),
	(16::smallint, 'local0'), (17::smallint, 'local1'), (18::smallint, 'local2'), (19::smallint, 'local3'),
	(20::smallint, 'local4'), (21::smallint, 'local5'), (22::smallint, 'local6'), (23::smallint, 'local7');

-- The views for reading: what is asked again and again.
--
-- event.delivery: who delivers. One row for every machine and event table,
-- also for a machine that delivered nothing: its lines of the last hour and
-- of the last day, and when the last one came in (looked for in the last
-- day; a machine silent for longer has no time here).
CREATE OR REPLACE VIEW event.delivery (host_name, event_table, lines_last_hour, lines_last_day, last_received_at) AS
	SELECT h.name, e.event_table,
		count(t.received_at) FILTER (WHERE t.received_at > now() - interval '1 hour'),
		count(t.received_at),
		max(t.received_at)
	FROM event.host h
	CROSS JOIN (VALUES ('log'), ('sysdiag'), ('sysdiag_finding')) AS e (event_table)
	LEFT JOIN (
		SELECT host, 'log' AS event_table, received_at FROM event.log WHERE received_at > now() - interval '1 day'
		UNION ALL
		SELECT host, 'sysdiag', received_at FROM event.sysdiag WHERE received_at > now() - interval '1 day'
		UNION ALL
		SELECT host, 'sysdiag_finding', received_at FROM event.sysdiag_finding WHERE received_at > now() - interval '1 day'
	) t ON t.host = h.id AND t.event_table = e.event_table
	WHERE h.retired_at IS NULL
	GROUP BY h.name, e.event_table
	ORDER BY h.name, e.event_table;

-- event.log_line: a line of syslog as one reads it, the machine and the
-- severity by name.
CREATE OR REPLACE VIEW event.log_line (received_at, occurred_at, host_name, facility, severity_name, program, message) AS
	SELECT l.received_at, l.occurred_at, h.name, l.facility, s.name, l.program, l.message
	FROM event.log l JOIN event.host h ON h.id = l.host JOIN event.severity s ON s.severity = l.severity;

-- The event tables: every table of schema event that is partitioned.
CREATE OR REPLACE VIEW keeper.event_table (name) AS
	SELECT c.relname::text
	FROM pg_partitioned_table p JOIN pg_class c ON c.oid = p.partrelid
	WHERE c.relnamespace = 'event'::regnamespace AND NOT c.relispartition;

-- The columns a producer fills: the table's own, without those the
-- database or the partition fills.
CREATE OR REPLACE FUNCTION keeper.producer_columns(event_table text) RETURNS text
LANGUAGE sql STABLE AS $$
	SELECT string_agg(quote_ident(attname), ', ' ORDER BY attnum)
	FROM pg_attribute
	WHERE attrelid = format('event.%I', event_table)::regclass AND attnum > 0 AND NOT attisdropped
	  AND attname NOT IN ('host', 'id', 'received_at')
$$;

-- The months of one host in one event table: this month and <months_ahead> more,
-- and the partition that catches what no month takes; each with the index
-- that keeps a uuid unique in it.
CREATE OR REPLACE FUNCTION keeper.month_ensure(event_table text, host_name text, months_ahead int) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
	partition text := format('%s_%s', event_table, host_name);
	month date;
BEGIN
	EXECUTE format('CREATE TABLE IF NOT EXISTS event.%I PARTITION OF event.%I DEFAULT', partition || '_rest', partition);
	EXECUTE format('CREATE UNIQUE INDEX IF NOT EXISTS %I ON event.%I (uuid)', partition || '_rest_uuid', partition || '_rest');
	FOR i IN 0 .. months_ahead LOOP
		month := (date_trunc('month', now()) + make_interval(months => i))::date;
		EXECUTE format('CREATE TABLE IF NOT EXISTS event.%I PARTITION OF event.%I FOR VALUES FROM (%L) TO (%L)',
			partition || to_char(month, '_YYYY_MM'), partition, month, (month + interval '1 month')::date);
		EXECUTE format('CREATE UNIQUE INDEX IF NOT EXISTS %I ON event.%I (uuid)',
			partition || to_char(month, '_YYYY_MM') || '_uuid', partition || to_char(month, '_YYYY_MM'));
	END LOOP;
END $$;

-- The partition of one host in one event table, its months, and the
-- producer's right to insert its own columns there.
CREATE OR REPLACE FUNCTION keeper.host_partition_ensure(event_table text, host_id smallint, host_name text, months_ahead int) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
	partition text := format('%s_%s', event_table, host_name);
BEGIN
	EXECUTE format('CREATE TABLE IF NOT EXISTS event.%I PARTITION OF event.%I FOR VALUES IN (%s) PARTITION BY RANGE (received_at)', partition, event_table, host_id);
	EXECUTE format('ALTER TABLE event.%I ALTER COLUMN host SET DEFAULT %s', partition, host_id);
	PERFORM keeper.month_ensure(event_table, host_name, months_ahead);
	EXECUTE format('GRANT INSERT (%s) ON event.%I TO %I', keeper.producer_columns(event_table), partition, host_name);
END $$;

-- The lines sshd takes as authorized_keys of the receiving user: each key
-- from its own address only, without a terminal or a forwarding, and bound
-- to the receiver for the name of its machine.
CREATE OR REPLACE FUNCTION event.authorized_key(receive_command text) RETURNS SETOF text
LANGUAGE sql STABLE AS $$
	SELECT format('restrict,from="%s",command="%s %s" %s', host(network), receive_command, name, public_key)
	FROM event.host WHERE retired_at IS NULL ORDER BY name
$$;
REVOKE ALL ON FUNCTION event.authorized_key(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION event.authorized_key(text) TO receiver;

-- Admit a machine: its row with its key, its role (without a password: only
-- the receiver comes in as that role) and its partitions in every event
-- table. From then on its key is accepted.
-- A second call with the same name changes description, address and key.
DROP FUNCTION IF EXISTS keeper.host_admit(text, inet, text);
CREATE OR REPLACE FUNCTION keeper.host_admit(host_name text, host_network inet, host_public_key text, host_description text DEFAULT '') RETURNS smallint
LANGUAGE plpgsql AS $$
DECLARE
	host_id smallint;
	event_table text;
BEGIN
	IF EXISTS (SELECT FROM pg_roles r WHERE r.rolname = host_name
			AND NOT EXISTS (SELECT FROM pg_auth_members m WHERE m.member = r.oid AND m.roleid = 'producer'::regrole)) THEN
		RAISE EXCEPTION 'the name % is taken by a role that is no producer', host_name;
	END IF;
	INSERT INTO event.host (name, network, public_key, description) VALUES (host_name, host_network, host_public_key, host_description)
	ON CONFLICT (name) DO UPDATE SET network = excluded.network, public_key = excluded.public_key, description = excluded.description, retired_at = NULL
	RETURNING id INTO host_id;
	IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = host_name) THEN
		EXECUTE format('CREATE ROLE %I LOGIN IN ROLE producer', host_name);
	END IF;
	EXECUTE format('ALTER ROLE %I LOGIN', host_name);
	FOR event_table IN SELECT name FROM keeper.event_table LOOP
		PERFORM keeper.host_partition_ensure(event_table, host_id, host_name, 3);
	END LOOP;
	RETURN host_id;
END $$;

-- The readers: who may ask the event store, each with the key and the
-- address it asks from. A reader has no role of its own: all of them ask as
-- the role reader, through qevd; the name says in the log of the event
-- store who asked.
CREATE TABLE IF NOT EXISTS event.reader (
	id          smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
	name        text NOT NULL UNIQUE CHECK (name ~ '^[a-z][a-z0-9]{0,30}$'),
	description text NOT NULL DEFAULT '',
	network     inet NOT NULL,
	public_key  text NOT NULL UNIQUE CHECK (public_key ~ '^ssh-ed25519 [A-Za-z0-9+/]+=*$'),
	created_at  timestamptz NOT NULL DEFAULT now(),
	retired_at  timestamptz
);
COMMENT ON TABLE event.reader IS 'who may read: a key of ssh and the address it comes from; a reader without a row here is not let in';

-- The role every reader asks as: it reads the lines of syslog, the names of
-- the machines and of the severities -- what qev names -- and can change
-- nothing; a statement of it ends after a minute.
DO $$ BEGIN
	IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'reader') THEN
		CREATE ROLE reader LOGIN;
	END IF;
	EXECUTE format('GRANT CONNECT ON DATABASE %I TO reader', current_database());
END $$;
ALTER ROLE reader SET default_transaction_read_only = on;
ALTER ROLE reader SET statement_timeout = '60s';
ALTER ROLE reader SET standard_conforming_strings = on;
GRANT USAGE ON SCHEMA event TO reader;
GRANT SELECT ON event.log, event.severity, event.facility TO reader;
GRANT SELECT ON event.spy_sample, event.spy_interface, event.spy_process, event.spy_usage, event.spy_connection, event.spy_login, event.spy_mount, event.spy_module, event.spy_file TO reader;
GRANT SELECT ON event.guest_run, event.guest_specification, event.guest_file, event.guest_decoy TO reader;
GRANT SELECT (id, name) ON event.host TO reader;

-- The lines sshd takes as authorized_keys of the reading user: each key
-- from its own address only, without a terminal or a forwarding, and bound
-- to qevd for the name of its reader.
CREATE OR REPLACE FUNCTION event.reader_authorized_key(read_command text) RETURNS SETOF text
LANGUAGE sql STABLE AS $$
	SELECT format('restrict,from="%s",command="%s %s" %s', host(network), read_command, name, public_key)
	FROM event.reader WHERE retired_at IS NULL ORDER BY name
$$;
REVOKE ALL ON FUNCTION event.reader_authorized_key(text) FROM PUBLIC;
GRANT SELECT ON event.reader TO receiver;
GRANT EXECUTE ON FUNCTION event.reader_authorized_key(text) TO receiver;

-- Admit a reader: from then on its key is accepted, from its address. A
-- second call with the same name changes description, address and key.
CREATE OR REPLACE FUNCTION keeper.reader_admit(reader_name text, reader_network inet, reader_public_key text, reader_description text DEFAULT '') RETURNS smallint
LANGUAGE sql AS $$
	INSERT INTO event.reader (name, network, public_key, description) VALUES (reader_name, reader_network, reader_public_key, reader_description)
	ON CONFLICT (name) DO UPDATE SET network = excluded.network, public_key = excluded.public_key, description = excluded.description, retired_at = NULL
	RETURNING id
$$;

-- Retire a reader: its key is no longer accepted.
CREATE OR REPLACE FUNCTION keeper.reader_retire(reader_name text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
	UPDATE event.reader SET retired_at = now() WHERE name = reader_name AND retired_at IS NULL;
	IF NOT FOUND THEN RAISE EXCEPTION 'reader % is not admitted', reader_name; END IF;
END $$;

-- Retire a machine: its key is no longer accepted; what it delivered stays
-- until its months expire.
CREATE OR REPLACE FUNCTION keeper.host_retire(host_name text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
	UPDATE event.host SET retired_at = now() WHERE name = host_name AND retired_at IS NULL;
	IF NOT FOUND THEN RAISE EXCEPTION 'host % is not admitted', host_name; END IF;
	EXECUTE format('ALTER ROLE %I NOLOGIN', host_name);
END $$;

-- The upkeep, run by the keeper every hour: the months ahead (<months_ahead>) for every
-- host and event table (a table added later gets its partitions here), and
-- the months older than <months_kept> dropped; <months_kept> NULL drops
-- nothing (the database book). Returns the tables it dropped.
CREATE OR REPLACE FUNCTION keeper.upkeep(months_ahead int DEFAULT 3, months_kept int DEFAULT 12) RETURNS SETOF text
LANGUAGE plpgsql AS $$
DECLARE
	event_table text;
	host record;
	expired record;
	edge text := to_char(date_trunc('month', now()) - make_interval(months => months_kept), 'YYYY_MM');
BEGIN
	FOR event_table IN SELECT name FROM keeper.event_table LOOP
		FOR host IN SELECT id, name FROM event.host LOOP
			PERFORM keeper.host_partition_ensure(event_table, host.id, host.name, months_ahead);
		END LOOP;
	END LOOP;
	FOR expired IN
		SELECT c.relname::text AS name
		FROM pg_class c
		WHERE c.relnamespace = 'event'::regnamespace AND c.relispartition AND c.relkind = 'r'
		  AND c.relname ~ '_[a-z][a-z0-9]*_[0-9]{4}_[0-9]{2}$' AND right(c.relname, 7) < edge
	LOOP
		EXECUTE format('DROP TABLE event.%I', expired.name);
		RETURN NEXT expired.name;
	END LOOP;
END $$;

