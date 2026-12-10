# Postfix for Amazon Linux

Current Postfix releases as signed RPMs for Amazon Linux 2023 and Amazon Linux 2027, for `x86_64` and `aarch64`.

These builds are for servers that want the latest features and bug fixes from the Postfix project. A Linux distribution usually freezes Postfix at one version for its whole life, and backports security fixes but few other bug fixes. On Amazon Linux:

- AL2027 ships Postfix 3.10, behind the [latest stable Postfix release](http://ftp.porcupine.org/mirrors/postfix-release/index.html#stable).
- AL2023 ships Postfix 3.7, which reached end of life in March 2026.

These repositories build each new Postfix release from the Postfix source and Fedora's RPM spec, usually within a day of its release.

## Install

Add the repository for your Amazon Linux release and Postfix series, then install or upgrade:

```sh
# Amazon Linux 2027, Postfix 3.11
curl -fsSLo /etc/yum.repos.d/postfix-al2027-3.11.repo https://yasharf.github.io/postfix.AmazonLinux/postfix-al2027-3.11.repo
dnf upgrade postfix    # or: dnf install postfix
```

```sh
# Amazon Linux 2023, Postfix 3.11
curl -fsSLo /etc/yum.repos.d/postfix-al2023-3.11.repo https://yasharf.github.io/postfix.AmazonLinux/postfix-al2023-3.11.repo
dnf upgrade postfix    # or: dnf install postfix
```

## Signing

| Release | Key                                                                                                                                                                                                                                   |
| ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| AL2023  | [`RPM-GPG-KEY-yasharf-al2023`](https://yasharf.github.io/postfix.AmazonLinux/RPM-GPG-KEY-yasharf-al2023), RSA-4096, fingerprint `777625EB8DD729DED69AFAE51AC59EAA21B89A3C`                                                            |
| AL2027  | [`RPM-GPG-KEY-yasharf-al2027`](https://yasharf.github.io/postfix.AmazonLinux/RPM-GPG-KEY-yasharf-al2027), post-quantum ML-DSA-65+Ed25519 (OpenPGP v6), fingerprint `18EF05EE60126EF5154EEB2A59884431DEF6A20C9A3F94B98F95A0BBA7FC2ACD` |

**Temporary:** a bug in librepo ([librepo#433](https://github.com/rpm-software-management/librepo/issues/433)) stops `dnf` from checking post-quantum signatures on repository metadata. Until it's fixed, the `.repo` files don't ask `dnf` to check the metadata signature. `dnf` still checks every package's signature.

## Optional packages

Each lookup table type is a separate package:

| Package                | For                                |
| ---------------------- | ---------------------------------- |
| `postfix-ldap`         | LDAP lookup tables                 |
| `postfix-mysql`        | MySQL / MariaDB lookup tables      |
| `postfix-pgsql`        | PostgreSQL lookup tables           |
| `postfix-sqlite`       | SQLite lookup tables               |
| `postfix-lmdb`         | LMDB lookup tables                 |
| `postfix-cdb`          | CDB lookup tables                  |
| `postfix-pcre`         | PCRE lookup tables                 |
| `postfix-perl-scripts` | The `pflogsumm` and `qshape` tools |

**AL2027 builds have no Berkeley DB, so no `hash:` or `btree:` tables.** The default table type is `lmdb`, and `postfix-lmdb` is installed with `postfix`. Move your `hash:` and `btree:` tables to `lmdb:` before moving to AL2027. On AL2023, install `postfix-lmdb` to do that now.

## Choosing a version

There's one repository per Postfix series: 3.10, 3.11, 3.12, and so on. `dnf upgrade` moves you within your series, for example from 3.11.7 to 3.11.8, but never to 3.12.

To move to a new series, read its [release notes](https://www.postfix.org/announcements.html), then swap the `.repo` file:

```sh
rm /etc/yum.repos.d/postfix-al2027-3.11.repo
curl -fsSLo /etc/yum.repos.d/postfix-al2027-3.12.repo https://yasharf.github.io/postfix.AmazonLinux/postfix-al2027-3.12.repo
dnf upgrade postfix
```

Older builds stay installable. `dnf list --showduplicates postfix` lists them, and `dnf install postfix-3.11.8-2.amzn2027` installs one.

## What's built

- The two newest Postfix series that are still maintained.
- Every new release in those series, usually within a day.
- AL2023 and AL2027, for `x86_64` and `aarch64`. When a newer Amazon Linux comes out, the previous one keeps getting builds for at least a year.

A series stops getting builds when a newer series replaces it, or when Postfix stops maintaining it. Plan to move to a new series within a few months of its release. Once a series stops getting builds, its packages may later be removed.

## How it's built

Four GitHub Actions workflows run in a chain:

| Workflow      | What it does                                                                                                                                                                                                                       |
| ------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `watch.yml`   | Runs daily and looks for new Postfix releases in the series being built                                                                                                                                                            |
| `build.yml`   | Builds each release for each Amazon Linux release and architecture, in an Amazon Linux container                                                                                                                                   |
| `verify.yml`  | Installs the packages in a clean container and sends mail through them: SMTP, STARTTLS with post-quantum key exchange and SNI, port 465, the `sendmail` command, every lookup table type, postscreen, a milter, a policy service, header checks, relaying out, `qshape` and `pflogsumm`, an upgrade from Amazon Linux's own Postfix, and delivery to this project's Dovecot |
| `publish.yml` | Signs the packages and the repository metadata, then installs from the new repository before and after uploading it. If the install after the upload fails, the upload is undone, and the next Watch run builds the release again. |

A release is published only after it passes on every architecture.

Source tarballs come from `ftp.porcupine.org`, and each is checked against the Postfix release signing key ([`build/postfix-release-key.asc`](build/postfix-release-key.asc)). The spec comes from the newest Fedora branch that has the series.

### Changes to Fedora's spec

| Release | Change                                                          | Why                                                                                                                                |
| ------- | --------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| AL2023  | `--define "rhel 9"`                                             | Uses the spec's RHEL 9 settings, which leave out NIS. AL2023 has no `libnsl2`.                                                     |
| AL2023  | `--follower` changed to `--slave` in the spec's install scripts | AL2023's `alternatives` only knows the older name. Without the change, `sendmail` isn't set up. This is the only edit to the spec. |
| AL2027  | `--define "rhel 10"`                                            | Uses the spec's RHEL 10 settings, which leave out NIS and Berkeley DB. AL2027 has `libnsl2` and `libdb` only in SPAL.              |
| Both    | `Version` and `Release` set to the build's                      | Builds Postfix releases that Fedora hasn't packaged yet                                                                            |

## License

[LICENSE](LICENSE) covers this repository's own files, under the MIT license. It doesn't cover Postfix. No Postfix source is in this repository, and each RPM carries Postfix's own `LICENSE` and `TLS_LICENSE`.
