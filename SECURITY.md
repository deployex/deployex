# Security

## Release signing

Every tag published through `releases.yaml` (and the pre-main builds in `testing-release.yaml`) produces a `checksum.txt` listing the SHA-256 hash of each `deployex-*.tar.gz` tarball and of `deployex.sh`.
That file is signed once with an Ed25519 key, and the signature is uploaded next to it as `checksum.txt.sig`.
Signing the whole `checksum.txt` covers every artifact's hash and filename: swapping or renaming any entry breaks the signature, without needing a separate `.sig` per artifact.

`devops/installer/deployex.sh` carries the matching public key pinned in the `DEPLOYEX_RELEASE_PUBLIC_KEY` constant.
Before using a downloaded `checksum.txt` to verify a release tarball, it downloads `checksum.txt.sig` and verifies it with that pinned key using `openssl pkeyutl -verify -rawin` (OpenSSL 3.0+).
Verification failure is a hard stop for `--install`, `--update` and the download path of `--hot-upgrade` - there is no flag to skip it.
A `--hot-upgrade --release-path <path>` with a local tarball is unaffected: nothing is downloaded, so there is nothing to verify.

### Where the public key comes from

A signature is worth what the key it is checked with is worth.
A key downloaded from the same place as the files it verifies proves nothing: whoever can replace the files replaces the key with them.

The key to trust is the one committed at `devops/installer/release-signing-key.pub`, on the `main` branch of the repository, which is protected and reviewed.
Copy it once into your own infrastructure code, and verify with that copy from then on.
The Terraform templates of the guides do this: they write it to `/home/root/deployex-release-key.pub` from the template you keep in your repository.

Its fingerprint, to compare a copy with another one:

```bash
openssl pkey -pubin -in release-signing-key.pub -outform DER | sha256sum
```

The same key is pinned in `devops/installer/deployex.sh` (`DEPLOYEX_RELEASE_PUBLIC_KEY`), which is what an installer that is already on a host verifies with.
It is also an asset of every GitHub release, for convenience only: do not verify a release with the key found in that release.

### The first installer on a host

`deployex.sh` runs as root, and it carries the key it verifies with.
A script fetched with `wget` and run as it comes is whatever the release channel serves, with whatever key it carries.
So the first installer is verified before it runs, with your copy of the key:

```bash
V=<version>
BASE=https://github.com/deployex/deployex/releases/download/$V
curl -LO $BASE/deployex.sh -LO $BASE/checksum.txt -LO $BASE/checksum.txt.sig

# checksum.txt comes from the holder of the release key
openssl pkeyutl -verify -pubin -inkey release-signing-key.pub \
  -rawin -in checksum.txt -sigfile checksum.txt.sig

# and the installer is the one checksum.txt lists
grep ' deployex.sh$' checksum.txt | sha256sum -c -

chmod +x deployex.sh && ./deployex.sh --install
```

`Signature Verified Successfully` means `checksum.txt`, and therefore every hash it lists, came from the holder of the private key, not just from whoever controlled the release upload.
`deployex.sh: OK` means the script is the one that was signed.
Both are needed, in that order.

The Terraform templates of the guides run these steps in cloud-init before `--install`, and stop if either fails.

### Every later installer

An installer that was verified does not need the key from anywhere else to accept the next one:

```bash
./deployex.sh --self-update --set-version <version>
```

It downloads `deployex.sh`, `checksum.txt` and `checksum.txt.sig` of that version, verifies `checksum.txt` with the key it pins and the new script against the hash listed for it, and only then takes its place.
Each installer is verified by the one before it, back to the first, which was verified by hand.

Do not replace the script on a host with a plain `wget`: that drops the chain and trusts the release channel again.
An installer from before `--self-update` existed is replaced once with the steps of the first installer above.

### What this does not protect

- A script that is piped into a shell, or run without the steps above. Nothing in the script can help there, it is the script that would be replaced.
- An older release that is served in place of a newer one. Each release is signed, and nothing in the signed file says which version it is, so a valid old release still verifies.
- A release built from a repository that was itself taken over. The signature says the release workflow produced the files, not that the code is good.

### Key custody and rotation

