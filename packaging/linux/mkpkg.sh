#!/usr/bin/env bash
#
# mkpkg.sh — build NGM's legacy PHP ONCE and package it as both .rpm and .deb.
# Runs INSIDE the EL9 builder container (the Makefile starts it; see `make help`);
# never on a host: it builds into /opt/ngm/php and installs build dependencies.
#
#   mkpkg.sh common   ngm-php-common: private OpenSSL 3.5 + curl/GnuTLS + libmcrypt,
#                     plus the bundled libraries below, under /opt/ngm/php
#   mkpkg.sh php      ngm-phpNN for PHP_MINOR
#   mkpkg.sh meta     ngm-php: the metapackage that requires every minor
#
# One build for every distro, the cfm-edge way: build on the OLDEST glibc we
# target (EL9, 2.34), so the binaries run on EL9/EL10 and Debian 12/13 alike.
# What makes that work is the set of libraries each binary needs from the system:
# every soname must exist, unchanged, on all of them. Most do (libxml2.so.2,
# libpq.so.5, …: those stay the distro's, and get the distro's security updates).
# The few that differ between EL9 and Debian 12 are BUNDLED into /opt/ngm/php/lib
# from the EL9 build root (see BUNDLE), and every binary finds them via RUNPATH.
# They are frozen at build time: a CVE in one of them reaches servers when we
# rebuild, not through apt/dnf — the price of one package for all.
#
# Env (set by the Makefile):
#   PHP_MINOR   5.3 … 7.4                        (php)
#   MINORS      "5.3 5.6 …"                      (meta)
#   PKG_STAMP   YYYYMMDDHHMM: the package release, so every run is newer
#   OUT         where packages land (default /out): OUT/rpm, OUT/deb
#   SRC         the repository, read-only (default /src)

set -Eeuo pipefail

SRC="${SRC:-/src}"
OUT="${OUT:-/out}"
PKG_STAMP="${PKG_STAMP:?PKG_STAMP is required}"
NGM_ROOT=/opt/ngm/php
LIBDIR="${NGM_ROOT}/lib"                       # the bundled libraries
MAINTAINER="Christos Panagiotakis <chris@nixpal.com>"
HOMEPAGE="https://github.com/chrismfz/php"

# Libraries whose soname differs between our targets (EL9 vs Debian 12: libxcrypt
# 2 vs 1, OpenLDAP 2.6 vs 2.5, tidy 5.8 vs 5.6, libzip 1.7 vs 1.7-with-soname-4;
# Cyrus SASL .so.3 vs .so.2). Bundled from the EL9 build root.
BUNDLE=(libcrypt.so.2 libldap.so.2 liblber.so.2 libsasl2.so.3 libtidy.so.58 libzip.so.5)

# Debian package for every soname a packaged ELF may need from the system.
# "new | old": Debian 13's 64-bit-time_t rename first, Debian 12's name second.
# A NEEDED soname missing here fails the build: add it after checking it exists,
# with that soname, on Debian 12 AND 13 (else it belongs in BUNDLE).
declare -A DEB_PKG=(
  [libc.so.6]=libc6 [libm.so.6]=libc6 [librt.so.1]=libc6 [libdl.so.2]=libc6
  [libpthread.so.0]=libc6 [libresolv.so.2]=libc6 [ld-linux-x86-64.so.2]=libc6
  [libutil.so.1]=libc6
  [libgcc_s.so.1]=libgcc-s1 [libstdc++.so.6]=libstdc++6
  [libz.so.1]=zlib1g [libbz2.so.1]=libbz2-1.0 [liblzma.so.5]=liblzma5 [libzstd.so.1]=libzstd1
  [libaspell.so.15]=libaspell15 [libpspell.so.15]=libaspell15
  [libxml2.so.2]=libxml2 [libxslt.so.1]=libxslt1.1 [libexslt.so.0]=libxslt1.1
  [libfreetype.so.6]=libfreetype6 [libjpeg.so.62]=libjpeg62-turbo
  [libpng16.so.16]="libpng16-16t64 | libpng16-16"
  [libgmp.so.10]=libgmp10 [libonig.so.5]=libonig5 [libpcre2-8.so.0]=libpcre2-8-0
  [libpq.so.5]=libpq5 [libsqlite3.so.0]=libsqlite3-0
  [libncurses.so.6]=libncurses6 [libtinfo.so.6]=libtinfo6
  [libreadline.so.8]="libreadline8t64 | libreadline8"
  [libgnutls.so.30]="libgnutls30t64 | libgnutls30"
  [libnettle.so.8]="libnettle8t64 | libnettle8"
  [libhogweed.so.6]="libhogweed6t64 | libhogweed6"
  [libevent-2.1.so.7]="libevent-2.1-7t64 | libevent-2.1-7"
  [libgssapi_krb5.so.2]="libgssapi-krb5-2" [libkrb5.so.3]="libkrb5-3"
  [libk5crypto.so.3]="libk5crypto3" [libcom_err.so.2]="libcom-err2"
)

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

