# olm-secure-spark

A hardened, offline-built Apache Spark 4.0.5 base image, published by the OpenLM
Data Engineering team.

It exists so Spark workloads — ours and our customers' — start from a base whose
third-party jar set has been deliberately curated rather than inherited. Vulnerable
jars shipped in the upstream Spark distribution are stripped and replaced with
version-consistent, patched equivalents.

```
Spark    4.0.5
Scala    2.13.16
Java     OpenJDK 17
Hadoop   3.4.3 (shaded client pair; -without-hadoop distribution + explicit SPARK_DIST_CLASSPATH)
Base     alpine:3.24
```

## Using the image

```bash
docker pull olmdataengineering/olm-secure-spark:4.0.5
docker run --rm olmdataengineering/olm-secure-spark:4.0.5 spark-submit --version
```

The image is multi-arch (`linux/amd64`, `linux/arm64`). `tini` is the entrypoint,
so it is safe to fork background processes inside a container without accumulating
zombies.

`SPARK_HOME` is `/opt/spark`. Permissions are OpenShift-friendly: `/opt` and `/tmp`
are group-0 writable and `/etc/passwd` is group-writable, so the image runs correctly
under an arbitrary injected UID.

## What is hardened

The build strips jars from the upstream distribution and replaces them from
`Packages/`, a curated set held in version control:

| Component | Shipped version |
|---|---|
| netty (all modules) | 4.1.141.Final (tcnative 2.0.86.Final) |
| jackson (core, databind, annotations, yaml, jsr310, scala) | 2.18.12 |
| log4j (api, core, 1.2-api, layout-template-json, slf4j2-impl) | 2.25.6 |
| jline | 3.30.17 |
| postgresql | 42.7.15 |
| kafka-clients | 3.9.2 |
| commons-configuration2 | 2.15.1 |
| hadoop-client-api / hadoop-client-runtime | 3.4.3 |
| lz4-java | 1.15.0 (`at.yawk.lz4`) |
| snappy-java | 1.1.10.12 |
| parquet-jackson | 1.18.2 |
| mssql-jdbc | 13.6.3.jre11 |
| zookeeper | 3.9.7 |
| slf4j-api | 2.0.20 |

Three details worth knowing:

**Version consistency is enforced by stripping whole families.** Where Spark ships a
full set — jackson's six modules, log4j's five — the Dockerfile removes all of them
and lets `Packages/` supply one coherent version. Leaving one behind puts two copies
of a library on the classpath, and which one wins depends on `jars/*` wildcard
iteration order, which varies by host.

**JLine stays on 3.x, with the Telnet server removed.** jline 4.x breaks the Scala
2.13 REPL, so the image ships 3.30.17, which carries the 3.x fixes for
CVE-2026-56740/56741 and CVE-2026-77420..77423. The `jline-remote-telnet` module — a
Telnet *server* that neither Spark nor the Scala REPL ever starts — is additionally
deleted from the jar as defence in depth.

**The build asserts the runtime actually starts.** Because this image is assembled by
*deleting* jars, its most likely defect is a missing class — and a missing jar has no
CVE, so no scanner will ever report one. The final stage compiles and runs a probe
that loads `org.slf4j.Logger`, loads the lz4 codec, and *constructs* a Hadoop
`Configuration` (which parses `core-default.xml`, exercising the shaded XML parser),
then requires `spark-submit --version` to report Spark 4.0.5 on Scala 2.13. A
classpath mistake fails the build instead of a job in your cluster.

## Known accepted findings

This image is scanned with Trivy on every build. It currently reports **17 HIGH, 0
CRITICAL** (Trivy DB as of 2026-12-02). Every one is a library shaded *inside* an
upstream uber-jar — none can be fixed by swapping a jar in `Packages/`:

| Count | Shaded inside | Libraries |
|---|---|---|
| 13 | `hadoop-client-runtime-3.4.3.jar` | jackson-core 2.12.7 (×3), jackson-databind 2.12.7.1 (×4), jline-builtins 3.9.0 (×2), jline-remote-telnet 3.9.0 (×2), jetty-http 9.4.57, guava 33.4.8 |
| 2 | `spark-core_2.13-4.0.5.jar` | jetty-http 11.0.24, jetty-security 11.0.24 |
| 1 | `spark-connect_2.13-4.0.5.jar` | guava 33.4.0 (CVE-2026-102554) |
| 1 | `spark-network-common_2.13-4.0.5.jar` | guava 33.4.0 (CVE-2026-102554) |

The directly-shipped jars (jackson, netty, log4j, jline, lz4, snappy, parquet-jackson)
are all clean; the entries above are Hadoop's and Spark's own relocated copies.
Hadoop is on 3.4.3, the newest 3.4.x. Hadoop 3.5.0 was evaluated and does not help:
its client-runtime still shades vulnerable jackson (2.18.6), jetty, jline 3.9.0 and
guava. Spark 4.0.5, the newest 4.0.x, still shades Jetty 11.0.24 and Guava 33.4.0.
The remainder clear when upstream ships a Hadoop client that refreshes its shaded
dependencies and a Spark 4.0.x release bumping Jetty and Guava.

## Building locally

```bash
docker build -t olmdataengineering/olm-secure-spark:4.0.5 .
```

That is the whole procedure. The Spark and Scala distribution tarballs are not
committed — `spark-4.0.5-bin-without-hadoop.tgz` is ~435 MB, over GitHub's hard
100 MB per-file limit — so the Dockerfile pulls them at build time and verifies
each against a pinned SHA256 (Scala via `ADD --checksum`, Spark via `curl` +
`sha256sum -c`, trying the fast `dlcdn.apache.org` CDN before the throttled
`archive.apache.org`). The build fails loudly on a mismatch. Expect the first build to
download ~456 MB; subsequent builds hit the layer cache.

Requires BuildKit (the Dockerfile declares `# syntax=docker/dockerfile:1.7`).

## Contributing

Issues and pull requests are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md). Note
that this repository is a published mirror of an internal build; accepted changes are
ported into the internal pipeline by a maintainer rather than merged directly.

## License

Apache License 2.0 — see [LICENSE](LICENSE) and [NOTICE](NOTICE).
