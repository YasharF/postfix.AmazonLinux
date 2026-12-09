# Postfix for Amazon Linux

Current Postfix releases as signed RPMs for Amazon Linux 2023 and Amazon Linux 2027, for `x86_64` and `aarch64`, published as `dnf` repositories.

Amazon Linux ships an older Postfix and moves it slowly: AL2023 has 3.7.2, and the AL2027 preview has 3.10.10 while Postfix's 3.10 series is further along. This project builds each Postfix release from the Postfix release tarball and Fedora's RPM spec, usually within a day of release.

## Install

Pick your Amazon Linux release and a Postfix release series, add that repository, then install or upgrade:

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

This replaces Amazon Linux's own Postfix in place. There's nothing to uninstall first. The repository sets `priority=5`, because Amazon Linux's own repository is priority 10 and `dnf` compares priority before version.

The first `dnf` command asks you to accept the signing key.

## Signing

| Release | Key | Packages checked (`gpgcheck`) | Repository metadata checked (`repo_gpgcheck`) |
|---|---|---|---|
| AL2023 | [`RPM-GPG-KEY-yasharf-al2023`](https://yasharf.github.io/postfix.AmazonLinux/RPM-GPG-KEY-yasharf-al2023), RSA-4096, fingerprint `777625EB8DD729DED69AFAE51AC59EAA21B89A3C` | yes | yes |
| AL2027 | [`RPM-GPG-KEY-yasharf-al2027`](https://yasharf.github.io/postfix.AmazonLinux/RPM-GPG-KEY-yasharf-al2027), post-quantum ML-DSA-65+Ed25519 (OpenPGP v6) | yes | not yet |

AL2027's `rpm` and `dnf` check post-quantum package signatures. Its `dnf` can't yet check a post-quantum signature on the repository metadata ([librepo#433](https://github.com/rpm-software-management/librepo/issues/433)), so the AL2027 `.repo` files set `repo_gpgcheck=0` for now. The metadata is signed anyway, so turning the check on later needs no change here beyond the `.repo` files (workaround [`al2027-repo-gpgcheck-off`](WORKAROUNDS.md#al2027-repo-gpgcheck-off)).

AL2023's `rpm` can't check anything newer than RSA, so AL2023 keeps an RSA key.

To check a downloaded RPM by hand:

```sh
rpm --import https://yasharf.github.io/postfix.AmazonLinux/RPM-GPG-KEY-yasharf-al2027
rpm -K postfix-*.rpm    # want: digests signatures OK
```

## Optional packages

Postfix's lookup-table backends ship as separate packages. All of them are built here:

| Package | For |
| --- | --- |
| `postfix-ldap` | LDAP lookup tables |
| `postfix-mysql` | MySQL / MariaDB lookup tables |
| `postfix-pgsql` | PostgreSQL lookup tables |
| `postfix-sqlite` | SQLite lookup tables |
| `postfix-lmdb` | LMDB lookup tables |
| `postfix-cdb` | CDB lookup tables |
| `postfix-pcre` | PCRE lookup tables |
| `postfix-perl-scripts` | The `pflogsumm` and `qshape` tools |

**AL2027 builds have no Berkeley DB, so no `hash:` or `btree:` tables.** Amazon builds its own AL2027 Postfix the same way, because AL2027 carries Berkeley DB only in SPAL. LMDB is the default table type instead (`default_database_type = lmdb`), and `postfix-lmdb` is installed with `postfix`. Move `hash:` and `btree:` tables to `lmdb:` before moving to AL2027. On AL2023 you can do that now by installing `postfix-lmdb`.

## Choosing a version

There's one repository per Postfix release series (3.10, 3.11, 3.12, 4.0), which is what Postfix itself calls a major release. The 3.11 repository serves every 3.11 release, so `dnf upgrade` takes you from 3.11.7 to 3.11.8, and never to 3.12.

Moving to a new series is something you do deliberately, by swapping the `.repo` file:

```sh
rm /etc/yum.repos.d/postfix-al2027-3.11.repo
curl -fsSLo /etc/yum.repos.d/postfix-al2027-3.12.repo https://yasharf.github.io/postfix.AmazonLinux/postfix-al2027-3.12.repo
dnf upgrade postfix
```

Read the [release notes](https://www.postfix.org/announcements.html) for the new series first. If you leave both `.repo` files in place, `dnf` takes the newest package either offers, which puts you on the newer series.

To stay on one exact build:

```sh
dnf install python3-dnf-plugin-versionlock
dnf versionlock add --raw 'postfix-3.11.8-*'
```

Published builds stay available: `dnf list --showduplicates postfix` lists them, and `dnf install postfix-3.11.8-2.amzn2027` installs one.

## Build policy

| What | Policy |
|---|---|
| Amazon Linux releases | The newest release, once Amazon releases it. The release before it keeps being built for at least a year after that. |
| Postfix series | The newest two series, unless a series reaches end of life first. |
| Builds per series | Only the newest release of each series, at the newest RPM release. Older releases are not rebuilt. |
| End of life | A series leaves the policy when Postfix stops maintaining it, whatever any distribution does. |
| Removal | Nothing is removed automatically. An operator may remove a series that's no longer built. |

When a new Postfix series comes out, move to it within months: the oldest series then leaves the policy.

## How it works

Four GitHub Actions workflows run in a chain:

| Workflow | Does |
|---|---|
| `watch.yml` | Daily. Works out what `policy.json` calls for that isn't published yet, and reports when Amazon Linux's release dates call for a policy change. |
| `build.yml` | Builds each release in a container of each Amazon Linux release, for both architectures. |
| `verify.yml` | Installs the RPMs in a clean container and runs mail through them: SMTP, STARTTLS, the `sendmail` command, every lookup backend, and an in-place upgrade from the distribution's own Postfix. |
| `publish.yml` | Signs the RPMs and the metadata, installs from the assembled repository before uploading, uploads, and installs again from the live site. If that fails, the distribution's upload is reverted and the next `watch.yml` run rebuilds it. |

Dependabot proposes updates to the actions the workflows use. The container images and runner labels are in `policy.json`.

A failure for one Amazon Linux release, Postfix series or architecture doesn't stop the others. A release is published only when it verified on every architecture it was built for.

Source tarballs come from `ftp.porcupine.org`, the Postfix release origin, and are checked against the Postfix release signing key ([`build/postfix-release-key.asc`](build/postfix-release-key.asc)). The spec comes from the newest Fedora branch that carries the series.

### policy.json

Edited by hand. Watch reads it every day.

| Field | Meaning |
|---|---|
| `series_count` | How many of the newest Postfix series to build |
| `oldest_series` | Never build a series older than this |
| `exclude_series` | Series not to build, such as one that reached end of life |
| `distros.<name>.build` | `false` stops building for that Amazon Linux release; what's published stays |
| `distros.<name>.image` | Container image to build and test in |
| `distros.<name>.eol_cycle` | The release's name at [endoflife.date](https://endoflife.date/amazon-linux), for the release dates Watch reports |
| `distros.<name>.signer` | `gpg` (classic key) or `sq` (post-quantum key) |
| `distros.<name>.repo_gpgcheck` | Whether the `.repo` files ask `dnf` to check the metadata signature |
| `runners` | The GitHub runner for each architecture |

### Changes to the upstream spec

The Fedora spec is used unedited. Every difference is a build option:

| Release | Build options | Why |
|---|---|---|
| AL2023 | `--define "rhel 9"` | Picks the spec's RHEL 9 branch: no NIS, since AL2023 has no `libnsl2` |
| AL2023 | `--follower` rewritten to `--slave` in the scriptlets, only if `alternatives` doesn't know `--follower` | AL2023's `alternatives` predates the new name; without this the package installs without `sendmail` |
| AL2027 | `--define "rhel 10"` | Picks the spec's RHEL 10 branch: no NIS and no Berkeley DB, since AL2027 has `libnsl2` and `libdb` only in SPAL |
| both | `Version` and `Release` set to the build's | When a Postfix release is newer than the one Fedora has packaged |

The `--follower` rewrite is a workaround. [WORKAROUNDS.md](WORKAROUNDS.md) lists every workaround, where it's marked in the code, and when and how to remove it.

## Running it

### Signing keys

Each Amazon Linux release has its own key. Publish refuses to publish a release unsigned, and checks the secret key against the public key committed here before using it.

| Secret | Holds |
|---|---|
| `AL2023_SIGNING_KEY` | ASCII-armored RSA secret key, for gpg |
| `AL2023_SIGNING_PASSPHRASE` | Its passphrase |
| `AL2027_SIGNING_KEY` | ASCII-armored ML-DSA-65+Ed25519 secret key, for sq |
| `AL2027_SIGNING_PASSPHRASE` | Its passphrase |

To make the AL2027 key, on an AL2027 host or a Fedora host:

```sh
build/new-al2027-key.sh ~/al2027-key "Your Name (Amazon Linux 2027 package signing)" YasharF/postfix.AmazonLinux YasharF/dovecot.AmazonLinux
```

It writes the public key, the secret key, a random passphrase and a revocation certificate, and prints the `gh secret set` commands. Commit the public key as `RPM-GPG-KEY-yasharf-al2027`.

AL2027 has no package that makes post-quantum signatures, so signing uses `sq` from Fedora 44's `sequoia-sq` package, fetched from Fedora's build system and pinned by its SHA-256 in [`build/fetch-sq.sh`](build/fetch-sq.sh). It's unpacked, not installed. This is workaround [`sq-from-fedora`](WORKAROUNDS.md#sq-from-fedora), which says how to swap in AL2027's own `sq` once it has one.

### GitHub Pages

Serve the `gh-pages` branch, from `/`. The first Publish run creates the branch.

### Build locally

```sh
docker run --rm -v "$PWD:/w" -w /w public.ecr.aws/amazonlinux/amazonlinux:2027 \
  ./build/build.sh 3.11.8 2 rawhide
```

The arguments are the Postfix version, the RPM release, and the Fedora branch to take the spec from. RPMs land in `out/RPMS`. To build directly on an AL2027 host rather than in a container, set `POSTFIX_BUILD_WORK` to a directory outside `/var/tmp`, which AL2027 mounts `noexec`.

## License

[LICENSE](LICENSE) covers this repository's own content, under the MIT license. It doesn't cover Postfix. No Postfix source is included here, and the RPMs are Postfix's own software, each carrying its own `LICENSE` and `TLS_LICENSE`.