command -v rpmbuild >/dev/null 2>&1 || die "rpmbuild missing (not the builder image?)"
command -v dpkg-deb >/dev/null 2>&1 || die "dpkg-deb missing (not the builder image?)"
command -v patchelf >/dev/null 2>&1 || die "patchelf missing (not the builder image?)"
grep -q -- --clear-symbol-version < <(patchelf --help 2>&1) || die "patchelf lacks --clear-symbol-version (needs >= 0.12)"
command -v objdump >/dev/null 2>&1 && command -v readelf >/dev/null 2>&1 || die "binutils missing (not the builder image?)"
command -v python3 >/dev/null 2>&1 || die "python3 missing (not the builder image?)"

WORK="$(mktemp -d /tmp/mkpkg.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "${OUT}/rpm" "${OUT}/deb"

dep_versions() {
  # shellcheck disable=SC1091
  ( source "${SRC}/build.sh" >/dev/null && printf '%s %s\n' "$OPENSSL_VERSION" "$CURL_VERSION" )
}
read -r OPENSSL_VERSION CURL_VERSION < <(dep_versions)
COMMON_VERSION="${OPENSSL_VERSION}+curl${CURL_VERSION}"
COMMIT="$(git -C "$SRC" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"

is_elf() { [ -f "$1" ] && [ ! -L "$1" ] && [ "$(head -c4 "$1" 2>/dev/null | tr -d '\0')" = $'\x7fELF' ]; }

# EL's libpq versions its symbols RHPG_9.6, a Red Hat-only name; Debian's libpq5
# defines no versions, so there every php/php-fpm start printed "libpq.so.5: no
# version information available" to stderr (cron mail, wp-cli, the FPM journal).
# libpq stays the distro's (soname-stable, security updates): instead every
# staged ELF loses the RHPG requirement. patchelf makes each symbol reference
# unversioned; tools/elf-drop-verneed.py then removes the libpq.so.5 -> RHPG_9.6
# record, which glibc checks on its own. Unversioned references bind to EL's
# versioned libpq as well (its default version), so one binary serves both.
unversion_libpq() {
  local root="$1" f s n=0
  local -a args elfs=()
  while IFS= read -r -d '' f; do is_elf "$f" && elfs+=("$f"); done < <(find "$root" -type f -print0)
  for f in "${elfs[@]}"; do
    grep -q 'RHPG_' < <(readelf -V "$f") || continue
    # the version column is the one before the name: "(RHPG_9.6)" on newer
    # binutils, a bare "RHPG_9.6" on EL9's 2.35
    args=()
    while read -r s; do args+=(--clear-symbol-version "$s"); done \
      < <(objdump -T "$f" | awk 'NF > 1 && $(NF-1) ~ /^\(?RHPG_/ {print $NF}' | sort -u)
    [ "${#args[@]}" -gt 0 ] || die "${f#"$root"}: needs RHPG_ but no RHPG_ symbol was parsed from objdump -T"
    patchelf "${args[@]}" "$f"
    python3 -I "${SRC}/tools/elf-drop-verneed.py" libpq.so.5 "$f" >/dev/null
    n=$((n + 1))
  done
  # stage-wide, independent of the parsing above: nothing may still need RHPG_
  for f in "${elfs[@]}"; do
    if grep -q 'RHPG_' < <(objdump -T "$f"; readelf -V "$f"); then
      die "${f#"$root"}: still requires an RHPG_ symbol version"
    fi
  done
  log "cleared the RHPG (EL libpq) symbol versions in ${n} ELF file(s)"
}

