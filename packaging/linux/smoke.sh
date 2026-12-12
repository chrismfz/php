#!/usr/bin/env bash
#
# smoke.sh — install the built packages on a CLEAN distro container and prove
# every minor runs there (the Makefile's `make test` starts one per distro).
# /pkgs holds dist/ (rpm/ and deb/). Exit non-zero on the first failure.
#
# On EL it also plays cPanel: a stub /usr/local/cpanel/cpanel + scl-utils before
# the install, so each ngm-phpNN registers itself as a vendor SCL, then checks
# `scl` sees and runs it, and that removing a minor unregisters it.

set -Eeuo pipefail

fail() { printf '\033[1;31mFAIL:\033[0m [%s] %s\n' "$DISTRO" "$*" >&2; exit 1; }
ok()   { printf '  \033[1;32m✓\033[0m %s\n' "$*"; }
. /etc/os-release
DISTRO="${ID}${VERSION_ID%%.*}"

# meta_complete <required names…>: true when every minor the metapackage requires
# is in dist/, i.e. a full build, where `ngm-php` itself MUST install
meta_complete() {
  local name
  for name in "$@"; do
    compgen -G "/pkgs/rpm/${name}-[0-9]*.rpm" >/dev/null || compgen -G "/pkgs/deb/${name}_*.deb" >/dev/null || return 1
  done
}

shopt -s nullglob
CPANEL=0
if command -v dnf >/dev/null 2>&1; then
  # EL9 keeps aspell (pspell) in CRB; EL10 has it in AppStream
  if [ "${VERSION_ID%%.*}" = 9 ]; then
    dnf -q install -y dnf-plugins-core >/dev/null 2>&1 && dnf config-manager --set-enabled crb
  fi
  dnf -q install -y scl-utils >/dev/null 2>&1 || fail "scl-utils"
  mkdir -p /usr/local/cpanel && printf '#!/bin/sh\nexit 0\n' > /usr/local/cpanel/cpanel && chmod +x /usr/local/cpanel/cpanel
  # and mod_lsapi: its handler map, with a line of cPanel's own that must survive
  mkdir -p /etc/container && printf 'application/x-httpd-ea-php74___lsphp /opt/cpanel/ea-php74/root/usr/bin/lsphp\n' > /etc/container/php.handler
  CPANEL=1
  pkgs=(/pkgs/rpm/ngm-php-common-*.rpm /pkgs/rpm/ngm-php[0-9]*.rpm)
  meta=(/pkgs/rpm/ngm-php-[0-9]*.noarch.rpm)
  mapfile -t wants < <([ "${#meta[@]}" -gt 0 ] && rpm -qp --requires "${meta[@]}" 2>/dev/null | grep -o '^ngm-php[0-9]*')
  pkg_install() { dnf -q install -y "$@" >/tmp/install.log 2>&1; }
else
  export DEBIAN_FRONTEND=noninteractive
  apt-get -qq update >/dev/null
  pkgs=(/pkgs/deb/ngm-php-common_*.deb /pkgs/deb/ngm-php[0-9]*_*.deb)
  meta=(/pkgs/deb/ngm-php_*_all.deb)
  mapfile -t wants < <([ "${#meta[@]}" -gt 0 ] && dpkg-deb -f "${meta[@]}" Depends | tr ',' '\n' | grep -o 'ngm-php[0-9]*')
  pkg_install() { apt-get -qq install -y "$@" >/tmp/install.log 2>&1; }
fi

if [ "${#meta[@]}" -gt 0 ] && meta_complete "${wants[@]}"; then
  pkg_install "${pkgs[@]}" "${meta[@]}" || { tail -20 /tmp/install.log; fail "install with the ngm-php metapackage"; }
  ok "installed ngm-php + ${#pkgs[@]} packages on ${PRETTY_NAME}"
else
  # a partial build (make pkg): the metapackage needs minors that are not here
  pkg_install "${pkgs[@]}" || { tail -20 /tmp/install.log; fail "install"; }
  ok "installed ${#pkgs[@]} packages on ${PRETTY_NAME} (partial build: ngm-php metapackage not tested)"
fi

