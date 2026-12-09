# Workarounds

Each workaround is marked in the code with `WORKAROUND(<id>)`, and a block ends with `END WORKAROUND(<id>)`. To find every place one lives:

```sh
git grep -n 'WORKAROUND(sq-from-fedora)'
```

| ID | Applies to | What | Remove when |
|---|---|---|---|
| [`sq-from-fedora`](#sq-from-fedora) | AL2027 signing | Signs with `sq` unpacked from Fedora 44's package | AL2027 or its SPAL repository ships `sequoia-sq` |
| [`al2027-repo-gpgcheck-off`](#al2027-repo-gpgcheck-off) | AL2027 consumers | `.repo` files don't ask `dnf` to check the metadata signature | AL2027's `librepo` checks post-quantum signatures |
| [`al2023-alternatives-follower`](#al2023-alternatives-follower) | AL2023 builds | Rewrites `--follower` to `--slave` in Fedora's scriptlets | AL2023 is no longer built |

These are not workarounds, and stay: `--define "rhel 9"` and `--define "rhel 10"` pick the RHEL branch of Fedora's spec that matches each Amazon Linux release (see the README), and `build.sh` setting the spec's `Version` and `Release` is how a release Fedora hasn't packaged yet gets built.

## sq-from-fedora

**Why.** AL2027's `rpm` checks post-quantum (OpenPGP v6) signatures, but AL2027 has no package that makes them: its `gpg` can't read v6 keys, and it has no `sq`. So signing uses `sq` from Fedora 44's `sequoia-sq` package, fetched from Fedora's build system, checked against a pinned SHA-256, and unpacked without installing.

**Where.**

| File | What |
|---|---|
| `build/fetch-sq.sh` | The whole file: fetches and unpacks Fedora's `sq` |
| `build/sign.sh` | The marked block in the `sq)` case |
| `build/new-al2027-key.sh` | The marked block, and the `rm -rf "$OUT/.sq"` line |
| `README.md` | The paragraph about `sq` under *Signing keys* |

**Remove when** `dnf list sequoia-sq` finds it on AL2027, in the core or SPAL repository, at a version that makes RFC 9580 keys with `--profile rfc9580 --cipher-suite mldsa65-ed25519`.

**Swap it out.**

1. In `build/sign.sh`, replace the marked block with:
   ```sh
   dnf -y install sequoia-sq
   SQ=sq
   ```
   If it's in SPAL, `dnf -y install spal-release` first.
2. In `build/new-al2027-key.sh`, replace the marked block with `SQ=${SQ:-sq}`, and delete the `rm -rf "$OUT/.sq"` line.
3. Delete `build/fetch-sq.sh`.
4. Update the README paragraph.
5. Run Publish against a Build run, or wait for the next release, and check the AL2027 packages still verify.

Keep this in the other repository too: [dovecot.AmazonLinux](https://github.com/YasharF/dovecot.AmazonLinux) has the same files.

## al2027-repo-gpgcheck-off

**Why.** AL2027's `dnf` checks post-quantum signatures on packages, but its `librepo` can't check a post-quantum signature on the repository metadata ([librepo#433](https://github.com/rpm-software-management/librepo/issues/433)). With `repo_gpgcheck=1`, `dnf` would refuse the repository.

**Where.** `policy.json`, `distros.al2027.repo_gpgcheck` is `0`. Publish writes it into each AL2027 `.repo` file. The metadata is signed anyway, so nothing else changes.

**Remove when** AL2027's `librepo` includes the fix for librepo#433: a `.repo` file with `repo_gpgcheck=1` and the AL2027 key installs from the published repository.

**Swap it out.**

1. Set `distros.al2027.repo_gpgcheck` to `1` in `policy.json`.
2. The `.repo` files are rewritten on the next publish for AL2027. Hosts keep the copy they downloaded until they fetch it again, so tell users to re-download it.
3. Update the *Signing* table in the README.

`verify/repo-install.sh` needs no change: it checks the metadata signature itself where `gpg` can read the key, and otherwise relies on `dnf`'s own check during the install.

Keep this in the other repository too.

## al2023-alternatives-follower

**Why.** Fedora's `%post` registers the `sendmail`, `mailq`, `newaliases` and `rmail` links with `alternatives --follower`. AL2023's `alternatives` only knows the older name, `--slave`, for the same option. Left alone, the scriptlet fails, `rpm` only warns, and the package installs without those commands.

**Where.** The marked block in `build/build.sh`. It only rewrites when the build host's `alternatives` lacks `--follower`, so it's already a no-op on AL2027.

**Remove when** AL2023 is no longer built (`distros.al2023.build` is `false` in `policy.json`).

**Swap it out.** Delete the marked block.
