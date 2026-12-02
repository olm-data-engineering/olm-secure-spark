# syntax=docker/dockerfile:1.7

# =========================================================
# Stage 1 — offline fetch & strip Spark/Scala
# =========================================================
FROM alpine:3.24 AS prepare

ARG SPARK_VERSION=4.0.5
ARG SPARK_SHA256=6c0fa122437d1c07fad2ed57fd56279179db5e619f95726a774c9c4102a02cb8
ARG SCALA_VERSION=2.13.16

RUN apk add --no-cache tar curl

# ----- Fetch distribution tarballs -----
# Downloaded at build time and verified against a pinned SHA256.
# They are deliberately not committed here: spark-4.0.5-bin-without-hadoop.tgz is
# ~435 MB, over GitHub's hard 100 MB per-file limit.
#
# NOTE — this differs from the internal build, which COPYs vendored tarballs held
# in its own repository. That is deliberate: the internal pipeline runs under a
# build-time SLA, and an upstream outage during a release window must not turn into
# a failed build. Both paths produce the same bytes — the checksums below are the
# contract between them. If you change a version here, change it there too.
#
# Scala is fetched from the scala/scala GitHub release: downloads.lightbend.com now
# answers 403, which surfaced as a checksum mismatch. The GitHub asset is
# byte-identical — same SHA256 as the Lightbend copy.
#
# ADD does not auto-extract remote archives, so the tar steps below still apply.
ADD --checksum=sha256:937f743be315302caad15be99ab1ca425ff7e63f15ef5790db6c81bb49543256 \
    https://github.com/scala/scala/releases/download/v${SCALA_VERSION}/scala-${SCALA_VERSION}.tgz /tmp/

# Spark: try the Apache CDN first, fall back to archive.apache.org.
# archive.apache.org is heavily throttled (~100 KB/s, an hour+ for this tarball,
# and worse from shared CI runner IPs). dlcdn.apache.org is fast but only carries
# *current* releases, so once a newer 4.0.x ships this version moves to the archive
# alone — hence the fallback. ADD takes a single URL, so this uses curl and checks
# the pinned SHA256 itself; a mismatch from either source fails the build.
RUN set -eu; \
    f="spark-${SPARK_VERSION}-bin-without-hadoop.tgz"; \
    for base in https://dlcdn.apache.org/spark https://archive.apache.org/dist/spark; do \
        echo "fetching ${base}/spark-${SPARK_VERSION}/${f}"; \
        if curl -fsSL --retry 3 --connect-timeout 30 -o "/tmp/${f}" \
               "${base}/spark-${SPARK_VERSION}/${f}" \
           && echo "${SPARK_SHA256}  /tmp/${f}" | sha256sum -c -; then \
            exit 0; \
        fi; \
        rm -f "/tmp/${f}"; \
    done; \
    echo "FATAL: could not fetch ${f} with sha256 ${SPARK_SHA256}"; exit 1

# ----- Extract Scala -----
RUN tar -xzf /tmp/scala-${SCALA_VERSION}.tgz -C /opt \
    && mv /opt/scala-${SCALA_VERSION} /opt/scala \
    && rm -f /tmp/scala-${SCALA_VERSION}.tgz

# ----- Extract Spark -----
RUN tar -xzf /tmp/spark-${SPARK_VERSION}-bin-without-hadoop.tgz -C /opt \
    && mv /opt/spark-${SPARK_VERSION}-bin-without-hadoop /opt/spark \
    && rm -f /tmp/spark-${SPARK_VERSION}-bin-without-hadoop.tgz

# ----- Runtime dirs -----
RUN mkdir -p \
        /opt/spark/work-dir \
        /opt/spark/logs \
        /opt/spark/chkdir \
        /opt/spark/conf \
        /opt/spark/scripts \
        /tmp/.ivy