# Sonames the packaged ELFs need that nothing in the package or the private
# prefixes provides: what the distro must supply.
system_needs() {
  local root="$1" f s
  local -A have=() need=()
  while IFS= read -r -d '' f; do have["${f##*/}"]=1; done \
    < <(find "$root" "${NGM_ROOT}" -name '*.so*' -print0 2>/dev/null)
  while IFS= read -r -d '' f; do
    is_elf "$f" || continue
    while read -r s; do need["$s"]=1; done < <(patchelf --print-needed "$f" 2>/dev/null)
  done < <(find "$root" -type f -print0)
  for s in "${!need[@]}"; do [ -n "${have[$s]:-}" ] || echo "$s"; done | LC_ALL=C sort
}

# ── rpm ───────────────────────────────────────────────────────────────────────
# rpm_build <name> <version> <summary> <description> <stage> <requires…>
# RPM_EPOCH and RPM_SCRIPTLETS (spec text), when set, go into the spec.
RPM_EPOCH="" RPM_SCRIPTLETS=""
rpm_build() {
  local name="$1" version="$2" summary="$3" desc="$4" stage="$5"; shift 5
  local top="${WORK}/rpm-${name}" spec list req date
  mkdir -p "$top"/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}
  spec="${top}/SPECS/${name}.spec"
  list="${top}/files.list"
  : > "$list"
  if [ -n "$stage" ]; then
    ( cd "$stage" && find . -mindepth 1 | LC_ALL=C sort ) | while read -r p; do
      p="${p#.}"
      if [ -d "${stage}${p}" ] && [ ! -L "${stage}${p}" ]; then
        printf '%%dir %s\n' "$p"
      else
        case "$p" in
          */etc/php.ini|*/etc/php-fpm.conf|*/etc/php-fpm.d/*.conf|*/openssl-3.5/openssl.cnf)
            printf '%%config(noreplace) %s\n' "$p" ;;
          *) printf '%s\n' "$p" ;;
        esac
      fi
    done > "$list"
  fi
  date="$(LC_ALL=C date -u +'%a %b %d %Y')"
  {
    cat <<EOF
# Generated by packaging/linux/mkpkg.sh — do not edit.
%define _build_id_links none
%global debug_package %{nil}
%global __strip /bin/true
%global __brp_check_rpaths %{nil}
# The private OpenSSL/curl/libmcrypt and the bundled libraries are ours, never
# the system's: provide nothing from /opt/ngm/php, require none of them.
%global __provides_exclude_from ^${NGM_ROOT}/.*\$
%global __requires_exclude ^(lib(ssl|crypto|curl|mcrypt|ldap|lber|sasl2|tidy|zip)\\.so|libcrypt\\.so\\.2).*\$

Name:           ${name}
Version:        ${version}
Release:        1.${PKG_STAMP}
${RPM_EPOCH:+Epoch:          ${RPM_EPOCH}
}Summary:        ${summary}
License:        PHP-3.01 AND Apache-2.0 AND curl
URL:            ${HOMEPAGE}
EOF
    [ -z "$stage" ] && echo "BuildArch:      noarch"
    for req in "$@"; do echo "Requires:       ${req}"; done
    cat <<EOF

%description
${desc}

%install
mkdir -p %{buildroot}
EOF
    [ -n "$stage" ] && echo "cp -a ${stage}/. %{buildroot}/"
    echo
    [ -n "$RPM_SCRIPTLETS" ] && printf '%s\n\n' "$RPM_SCRIPTLETS"
    echo "%files"
    if [ -n "$stage" ]; then echo "%defattr(-,root,root,-)"; cat "$list"; fi
    cat <<EOF

%changelog
* ${date} ${MAINTAINER} - ${version}-1.${PKG_STAMP}
- Built from chrismfz/php ${COMMIT}
EOF
  } > "$spec"
  SOURCE_DATE_EPOCH="$(date -u +%s)" rpmbuild --quiet \
    --define "_topdir ${top}" --define "_binary_payload w9.gzdio" -bb "$spec"
  prune_older rpm "$name"
  find "${top}/RPMS" -name '*.rpm' -exec cp -f {} "${OUT}/rpm/" \; -exec basename {} \; | sed 's/^/    built /'
}

