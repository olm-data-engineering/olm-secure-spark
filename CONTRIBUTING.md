# Contributing to olm-secure-spark

Thanks for your interest. Please read the first section before opening a PR — the
merge model here is unusual and knowing it up front avoids wasted work.

## How this repository relates to our internal build

This repository is **a published mirror, not the build source.**

The image on Docker Hub is built by an internal Azure DevOps pipeline from an
internal repository. This repository exists so the Dockerfile and the curated jar
set are auditable by the people running the image, and so changes can be proposed
from outside.

That means:

- Pull requests here are **reviewed and accepted here**, but a maintainer then ports
  the change into the internal repository, where it is built, scanned, and released.
- A merged PR is not immediately a released image. It ships with the next internal
  build.
- Maintainers may push commits that arrive from the internal side without a
  corresponding PR. Rebase rather than merge if your branch falls behind.

Two structural differences to be aware of when your change touches the Dockerfile:

**Context layout.** The internal build assembles its Docker context with the
repository checked out under a subdirectory, so its `COPY` instructions carry a path
prefix that the version here does not.

**How the tarballs arrive.** Here, the Spark and Scala distributions are fetched at
build time and verified against pinned SHA256 checksums. Internally they are vendored in the
repository and pulled in with `COPY`. That is deliberate, not an oversight: the
internal pipeline runs under a build-time SLA, and an upstream outage during a
release window must not become a failed build. Both paths produce identical bytes —
the pinned checksums are the contract between them.

If you change either of those lines, or bump a distribution version, say so
explicitly in your PR description so the port to the internal repository is
unambiguous. A version bump must change the checksum here **and** the vendored
tarball there.

## Reporting a vulnerability

**Do not open a public issue for a security vulnerability.** Email
olmdataengineering@openlm.com with the details and give us a chance to ship a fix.

For a CVE that is already public and already reported by a scanner, a normal issue
is fine — that is not a disclosure.

## Before you open an issue

Please include:

- the exact image tag (`docker inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' <image>`)
- the architecture (`docker buildx imagetools inspect olmdataengineering/olm-secure-spark:<tag>`)
- for a scanner finding: the scanner and version, the CVE, and the **jar path** it
  points at

That last one matters more than it sounds. Most findings against this image are
libraries shaded *inside* another jar, and the fix is completely different depending
on whether the vulnerable class sits in a top-level jar or is relocated inside an
uber-jar. See the "Known accepted findings" table in the README.

## Changes to the jar set

`Packages/` is a curated set, not a dependency dump. When proposing a change:

**Keep families version-consistent.** If you bump `jackson-databind`, bump every
other jackson module with it. Two versions of the same library on one classpath
resolve by `jars/*` wildcard iteration order, which varies by host — the resulting
failures are intermittent and expensive to diagnose.

**Check whether the Dockerfile already strips it.** The strip list in stage 1 removes
the upstream copy so `Packages/` can supply a replacement. Adding a jar without a
matching strip line leaves both on the classpath.

**Confirm the jar is real.** Verify the file is a valid zip of the expected size and
that the version actually exists upstream, not just that a download returned HTTP
200. A 404 page saved to a `.jar` filename is still a file, and it will pass a naive
"does it exist" check while breaking the runtime.

**Do not commit the distribution tarballs.** `.gitignore` excludes `*.tgz` for a
reason — the Spark tarball is 434.9 MB and GitHub rejects files over 100 MB. The
Dockerfile fetches them for you.

## Testing your change

At minimum:

```bash
docker build -t olm-secure-spark:test .

# the runtime actually starts
docker run --rm olm-secure-spark:test spark-submit --version

# no duplicate versions of anything you touched
docker run --rm --entrypoint sh olm-secure-spark:test -c "ls /opt/spark/jars/ | sort"

# scan it
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
  aquasec/trivy:latest image --severity HIGH,CRITICAL olm-secure-spark:test
```

A PR that changes the jar set should say what the Trivy count was before and after.

## Commit messages

Use the prefix convention: `FIX:`, `FEAT:`, `MOD:`, `DOC:`. Reference a CVE ID where
one applies.

## Code of conduct

Be decent to each other. Reports to olmdataengineering@openlm.com.