# PHP snippets must parse on 5.3: array() not [], no password_hash() (5.5+)
ctx='stream_context_create(array("http"=>array("protocol_version"=>1.1,"header"=>"Connection: close")))'
for P in /opt/ngm/php/[0-9]*.[0-9]*; do
  m="${P##*/}"
  php="${P}/bin/php"
  echo "PHP ${m}:"
  missing="$(for b in "$php" "${P}/sbin/php-fpm" "${P}"/lib/php/extensions/*/*.so; do ldd "$b" 2>/dev/null | grep 'not found' || true; done)"
  [ -z "$missing" ] || fail "${m}: unresolved libraries: ${missing}"
  "$php" -v 2>/tmp/stderr.log | head -1 | grep -q "^PHP ${m}\." || fail "${m}: php -v"
  # nothing on stderr: a loader warning (e.g. libpq's "no version information
  # available") lands in every cron mail, wp-cli run and FPM journal
  [ ! -s /tmp/stderr.log ] || { cat /tmp/stderr.log >&2; fail "${m}: php -v wrote to stderr"; }
  "${P}/bin/php-cgi" -v >/dev/null 2>/tmp/stderr.log || fail "${m}: php-cgi -v"
  [ ! -s /tmp/stderr.log ] || { cat /tmp/stderr.log >&2; fail "${m}: php-cgi -v wrote to stderr"; }
  # lsphp: judge the banner, 5.3's exits 1 after -v
  lsv="$("${P}/bin/lsphp" -v 2>/tmp/stderr.log | head -1 || true)"
  case "$lsv" in "PHP ${m}."*" (litespeed)"*) ;; *) fail "${m}: lsphp -v reports '${lsv}'" ;; esac
  [ ! -s /tmp/stderr.log ] || { cat /tmp/stderr.log >&2; fail "${m}: lsphp -v wrote to stderr"; }
  ok "$("$php" -v | head -1 | cut -c1-40)"
  mods="$("$php" -m)"
  for x in openssl curl gd mbstring ldap tidy zip pgsql pdo_mysql sqlite3 soap xsl gmp; do
    grep -qx "$x" <<<"$mods" || fail "${m}: module ${x} missing"
  done
  ok "modules"
  "$php" -v | grep -qi ioncube || fail "${m}: ionCube not loaded"
  "$php" -r 'exit(OPENSSL_VERSION_NUMBER >= 0x30500000 ? 0 : 1);' || fail "${m}: not on OpenSSL 3.5"
  [ "$("$php" -r 'echo openssl_digest("abc","md4");')" = a448017aaf21d8525fc10ae87aa6729d ] || fail "${m}: legacy provider (md4)"
  ok "ionCube, OpenSSL 3.5, legacy provider"
  "$php" -r "exit(strlen(file_get_contents('https://www.php.net/', false, ${ctx})) > 0 ? 0 : 1);" || fail "${m}: HTTPS via the OpenSSL stream"
  "$php" -r '$c=curl_init("https://www.php.net/"); curl_setopt($c,CURLOPT_RETURNTRANSFER,1); curl_setopt($c,CURLOPT_TIMEOUT,20); exit(curl_exec($c)===false ? 1 : 0);' || fail "${m}: HTTPS via curl/GnuTLS (CA bundle?)"
  ok "HTTPS: OpenSSL stream + curl"
  "$php" -r 'tidy_parse_string("<p>x"); $z=new ZipArchive; $f=tempnam("/tmp","z"); $z->open($f, ZipArchive::OVERWRITE); $z->addFromString("a","b"); $z->close(); $ok = strlen(crypt("x","\$6\$salt")) > 20; if (function_exists("password_hash")) $ok = $ok && password_verify("x", password_hash("x", PASSWORD_DEFAULT)); exit($ok ? 0 : 1);' \
    || fail "${m}: bundled libraries (tidy / zip / crypt)"
  ok "bundled tidy, zip, crypt"
  "${P}/sbin/php-fpm" -t >/tmp/stderr.log 2>&1 || { cat /tmp/stderr.log; fail "${m}: php-fpm -t"; }
  # its one expected line is the "test is successful" NOTICE; anything else fails
  if grep -qv -e 'NOTICE: configuration file .* test is successful$' -e '^[[:space:]]*$' /tmp/stderr.log; then
    cat /tmp/stderr.log >&2; fail "${m}: php-fpm -t printed more than its success notice"
  fi
  ok "php-fpm -t"
  if [ "$CPANEL" = 1 ]; then
    scl="ngm-php${m//./}"
    scl --list 2>/dev/null | grep -qx "$scl" || fail "${m}: not registered with SCL (cPanel)"
    [ -x "/opt/ngm/${scl}/root/usr/bin/php-cgi" ] && [ -x "/opt/ngm/${scl}/root/usr/sbin/php-fpm" ] || fail "${m}: SCL root lacks php-cgi / php-fpm"
    [ "$(readlink -f "/opt/ngm/${scl}/root/etc")" = "$(readlink -f "${P}/etc")" ] || fail "${m}: SCL etc is not the runtime's etc"
    scl enable "$scl" 'php -v' | head -1 | grep -q "^PHP ${m}\." || fail "${m}: scl enable ${scl} php -v"
    grep -qx "application/x-httpd-${scl}___lsphp /opt/ngm/${scl}/root/usr/bin/lsphp" /etc/container/php.handler \
      || fail "${m}: lsphp not registered with mod_lsapi"
    [ -x "/opt/ngm/${scl}/root/usr/bin/lsphp" ] || fail "${m}: SCL root lacks lsphp"
    ok "cPanel: registered as SCL ${scl} (+ lsphp with mod_lsapi)"
  fi
done

if [ "$CPANEL" = 1 ]; then
  last="$(ls -d /opt/ngm/php/[0-9]*.[0-9]* | tail -1)"; last="${last##*/}"; scl="ngm-php${last//./}"
  dnf -q remove -y "$scl" >/tmp/remove.log 2>&1 || { tail -20 /tmp/remove.log; fail "dnf remove ${scl}"; }
  ! scl --list 2>/dev/null | grep -qx "$scl" && [ ! -e "/etc/scl/prefixes/${scl}" ] || fail "cPanel: ${scl} still registered after removal"
  ! grep -q "^application/x-httpd-${scl}___lsphp " /etc/container/php.handler || fail "cPanel: ${scl} lsphp still in php.handler after removal"
  grep -q '^application/x-httpd-ea-php74___lsphp ' /etc/container/php.handler || fail "cPanel: removing ${scl} dropped an ea-php line from php.handler"
  ok "cPanel: removing ${scl} unregisters it (SCL and mod_lsapi)"
fi
echo "PASS ${DISTRO}"