The private key is stored only as the `RELEASE_SIGNING_KEY` GitHub Actions secret, scoped to the `createRelease` job in `releases.yaml` and the `upload_aws` job in `testing-release.yaml` - not to the per-OTP/arch matrix jobs that build the tarballs.

This is a single long-lived keypair for now; there is no automated rotation.
To rotate it (e.g. after a suspected compromise):

1. Generate a new pair: `openssl genpkey -algorithm Ed25519 -out release-signing-key.pem && openssl pkey -in release-signing-key.pem -pubout -out release-signing-key.pub`
2. Commit the new `release-signing-key.pub`, and update every copy of it to match: `DEPLOYEX_RELEASE_PUBLIC_KEY` in `devops/installer/deployex.sh`, and the `/home/root/deployex-release-key.pub` entry of each `cloud-config.tpl` under `guides/docs`. A test fails while one of them differs.
3. Replace the GitHub Actions secret `RELEASE_SIGNING_KEY` with the new private key, and cut a release. It and every release after it are signed with the new key.
4. Replace the installer on every host by hand, with the steps of the first installer above and the new key. An installer verifies with the one key it pins, so the one on a host refuses every release signed with the new key, `--self-update` included: a rotation breaks the chain, and each host starts a new one. Plan the rotation around that.

### Scope

This covers DeployEx's own release artifacts only: the release tarballs and the installer script.
Verifying needs OpenSSL 3.0 or later, for `pkeyutl -rawin`. Ubuntu 24.04 has it.
It does not cover:

- The multi-arch Docker image `releases.yaml` pushes to `ghcr.io/deployex/deployex` - signed separately, see "Image signing" below.
- Releases of applications DeployEx deploys, downloaded through `Deployer.Release.Adapter` (S3, GCS, Azure Storage, local file) - those come from each application's own build pipeline, with no shared key, and are a separate concern.

## Image signing

The multi-arch image `releases.yaml` pushes to `ghcr.io/deployex/deployex` is signed with [cosign](https://docs.sigstore.dev/), keyless: the signing certificate comes from GitHub's own OIDC token through Sigstore's Fulcio, tied to this exact repository and workflow, with a public record in Rekor.
There is no private key here: nothing for DeployEx to generate, hold as a secret, or rotate.

`dockerManifest` signs the digest of the multi-arch manifest it creates, not each per-arch image on its own.
The manifest's digest already covers the per-arch digests it lists, so a tag, or a pull that resolves through it to one architecture, is covered by the same signature.

Verify an image by its digest, and deploy that same digest:

```bash
IMAGE=ghcr.io/deployex/deployex
DIGEST=$(docker buildx imagetools inspect "$IMAGE:<version>" --format '{{json .}}' | jq -r '.manifest.digest')

cosign verify "$IMAGE@$DIGEST" \
  --certificate-identity-regexp '^https://github\.com/deployex/deployex/\.github/workflows/releases\.yaml@refs/tags/.+$' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com

# then run "$IMAGE@$DIGEST", not "$IMAGE:<version>"
```

The identity is anchored to `refs/tags/`: releases only run on a tag push, so a certificate issued to a run of this workflow from a branch is refused.
For one release, `--certificate-identity` with the full value ending in `@refs/tags/<version>` is stricter still.
The image is signed with cosign 3; verify with cosign 3 or later.

A tag can be moved to a different, unsigned image after the fact.
Verifying `"$IMAGE:<version>"` and then pulling the tag again leaves a gap between the two; verifying a digest and running that digest does not.
On Kubernetes, an admission policy (Kyverno, or the Sigstore policy controller) can run the same check on every pod, with the same identity and issuer.

A successful verification means Fulcio issued the signing certificate to a run of this workflow, in this repository, on a tag, and Rekor recorded it publicly.
It does not mean the code the image was built from is good.

`releases.yaml` runs this same verification right after signing, and the GitHub release is only published once it passes.

`testing-release.yaml` does not build or push a Docker image, so there is nothing there to sign yet.

## Reporting a vulnerability

Open a [security advisory](https://github.com/deployex/deployex/security/advisories/new) on the repository rather than a public issue.