# prune_older rpm|deb <name>: drop earlier builds of <name> from OUT, so dist/
# never holds two builds of one package (tests glob it, sync uploads it all)
prune_older() {
  local kind="$1" name="$2" f n
  for f in "${OUT}/${kind}/${name}"[-_]*."${kind}"; do
    [ -e "$f" ] || continue
    case "$f" in *"1.${PKG_STAMP}"[._]*) continue ;; esac
    if [ "$kind" = rpm ]; then n="$(rpm -qp --qf '%{NAME}' "$f" 2>/dev/null)"; else n="$(dpkg-deb -f "$f" Package 2>/dev/null)"; fi
    [ "$n" = "$name" ] && rm -f "$f" && echo "    dropped older $(basename "$f")"
  done
  return 0
}

# ── deb ───────────────────────────────────────────────────────────────────────
# deb_build <name> <version> <summary> <description> <stage> <postinst> <depends…>
# Edited config must survive upgrades without dpkg prompting (apt -y cannot
# answer a conffile question): php.ini & co. ship under <prefix>/etc.dist and
# postinst copies each only where it is missing (the rpm's %config(noreplace)).
deb_build() {
  local name="$1" version="$2" summary="$3" desc="$4" stage="$5" postinst="$6"; shift 6
  local postrm="${DEB_POSTRM:-}"
  local root="${WORK}/deb-${name}" deps="" arch=amd64 d f s
  rm -rf "$root"; mkdir -p "${root}/DEBIAN"
  if [ -n "$stage" ]; then
    cp -a "${stage}/." "${root}/"
    for d in "${root}${NGM_ROOT}"/[0-9]*.[0-9]*/etc; do
      [ -d "$d" ] || continue
      for f in php.ini php-fpm.conf php-fpm.d/www.conf; do
        [ -e "${d}/${f}" ] || continue
        mkdir -p "$(dirname "${d}.dist/${f}")"
        mv "${d}/${f}" "${d}.dist/${f}"
      done
    done
    # cert.pem points at the BUILD host's CA bundle path; on Debian postinst
    # creates it instead, so dpkg never restores a dangling one on upgrade
    rm -f "${root}${NGM_ROOT}/openssl-3.5/cert.pem"
    for s in $(system_needs "$root"); do
      [ -n "${DEB_PKG[$s]:-}" ] || die "${name}: needs ${s} from the system, and DEB_PKG does not map it (check it exists on Debian 12 and 13, else BUNDLE it)"
      case ", ${deps}, " in *", ${DEB_PKG[$s]}, "*) ;; *) deps="${deps:+${deps}, }${DEB_PKG[$s]}" ;; esac
    done
  else
    arch=all
  fi
  for d in "$@"; do deps="${d}${deps:+, ${deps}}"; done
  # Installed-Size (KiB, everything but DEBIAN/): without it apt says "0 B"
  local kib
  kib="$(du -sk --apparent-size --exclude=DEBIAN -- "$root" | cut -f1)"
  {
    echo "Package: ${name}"
    echo "Version: ${version}-1.${PKG_STAMP}"
    echo "Architecture: ${arch}"
    echo "Maintainer: ${MAINTAINER}"
    echo "Installed-Size: ${kib}"
    [ -n "$deps" ] && echo "Depends: ${deps}"
    echo "Section: php"
    echo "Priority: optional"
    echo "Homepage: ${HOMEPAGE}"
    echo "Description: ${summary}"
    printf '%s\n' "$desc" | fold -s -w 76 | sed 's/^/ /; s/^ $/ ./'
  } > "${root}/DEBIAN/control"
  if [ -n "$postinst" ]; then
    printf '%s\n' "$postinst" > "${root}/DEBIAN/postinst"
    chmod 0755 "${root}/DEBIAN/postinst"
  fi
  if [ -n "$postrm" ]; then
    printf '%s\n' "$postrm" > "${root}/DEBIAN/postrm"
    chmod 0755 "${root}/DEBIAN/postrm"
  fi
  prune_older deb "$name"
  dpkg-deb --root-owner-group -Zxz --build "$root" \
    "${OUT}/deb/${name}_${version}-1.${PKG_STAMP}_${arch}.deb" >/dev/null
  echo "    built ${name}_${version}-1.${PKG_STAMP}_${arch}.deb"
}

