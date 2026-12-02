#!/usr/bin/env bash
#
# smoke.sh — install the built packages on a CLEAN distro container and prove
# every minor runs there (the Makefile's `make test` starts one per distro).
# /pkgs holds dist/ (rpm/ and deb/). Exit non-zero on the first failure.

set -Eeuo pipefail

fail() { printf '\033[1;31mFAIL:\033[0m [%s] %s\n' "$DISTRO" "$*" >&2; exit 1; }
ok()   { printf '  \033[1;32m✓\033[0m %s\n' "$*"; }
. /etc/os-release
DISTRO="${ID}${VERSION_ID%%.*}"

shopt -s nullglob
if command -v dnf >/dev/null 2>&1; then
  # EL9 keeps aspell (pspell) in CRB; EL10 has it in AppStream
  if [ "${VERSION_ID%%.*}" = 9 ]; then
    dnf -q install -y dnf-plugins-core >/dev/null 2>&1 && dnf config-manager --set-enabled crb
  fi
  pkgs=(/pkgs/rpm/ngm-php-common-*.rpm /pkgs/rpm/ngm-php[0-9]*.rpm)
  # the metapackage only when every minor it requires was built
  meta=(/pkgs/rpm/ngm-php-[0-9]*.noarch.rpm)
  dnf -q install -y "${pkgs[@]}" "${meta[@]}" >/tmp/install.log 2>&1 \
    || dnf -q install -y "${pkgs[@]}" >/tmp/install.log 2>&1 \
    || { tail -20 /tmp/install.log; fail "dnf install"; }
else
  export DEBIAN_FRONTEND=noninteractive
  apt-get -qq update >/dev/null
  pkgs=(/pkgs/deb/ngm-php-common_*.deb /pkgs/deb/ngm-php[0-9]*_*.deb)
  meta=(/pkgs/deb/ngm-php_*_all.deb)
  apt-get -qq install -y "${pkgs[@]}" "${meta[@]}" >/tmp/install.log 2>&1 \
    || apt-get -qq install -y "${pkgs[@]}" >/tmp/install.log 2>&1 \
    || { tail -20 /tmp/install.log; fail "apt install"; }
fi
ok "installed ${#pkgs[@]} packages on ${PRETTY_NAME}"

# PHP snippets must parse on 5.3: array() not [], no password_hash() (5.5+)
ctx='stream_context_create(array("http"=>array("protocol_version"=>1.1,"header"=>"Connection: close")))'
for P in /opt/ngm/php/[0-9]*.[0-9]*; do
  m="${P##*/}"
  php="${P}/bin/php"
  echo "PHP ${m}:"
  missing="$(for b in "$php" "${P}/sbin/php-fpm" "${P}"/lib/php/extensions/*/*.so; do ldd "$b" 2>/dev/null | grep 'not found' || true; done)"
  [ -z "$missing" ] || fail "${m}: unresolved libraries: ${missing}"
  "$php" -v | head -1 | grep -q "^PHP ${m}\." || fail "${m}: php -v"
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
  "${P}/sbin/php-fpm" -t >/dev/null 2>&1 || { "${P}/sbin/php-fpm" -t; fail "${m}: php-fpm -t"; }
  ok "php-fpm -t"
done
echo "PASS ${DISTRO}"
