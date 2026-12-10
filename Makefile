# qev Makefile (BSD make).
#
#   make check   syntax of bin/qev, qevd and test/test-qev.sh (sh -n), an expression
#                and every named selector translated (qev explain), the
#                manual (mandoc -Tlint)
#   make test    the language, then queries against a PostgreSQL of the test:
#                SCHEMA names the schema of the event store (share/qev/schema.sql),
#                POSTGRES_BIN and POSTGRES_LIB a PostgreSQL that is not installed
#   make manpage docs/qev.html and docs/index.html from man/man1/qev.1 (mandoc,
#                docs/man.css): GitHub Pages serves the site from /docs
#   make package the package pkg/qev-<version>.pkg, the version 0.0.<commits
#                that touch qev>; installed with pkg add -f. It brings
#                etc/qev.conf.sample and, where no etc/qev.conf lies, a copy
#                of it under that name.

SCHEMA?=	${.CURDIR}/share/qev/schema.sql
PKGNAME=	qev
PKGVERSION!=	printf '0.0.%s' "$$(git -C ${.CURDIR} rev-list --count HEAD -- . 2>/dev/null || echo 0)"
PKGDIR?=	${.CURDIR}/pkg
PKGSTAGE?=	${.CURDIR}/pkgstage
PKGPREFIX?=	/usr/local
PKGABI!=	pkg config ABI 2>/dev/null || echo unknown
P=		${PKGSTAGE}${PKGPREFIX}

.MAIN: help
.PHONY: help check test manpage stage package package-clean

help:
	@sed -n '2,15s/^# \{0,1\}//p' ${.CURDIR}/Makefile

check:
	@sh -n ${.CURDIR}/bin/qev
	@sh -n ${.CURDIR}/test/test-qev.sh
	@sh -n ${.CURDIR}/libexec/qev/qevd
	@bash -n ${.CURDIR}/completion/qev.bash
	@test "$$(QEV_CONF=/dev/null sh ${.CURDIR}/bin/qev complete show laziest-)" = laziest-host
	@QEV_CONF=/dev/null sh ${.CURDIR}/bin/qev explain select /: host /: @x@ :/ :/ > /dev/null
	@QEV_CONF=/dev/null sh ${.CURDIR}/bin/qev explain start-error x y 14:30 > /dev/null
	@QEV_CONF=/dev/null sh ${.CURDIR}/bin/qev explain sequence x y > /dev/null
	@QEV_CONF=/dev/null sh ${.CURDIR}/bin/qev explain tail x > /dev/null
	@QEV_CONF=/dev/null sh ${.CURDIR}/bin/qev explain errors > /dev/null
	@QEV_CONF=/dev/null sh ${.CURDIR}/bin/qev explain context /: errors /: ::/ > /dev/null
.for s in grep by-program errors-of lead-up kernel console notable
	@QEV_CONF=/dev/null sh ${.CURDIR}/bin/qev explain ${s} x > /dev/null
.endfor
.for s in logins login-failures sudo tunnel busiest laziest laziest-host severities errors-by
	@QEV_CONF=/dev/null sh ${.CURDIR}/bin/qev explain ${s} /: :/ > /dev/null
.endfor
	@QEV_CONF=/dev/null sh ${.CURDIR}/bin/qev explain session x y > /dev/null
	@mandoc -Tlint -Wwarning ${.CURDIR}/man/man1/qev.1
	@mandoc -T html -O style=man.css ${.CURDIR}/man/man1/qev.1 | cmp -s - ${.CURDIR}/docs/qev.html || { echo "check: docs/qev.html is not the manual as it is now (make manpage)"; exit 1; }
	@cmp -s ${.CURDIR}/docs/qev.html ${.CURDIR}/docs/index.html || { echo "check: docs/index.html is not docs/qev.html (make manpage)"; exit 1; }
	@echo "check: ok"

manpage:
	@mandoc -T html -O style=man.css ${.CURDIR}/man/man1/qev.1 > ${.CURDIR}/docs/qev.html
	@cp ${.CURDIR}/docs/qev.html ${.CURDIR}/docs/index.html
	@echo "manpage: docs/qev.html docs/index.html"

test:
	@EVENTSTORE_SCHEMA=${SCHEMA} sh ${.CURDIR}/test/test-qev.sh

stage:
	@mkdir -p ${P}/bin ${P}/libexec/qev ${P}/etc ${P}/share/qev/selectors ${P}/share/examples/qev \
	    ${P}/share/doc/qev ${P}/share/man/man1 ${P}/share/bash-completion/completions
	@install -m 0555 ${.CURDIR}/bin/qev ${P}/bin/
	@install -m 0555 ${.CURDIR}/libexec/qev/qevd ${P}/libexec/qev/
	@install -m 0444 ${.CURDIR}/libexec/qev/qev.awk ${P}/libexec/qev/
	@install -m 0444 ${.CURDIR}/share/qev/selectors/* ${P}/share/qev/selectors/
	@install -m 0444 ${.CURDIR}/share/qev/schema.sql ${P}/share/qev/
	@install -m 0444 ${.CURDIR}/share/examples/qev/qevd.conf.sample ${P}/share/examples/qev/
	@install -m 0644 ${.CURDIR}/share/examples/qev/qev.conf.sample ${P}/etc/
	@install -m 0444 ${.CURDIR}/README.md ${.CURDIR}/LICENSE ${P}/share/doc/qev/
	@install -m 0444 ${.CURDIR}/man/man1/qev.1 ${P}/share/man/man1/
	@install -m 0444 ${.CURDIR}/completion/qev.bash ${P}/share/bash-completion/completions/qev

package: package-clean stage
	@mkdir -p ${PKGDIR}
	@printf 'name: "%s"\nversion: "%s"\norigin: "sysutils/%s"\ncomment: "query the event store with an expression of selectors"\n' \
	    '${PKGNAME}' '${PKGVERSION}' '${PKGNAME}' > ${PKGSTAGE}/+MANIFEST
	@printf 'desc: "qev turns an expression of selectors on the command line into one SQL statement for the event store; qevd is one call of qev for a reader, behind sshd. sh and awk. BSD-2-Clause."\n' >> ${PKGSTAGE}/+MANIFEST
	@printf 'maintainer: "dr.johannes.bruegmann@gmail.com"\nwww: "https://github.com/enk-ode/qev"\nprefix: "%s"\narch: "%s"\nlicenselogic: "single"\nlicenses: ["BSD2CLAUSE"]\n' \
	    '${PKGPREFIX}' '${PKGABI}' >> ${PKGSTAGE}/+MANIFEST
	@(cd ${P} && find . \( -type f -o -type l \) | sed 's|^\./||' | sort) > ${PKGSTAGE}/plist
	@printf 'test -e %s/etc/qev.conf || install -m 0644 %s/etc/qev.conf.sample %s/etc/qev.conf\n' '${PKGPREFIX}' '${PKGPREFIX}' '${PKGPREFIX}' > ${PKGSTAGE}/+POST_INSTALL
	@pkg create -r ${PKGSTAGE} -m ${PKGSTAGE} -p ${PKGSTAGE}/plist -o ${PKGDIR}
	@echo "package: ${PKGDIR}/${PKGNAME}-${PKGVERSION}.pkg ($$(wc -l < ${PKGSTAGE}/plist | tr -d ' ') files)"

package-clean:
	@test ! -d ${PKGSTAGE} || chmod -R u+w ${PKGSTAGE}; rm -rf ${PKGSTAGE}
