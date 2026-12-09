# Security

## Release signing

Every tag published through `releases.yaml` (and the pre-main builds in `testing-release.yaml`) produces a `checksum.txt` listing the SHA-256 hash of each `deployex-*.tar.gz` tarball and of `deployex.sh`.
That file is signed once with an Ed25519 key, and the signature is uploaded next to it as `checksum.txt.sig`.
Signing the whole `checksum.txt` covers every artifact's hash and filename: swapping or renaming any entry breaks the signature, without needing a separate `.sig` per artifact.

`devops/installer/deployex.sh` carries the matching public key pinned in the `DEPLOYEX_RELEASE_PUBLIC_KEY` constant.
Before using a downloaded `checksum.txt` to verify a release tarball, it downloads `checksum.txt.sig` and verifies it with that pinned key using `openssl pkeyutl -verify -rawin` (OpenSSL 3.0+).
Verification failure is a hard stop for `--install`, `--update` and the download path of `--hot-upgrade` - there is no flag to skip it.
A `--hot-upgrade --release-path <path>` with a local tarball is unaffected: nothing is downloaded, so there is nothing to verify.

The public key is published in three places, so it can be cross-checked independently of the installer script:

- Pinned in `devops/installer/deployex.sh` (`DEPLOYEX_RELEASE_PUBLIC_KEY`)
- Committed at `devops/installer/release-signing-key.pub`
- Uploaded as its own asset on every GitHub release

### Verifying a download by hand

```bash
curl -LO https://github.com/deployex/deployex/releases/download/<version>/checksum.txt
curl -LO https://github.com/deployex/deployex/releases/download/<version>/checksum.txt.sig
curl -LO https://github.com/deployex/deployex/releases/download/<version>/release-signing-key.pub

openssl pkeyutl -verify -pubin -inkey release-signing-key.pub \
  -rawin -in checksum.txt -sigfile checksum.txt.sig
```

`Signature Verified Successfully` means `checksum.txt` - and therefore every hash it lists - came from the holder of the private key, not just from whoever controlled the release upload.

### Key custody and rotation

The private key is stored only as the `RELEASE_SIGNING_KEY` GitHub Actions secret, scoped to the `createRelease` job in `releases.yaml` and the `upload_aws` job in `testing-release.yaml` - not to the per-OTP/arch matrix jobs that build the tarballs.

This is a single long-lived keypair for now; there is no automated rotation.
To rotate it (e.g. after a suspected compromise):

1. Generate a new pair: `openssl genpkey -algorithm Ed25519 -out release-signing-key.pem && openssl pkey -in release-signing-key.pem -pubout -out release-signing-key.pub`
2. Replace the GitHub Actions secret `RELEASE_SIGNING_KEY` with the new private key.
3. Commit the new `release-signing-key.pub` and update `DEPLOYEX_RELEASE_PUBLIC_KEY` in `devops/installer/deployex.sh` to match.
4. Cut a release. Installs still running the old `deployex.sh` will keep validating against the old pinned key until they update to the one that carries the new key - plan the rotation around that.

### Scope

This covers DeployEx's own release artifacts only: the release tarballs and the installer script.
It does not cover:

- The multi-arch Docker image `releases.yaml` pushes to `ghcr.io/deployex/deployex` (unsigned).
- Releases of applications DeployEx deploys, downloaded through `Deployer.Release.Adapter` (S3, GCS, Azure Storage, local file) - those come from each application's own build pipeline, with no shared key, and are a separate concern.

## Reporting a vulnerability

Open a [security advisory](https://github.com/deployex/deployex/security/advisories/new) on the repository rather than a public issue.