# postinst snippets (Debian; on EL the build-time paths and groups are right)
POSTINST_COMMON='#!/bin/sh
# The private OpenSSL (and curl through it) reads its CA bundle from
# /opt/ngm/php/openssl-3.5/cert.pem: point it at this system'"'"'s bundle.
# The bundled (EL) OpenLDAP reads /etc/openldap/ldap.conf; Debian keeps it at
# /etc/ldap/ldap.conf, so link it there when nothing else owns that path.
set -e
for b in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/ca-bundle.pem; do
  if [ -s "$b" ]; then ln -sfn "$b" /opt/ngm/php/openssl-3.5/cert.pem; break; fi
done
if [ -e /etc/ldap/ldap.conf ] && [ ! -e /etc/openldap/ldap.conf ] && [ ! -L /etc/openldap/ldap.conf ]; then
  mkdir -p /etc/openldap
  ln -s ../ldap/ldap.conf /etc/openldap/ldap.conf
fi
exit 0'

POSTRM_COMMON='#!/bin/sh
# purge: what postinst created (dpkg does not own it)
set -e
if [ "$1" = purge ]; then
  rm -f /opt/ngm/php/openssl-3.5/cert.pem
  [ "$(readlink /etc/openldap/ldap.conf 2>/dev/null)" = ../ldap/ldap.conf ] && rm -f /etc/openldap/ldap.conf
  rmdir /etc/openldap 2>/dev/null || true
fi
exit 0'