# ----- Strip docs, examples, and vulnerable jars -----
RUN find /opt -name "*.md"  -delete \
    && find /opt -name "*.txt" -delete \
    && find /opt -name "examples" -type d -exec rm -rf {} + 2>/dev/null || true \
    \
    # ---- CRITICAL / HIGH ----
    && rm -f /opt/spark/jars/connect-repl/spark-connect-client-jvm_2.13-*.jar \
    && rm -f /opt/spark/jars/*mssql-jdbc*.jar \
    && rm -f /opt/spark/jars/mssql-jdbc-*.jar \
    && rm -f /opt/spark/jars/mssql-jdbc-*.*.*.jre11.jar \
    && rm -f /opt/spark/jars/jersey-client-*.jar \
    && rm -f /opt/spark/jars/aircompressor-*.jar \
    && rm -f /opt/spark/jars/netty-*.jar \
    && rm -f /opt/spark/yarn/spark-*-yarn-shuffle.jar \
    && find /opt/spark -name "*mssql-jdbc*" -delete \
    # lz4-java: the distribution ships 1.8.0 (CVE-2025-12183, CVE-2025-66566,
    # CVE-2026-106451, ...). Packages/ supplies 1.15.0 in its place.
    #
    # READ THIS BEFORE TOUCHING IT. lz4-java changed Maven coordinates at 1.8.1:
    # org.lz4:lz4-java:1.8.1 publishes ONLY a relocation POM, no jar, pointing at
    # groupId at.yawk.lz4. Fetching the jar from the old coordinates returns a 404,
    # and a previous attempt saved that 404 HTML page as "lz4-java-1.8.1.jar" —
    # 570 bytes, not a zip. The image then had no lz4 codec at all while appearing
    # to have one, and spark.io.compression.codec defaults to lz4, so shuffle and
    # broadcast compression were broken on a default configuration.
    #
    # The jar in Packages/ is the real artifact from at.yawk.lz4:lz4-java (1.15.0).
    # It still exposes net.jpountz.lz4.*, so it is a drop-in. The runtime guard at
    # the end of this file asserts LZ4Factory loads; do not remove that assertion.
    && rm -f /opt/spark/jars/lz4-java-*.jar \
    # snappy-java: the distribution ships 1.1.10.7 (CVE-2026-93451,
    # CVE-2026-108106). Packages/ supplies 1.1.10.12.
    && rm -f /opt/spark/jars/snappy-java-*.jar \
    \
    # ---- MEDIUM / SAFE PATCH REPLACEMENTS ----
    && rm -f /opt/spark/jars/vertx-core-*.jar \
    && rm -f /opt/spark/jars/commons-lang3-*.jar \
    && rm -f /opt/spark/jars/commons-configuration2-*.jar \
    && rm -f /opt/spark/jars/commons-pool2-*.jar \
    && rm -f /opt/spark/jars/re2j-*.jar \
    && rm -f /opt/spark/jars/kafka-clients-*.jar \
    # log4j: strip the whole 2.24.3 set (api, core, 1.2-api, layout-template-json,
    # slf4j2-impl); Packages/ supplies a version-consistent 2.25.6 set.
    && rm -f /opt/spark/jars/log4j-*.jar \
    && rm -f /opt/spark/jars/zookeeper-*.jar \
    && rm -f /opt/spark/jars/jetty-http-*.jar \
    && rm -f /opt/spark/jars/jackson-core-*.jar \
    && rm -f /opt/spark/jars/parquet-jackson-*.jar \
    \
    # ---- Jackson (Spark bundles a full 2.18.6 set; replaced by 2.18.12 from Packages) ----
    # jackson-core-*.jar already removed above; strip the remaining bundled modules
    # so the version-consistent 2.18.12 set from Packages/ is the only one on the classpath.
    && rm -f /opt/spark/jars/jackson-databind-*.jar \
    && rm -f /opt/spark/jars/jackson-annotations-*.jar \
    && rm -f /opt/spark/jars/jackson-dataformat-yaml-*.jar \
    && rm -f /opt/spark/jars/jackson-datatype-jsr310-*.jar \
    && rm -f /opt/spark/jars/jackson-module-scala_*.jar \
    \
    # ---- JLine (CVE-2026-56740/56741, CVE-2026-77420..77423; replaced by 3.30.17 from Packages) ----
    # Present in both the Spark distribution (jline-*-jdk8.jar) and Scala (/opt/scala/lib).
    && rm -f /opt/spark/jars/jline-*.jar \
    && rm -f /opt/scala/lib/jline-*.jar \
    \
    # ---- Legacy / unused ----
    && rm -f /opt/spark/jars/gson-*.jar \
    && rm -f /opt/spark/jars/jackson-mapper-asl-*.jar \
    && rm -f /opt/spark/jars/derby-*.jar \
    && rm -f /opt/spark/jars/ivy-*.jar \
    && rm -f /opt/spark/jars/libthrift-*.jar \
    && rm -f /opt/spark/jars/xz-*.jar \
    && rm -f /opt/spark/examples/jars/*.jar

# =========================================================
# Stage 2 — final runtime image
# =========================================================
FROM alpine:3.24

LABEL org.opencontainers.image.title="spark-base"
LABEL org.opencontainers.image.version="4.0.5"
LABEL org.opencontainers.image.description="Offline-built Spark 4.0 base image"

# ---------------------------------------------------------
# Versions & environment
# ---------------------------------------------------------
ENV JAVA_VERSION=17 \
    SPARK_VERSION=4.0.5 \
    SCALA_VERSION=2.13.16 \
    HADOOP_VERSION=3.4.3 \
    JAVA_HOME=/usr/lib/jvm/java-17-openjdk \
    SPARK_HOME=/opt/spark \
    SCALA_HOME=/opt/scala \
    HADOOP_CONF_DIR=/opt/spark/conf \
    HOME=/tmp

ENV PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$JAVA_HOME/bin:$SPARK_HOME/bin:$SPARK_HOME/sbin:$SCALA_HOME/bin"

# The shaded Hadoop client pair, and only that pair.
#
# hadoop-client-api supplies the unshaded org.apache.hadoop.* API; hadoop-client-runtime
# supplies its dependencies relocated under org.apache.hadoop.shaded.*. They are designed
# to be used together and are the supported way to put a Hadoop client on a classpath.
#
# This previously listed hadoop-common, hadoop-hdfs-client, hadoop-yarn-api and
# hadoop-yarn-client alongside hadoop-client-api. That mixed two Hadoop lineages —
# the shaded client jar and the unshaded component jars — which duplicates
# org.apache.hadoop classes, and it omitted hadoop-client-runtime entirely. The result
# was that constructing a Hadoop Configuration died with
#   NoClassDefFoundError: org/apache/hadoop/shaded/com/ctc/wstx/io/InputBootstrapper
# (the shaded Woodstox XML parser needed to parse core-default.xml), while
# `spark-submit --version` still passed because it short-circuits before
# SparkHadoopUtil.newConfiguration. Every real spark-submit failed; every smoke test
# based on --version reported success. Do not re-add the unshaded component jars.
ENV SPARK_DIST_CLASSPATH="/opt/spark/jars/hadoop-client-api-3.4.3.jar:/opt/spark/jars/hadoop-client-runtime-3.4.3.jar"

# ---------------------------------------------------------
# OS + Java
# ---------------------------------------------------------
RUN apk update && apk upgrade --no-cache \
    && apk add --no-cache \
        bash \
        curl \
        tini \
        ca-certificates \
        procps \
        jq \
        gettext \
        nss_wrapper \
        dos2unix \
        openjdk17-jdk \
        gcompat \
        libc6-compat \
    && update-ca-certificates

# ---------------------------------------------------------
# Pull in pre-stripped Spark + Scala from the builder stage
# ---------------------------------------------------------
COPY --from=prepare /opt/spark /opt/spark
COPY --from=prepare /opt/scala /opt/scala
COPY --from=prepare /tmp/.ivy /tmp/.ivy

# ---------------------------------------------------------
# Non-vulnerable packages (Kafka, MSSQL, etc.)
# ---------------------------------------------------------
COPY Packages/ ${SPARK_HOME}/jars/

# ---------------------------------------------------------
# Restore a patched JLine for the Scala REPL / spark-shell
# (the vulnerable jline-3.27.1.jar was stripped from /opt/scala/lib)
# ---------------------------------------------------------
COPY Packages/jline-3.30.17.jar ${SCALA_HOME}/lib/

# ---------------------------------------------------------
# Strip the unused JLine Telnet server module (CVE-2026-56740 / CVE-2026-56741).
# Upstream 3.30.x now carries fixes for these, and 3.30.15+ also fixes
# CVE-2026-77420..77423 (jline-builtins / jline-reader). The jline-remote-telnet
# module (org/jline/builtins/telnet/*) is a Telnet *server* that Spark and the
# Scala REPL never start, so we keep removing its classes and Maven metadata from
# both jline copies as defence in depth, staying on the Scala-2.13-compatible
# 3.30.17 (jline 4.x is a major-version break for the 2.13.16 REPL). zip is added
# and removed in the same layer so it does not persist in the final image.
# ---------------------------------------------------------
RUN apk add --no-cache zip \
    && for j in ${SPARK_HOME}/jars/jline-*.jar ${SCALA_HOME}/lib/jline-*.jar; do \
         zip -q -d "$j" 'org/jline/builtins/telnet/*' \
             'META-INF/maven/org.jline/jline-remote-telnet/*' || true; \
       done \
    && apk del zip

# ---------------------------------------------------------
# Spark env configuration
# ---------------------------------------------------------
RUN printf '#!/usr/bin/env bash\nexport SPARK_DIST_CLASSPATH=%s\n' \
        "${SPARK_DIST_CLASSPATH}" > /opt/spark/conf/spark-env.sh

# ---------------------------------------------------------
# Assert the runtime can actually start
# ---------------------------------------------------------
# This image is assembled by deleting jars from the upstream distribution and
# substituting replacements. That is a subtractive process, and the failure mode
# is a missing class at runtime — which no vulnerability scanner will ever report,
# because a jar that is absent has no CVE. This step turns that class of mistake
# into a failed build instead of a crash in a user's cluster.
#
# It caught a real one: the -without-hadoop distribution ships no slf4j-api (it
# normally arrives on Hadoop's classpath), and SPARK_DIST_CLASSPATH here names only
# five hadoop jars, none of which provide org.slf4j.Logger. Every spark-submit in
# this image failed with NoClassDefFoundError before slf4j-api-2.0.16.jar was added
# to Packages/.
#
# Two things this does that a naive check does not:
#
#   - It *instantiates* Hadoop's Configuration rather than just Class.forName'ing
#     it. Loading the class proves nothing; only constructing it parses
#     core-default.xml, which is what pulls in the XML parser.
#   - It builds the classpath with the /opt/spark/jars/* wildcard, exactly as the
#     Spark launcher does, instead of an alphabetical `ls`. When two jars supply
#     the same class the winner depends on directory iteration order, so an
#     explicitly-ordered classpath can resolve a different copy than the runtime
#     and the check passes while the container still dies.
#
# spark-submit --version alone is not sufficient either: it short-circuits before
# SparkHadoopUtil.newConfiguration, so it can succeed on an image where every real
# submit fails. Both checks are kept.
#
# This is a guard, not a fix. If it fires, the strip list or Packages/ is wrong.
RUN set -eux; \
    printf 'public class CpCheck{public static void main(String[] a) throws Exception{\n' > /tmp/CpCheck.java; \
    printf '  Class.forName("org.slf4j.Logger"); System.out.println("ok: org.slf4j.Logger");\n' >> /tmp/CpCheck.java; \
    printf '  Class.forName("net.jpountz.lz4.LZ4Factory"); System.out.println("ok: lz4 codec (spark.io.compression.codec default)");\n' >> /tmp/CpCheck.java; \
    printf '  Object c = Class.forName("org.apache.hadoop.conf.Configuration").getDeclaredConstructor().newInstance();\n' >> /tmp/CpCheck.java; \
    printf '  c.getClass().getMethod("get", String.class).invoke(c, "fs.defaultFS");\n' >> /tmp/CpCheck.java; \
    printf '  System.out.println("ok: hadoop Configuration constructed + core-default.xml parsed");\n' >> /tmp/CpCheck.java; \
    printf '}}\n' >> /tmp/CpCheck.java; \
    javac -d /tmp -cp "/opt/spark/jars/*" /tmp/CpCheck.java; \
    java -cp "/tmp:/opt/spark/jars/*:${SPARK_DIST_CLASSPATH}" CpCheck \
      || { echo "FATAL: runtime classpath is incomplete — spark-submit will fail at startup"; exit 1; }; \
    rm -f /tmp/CpCheck.java /tmp/CpCheck.class; \
    /opt/spark/bin/spark-submit --version > /tmp/sv.txt 2>&1 \
      || { cat /tmp/sv.txt; echo "FATAL: spark-submit could not start"; exit 1; }; \
    cat /tmp/sv.txt; \
    grep -q "version 4.0.5" /tmp/sv.txt \
      || { echo "FATAL: spark-submit did not report Spark 4.0.5"; exit 1; }; \
    grep -q "Scala version 2.13" /tmp/sv.txt \
      || { echo "FATAL: base image is not Scala 2.13"; exit 1; }; \
    rm -f /tmp/sv.txt

# ---------------------------------------------------------
# OpenShift-friendly permissions (UID-agnostic)
# ---------------------------------------------------------
RUN chgrp -R 0 /opt /tmp \
    && chmod -R g+rwX /opt /tmp \
    && chmod g+w /etc/passwd

WORKDIR /opt/spark

ENTRYPOINT ["/sbin/tini", "--"]
CMD ["bash"]
