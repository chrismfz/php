# CloudLinux backported security patches

**Generated** by `tools/import-cloudlinux-patches.py` — do not hand-edit.
Re-run the tool on a newer SRPM and review `git diff patches/`.

## Source

- SRPM: `ea-php74-php-7.4.34-2.el8.cloudlinux.3.src.rpm`
- release: `2.el8.cloudlinux.3`
- sha256: `78dd5c468d8cab63253444f7e848bec2a08fc08cb71237b4e53e91e375e14cef`
- url: https://repo.cloudlinux.com/cloudlinux/EA4/8.1/updates/src/ea-php74-php-7.4.34-2.el8.cloudlinux.3.src.rpm

## What is kept

71 of 102 applied patches are kept and applied by the build (see `series`); the rest are CloudLinux/LiteSpeed/EA4 runtime or build-packaging patches we do not use (full list + reason in `MANIFEST.tsv`).

| category | kept | skipped |
|---|---|---|
| CVE | 70 | 0 |
| build/packaging | 0 | 16 |
| forced | 1 | 0 |
| vendor/sapi | 0 | 15 |

## CVEs covered (70)

CVE-2022-4900, CVE-2022-31631, CVE-2023-0567, CVE-2023-0568, CVE-2023-0662, CVE-2023-3247, CVE-2023-3823, CVE-2023-3824, CVE-2024-2756, CVE-2024-3096, CVE-2024-5458, CVE-2024-8925, CVE-2024-8927, CVE-2024-8928, CVE-2024-8929, CVE-2024-9026, CVE-2024-11233, CVE-2024-11234, CVE-2024-11235, CVE-2024-11236, CVE-2025-1217, CVE-2025-1218, CVE-2025-1219, CVE-2025-1220, CVE-2025-1735, CVE-2025-1736, CVE-2025-6491, CVE-2025-14178, CVE-2026-6103, CVE-2026-6722, CVE-2026-6735, CVE-2026-7260, CVE-2026-7261, CVE-2026-7262, CVE-2026-7568, CVE-2026-9672, CVE-2026-14355, CVE-2026-15353, CVE-2026-17543, CVE-2026-91765, CVE-2026-91766, CVE-2026-91767, CVE-2026-91768, CVE-2026-91769, CVE-2026-92842, CVE-2026-93682, CVE-2026-109618, CVE-2026-126714, CVE-2026-127960, CVE-2026-128064, CVE-2026-128090, CVE-2026-128988, CVE-2026-129289, CVE-2026-129291, CVE-2026-129292, CVE-2026-129474, CVE-2026-129481, CVE-2026-129496, CVE-2026-129506, CVE-2026-129538, CVE-2026-150387, CVE-2026-150630, CVE-2026-150690, CVE-2026-150728, CVE-2026-151055, CVE-2026-151056, CVE-2026-151070, CVE-2026-151083, CVE-2026-151112, CVE-2026-151113

## Skipped (31)

- `0002-Prevent-PEAR-package-from-bringing-in-devel.patch` — build/packaging glue, not a source security/bug backport
- `0003-Modify-standard-mail-extenstion-to-add-X-PHP-Script-.patch` — build/packaging glue, not a source security/bug backport
- `0004-Removed-ZTS-support.patch` — build/packaging glue, not a source security/bug backport
- `0006-FPM-Ensure-docroot-is-in-the-user-s-homedir.patch` — build/packaging glue, not a source security/bug backport
- `0007-Chroot-FPM-users-with-noshell-and-jailshell.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `0008-Patch-epoll.c-per-bug-report-in-upstream.patch` — build/packaging glue, not a source security/bug backport
- `0009-Add-support-for-use-of-the-system-timezone-database-.patch` — build/packaging glue, not a source security/bug backport
- `0010-Add-AUTOCONF-AUTOHEADER-variables-for-C6.patch` — build/packaging glue, not a source security/bug backport
- `0011-0022-PLESK-missed-kill.patch` — build/packaging glue, not a source security/bug backport
- `0012-Revert-new-.user.ini-search-behavior.patch` — build/packaging glue, not a source security/bug backport
- `0013-Prevent-kill_all_lockers-from-crashing-PHP.patch` — build/packaging glue, not a source security/bug backport
- `0014-Update-libxml-include-file-references.patch` — build/packaging glue, not a source security/bug backport
- `0015-libxml2-2.13-makes-changes-to-how-the-parsing-state-.patch` — build/packaging glue, not a source security/bug backport
- `0016-ZC-12495-Force-c-17-for-latest-libicu-support.patch` — build/packaging glue, not a source security/bug backport
- `0017-Fix-libxml2-v2.15.0-compatibility.patch` — build/packaging glue, not a source security/bug backport
- `0044-Report-PHP-version-7.4.34.patch` — build/packaging glue, not a source security/bug backport
- `1001-Fix-build-snmp-without-des.patch` — build/packaging glue, not a source security/bug backport
- `cloudlinux-php-fpm.7.0.dl.ea-php.v4.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1-graceful_stop.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1-log.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1-move_override_ini.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1-process_lsapi_phpini.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1-tsrmls.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1-userini_homedir.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1.avoid_zombies.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1.crash_limit.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1.dis_keeplistener.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1.use_reject.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.0.1.wink_fix.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.1-cloudlinux.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
- `litespeed-8.3-document_root_env.patch` — CloudLinux/LiteSpeed/EA4 runtime- or SAPI-specific