POSTINST_PHP='#!/bin/sh
# Seed the editable config (shipped under etc.dist) where it is missing; an
# existing file is the site'"'"'s and is never overwritten. Debian has no group
# "nobody" (it is "nogroup"), so a freshly seeded FPM pool gets that instead.
set -e
for dist in /opt/ngm/php/*/etc.dist; do
  [ -d "$dist" ] || continue
  etc="${dist%.dist}"
  (cd "$dist" && find . -type f) | while read -r f; do
    [ -e "${etc}/${f}" ] && continue
    mkdir -p "$(dirname "${etc}/${f}")"
    cp -p "${dist}/${f}" "${etc}/${f}"
    if ! getent group nobody >/dev/null 2>&1 && getent group nogroup >/dev/null 2>&1; then
      sed -i "s/^\(group[[:space:]]*=[[:space:]]*\)nobody[[:space:]]*$/\1nogroup/" "${etc}/${f}"
    fi
  done
done
exit 0'

# ── targets ───────────────────────────────────────────────────────────────────
do_common() {
  local stage="${WORK}/stage-common" l src existing
  log "private OpenSSL ${OPENSSL_VERSION} + curl ${CURL_VERSION} + libmcrypt -> ${NGM_ROOT}"
  (
    # shellcheck disable=SC1091
    PHP_MINOR=7.1 source "${SRC}/build.sh"
    detect_hardening
    build_openssl
    provision_openssl_runtime_files
    build_curl
    build_libmcrypt
  )
  # spent source trees out of the cache; the verified tarballs stay
  find /build -mindepth 1 -maxdepth 1 -type d \
    \( -name 'openssl-*' -o -name 'curl-*' -o -name 'libmcrypt-*' \) -exec rm -rf {} +

  # The bundled libraries ship as copies: take them from an UP-TO-DATE build
  # root every time, or a cached builder image would freeze them forever.
  log "refreshing the build root (dnf upgrade) before bundling"
  dnf -y -q upgrade >/dev/null
  log "bundling ${BUNDLE[*]} -> ${LIBDIR}"
  mkdir -p "$LIBDIR"
  for l in "${BUNDLE[@]}"; do
    src="$(readlink -f "/usr/lib64/${l}")"
    [ -f "$src" ] || die "bundled library ${l} not found in the build root"
    install -m 0755 "$src" "${LIBDIR}/${l}"
    # their own dependencies resolve to the bundle / private OpenSSL first
    patchelf --set-rpath "${LIBDIR}:${NGM_ROOT}/openssl-3.5/lib64" "${LIBDIR}/${l}"
  done

  # once per run (PKG_STAMP): a later run repackages, so changes reach it
  existing="$(find "${OUT}/rpm" -maxdepth 1 -name "ngm-php-common-${COMMON_VERSION}-1.${PKG_STAMP}.*" -print -quit)"
  if [ -n "$existing" ]; then
    log "ngm-php-common ${COMMON_VERSION} already packaged in this run ($(basename "$existing"))"
    return
  fi
  mkdir -p "${stage}${NGM_ROOT}"
  cp -a "${NGM_ROOT}/openssl-3.5" "${NGM_ROOT}/curl-gnutls" "${NGM_ROOT}/libmcrypt" "$LIBDIR" "${stage}${NGM_ROOT}/"
  rm -rf "${stage}${NGM_ROOT}"/*/share/man "${stage}${NGM_ROOT}"/*/share/doc "${stage}${NGM_ROOT}"/*/ssl/misc \
         "${stage}${NGM_ROOT}"/openssl-3.5/misc
  # c_rehash is a perl script nothing here runs; shipping it makes perl a dependency
  rm -f "${stage}${NGM_ROOT}/openssl-3.5/bin/c_rehash"
  find "${stage}${NGM_ROOT}" \( -name '*.a' -o -name '*.la' \) -delete

  local summary desc
  summary="NGM private OpenSSL 3.5, curl (GnuTLS), libmcrypt and bundled libraries for ngm-php"
  desc="The OpenSSL ${OPENSSL_VERSION} LTS (default + legacy providers), curl ${CURL_VERSION} on GnuTLS and libmcrypt that every ngm-phpNN links privately, plus the libraries whose soname differs between distros (${BUNDLE[*]}), all under ${NGM_ROOT}. Nothing outside ${NGM_ROOT} uses them."
  log "packaging ngm-php-common ${COMMON_VERSION}"
  rpm_build ngm-php-common "$COMMON_VERSION" "$summary" "$desc" "$stage"
  DEB_POSTRM="$POSTRM_COMMON" deb_build ngm-php-common "$COMMON_VERSION" "$summary" "$desc" "$stage" "$POSTINST_COMMON" "ca-certificates"
}

do_php() {
  local minor="${PHP_MINOR:?PHP_MINOR is required}" nodot release stage sp=1
  nodot="${minor//./}"
  case "$minor" in 5.*) sp=0 ;; esac
  log "building PHP ${minor} (build.sh) -> ${NGM_ROOT}/${minor}"
  rm -rf "${NGM_ROOT:?}/${minor}"
  # RUNPATH -> the bundled libraries first (build.sh appends env LDFLAGS).
  # lsphp too: cPanel offers its lsapi handler for every PHP once mod_lsapi is
  # installed, and cpanel-scl.sh registers ours with it.
  FORCE=1 ENABLE_SNUFFLEUPAGUS="$sp" ENABLE_LSPHP=1 PHP_MINOR="$minor" NGM_ROOT="$NGM_ROOT" \
  LDFLAGS="-Wl,-rpath,${LIBDIR}" \
    bash "${SRC}/build.sh"
  release="$("${NGM_ROOT}/${minor}/bin/php" -n -r 'echo PHP_VERSION;')"
  for b in php php-cgi lsphp; do
    patchelf --print-rpath "${NGM_ROOT}/${minor}/bin/${b}" | grep -q "${LIBDIR}" \
      || die "${b} ${minor} was linked without ${LIBDIR} in its RUNPATH"
  done

  stage="${WORK}/stage-php${nodot}"
  mkdir -p "${stage}${NGM_ROOT}"
  cp -a "${NGM_ROOT}/${minor}" "${stage}${NGM_ROOT}/"
  # Snuffleupagus ships as a module only: NGM renders its rules and enables it.
  rm -f "${stage}${NGM_ROOT}/${minor}/etc/conf.d/90-snuffleupagus.ini"
  rm -rf "${stage}${NGM_ROOT}/${minor}/etc/snuffleupagus.d" "${stage}${NGM_ROOT}/${minor}/php/man"
  find "${stage}${NGM_ROOT}" \( -name '*.a' -o -name '*.la' \) -delete
  # cPanel registration (a no-op without cPanel); the rpm's scriptlets run it
  install -D -m 0755 "${SRC}/packaging/linux/cpanel-scl.sh" "${stage}${NGM_ROOT}/${minor}/ngm/cpanel-scl.sh"
  unversion_libpq "$stage"

  local summary desc
  summary="NGM security-patched PHP ${release} (CLI, FPM, CGI, lsphp) under ${NGM_ROOT}/${minor}"
  desc="PHP ${release}, past php.net's end of life, with the CloudLinux EA4 security series and NGM's own patches (${HOMEPAGE}, ${COMMIT}). CLI, FPM, CGI and lsphp (LiteSpeed SAPI) with ionCube and OPcache, linked against ngm-php-common's private OpenSSL 3.5 and curl. Installs under ${NGM_ROOT}/${minor}, never into the system PHP."
  log "packaging ngm-php${nodot} ${release}"
  # Epoch 1: always newer than the ngm-phpNN rpms deploy-cpanel.sh built on
  # cPanel hosts (Epoch 0), which this package replaces and re-registers.
  # %posttrans, not %post: when it replaces one of those, the old package's
  # removal (same transaction) deletes the old SCL files after %post would run.
  RPM_EPOCH=1 RPM_SCRIPTLETS="%posttrans
${NGM_ROOT}/${minor}/ngm/cpanel-scl.sh register ${minor} || :

%preun
if [ \$1 -eq 0 ]; then ${NGM_ROOT}/${minor}/ngm/cpanel-scl.sh unregister ${minor} || :; fi" \
  rpm_build "ngm-php${nodot}" "$release" "$summary" "$desc" "$stage" "ngm-php-common >= ${COMMON_VERSION}"
  deb_build "ngm-php${nodot}" "$release" "$summary" "$desc" "$stage" "$POSTINST_PHP" "ngm-php-common (>= ${COMMON_VERSION})"
  # which commit each package came from (make tag checks it against HEAD)
  git -C "$SRC" rev-parse HEAD >> "${OUT}/BUILT_FROM" 2>/dev/null || true
  sort -u -o "${OUT}/BUILT_FROM" "${OUT}/BUILT_FROM" 2>/dev/null || true
  rm -rf /build/php-"${release}"
  find /build -mindepth 1 -maxdepth 1 -type d -name 'snuffleupagus-*' -exec rm -rf {} +
}

do_meta() {
  local minors="${MINORS:?MINORS is required}" m ver summary desc
  local -a reqs=()
  ver="$(date -u +%Y.%m.%d)"
  for m in $minors; do reqs+=("ngm-php${m//./}"); done
  summary="NGM legacy PHP runtimes: every maintained ngm-phpNN"
  desc="Installs every PHP runtime NGM maintains (${minors}) under ${NGM_ROOT}. A minor added later becomes a new dependency of this package, so a regular upgrade brings it in (on Debian: 'apt upgrade'; 'apt-get upgrade' never installs a new package)."
  log "packaging ngm-php ${ver} (${minors})"
  rpm_build ngm-php "$ver" "$summary" "$desc" "" "${reqs[@]}"
  deb_build ngm-php "$ver" "$summary" "$desc" "" "" "${reqs[@]}"
}

case "${1:-}" in
  common) do_common ;;
  php)    do_php ;;
  meta)   do_meta ;;
  *) echo "usage: $0 common|php|meta" >&2; exit 2 ;;
esac
